import DiscRecording
import DiscStudioKit
import Foundation

/// End-to-end streaming burn coordinator:
/// Launches `disc-image-studio-bridge stream`, pipes raw sectors into `BoundedRingBuffer` (64 MiB),
/// pre-fills 32 MiB before spin-up, and drives either `DiscRecordingBurner` (CD/DVD) or
/// `BluRayMmcBurner` (BD-R) with unified telemetry and cancellation.
public final class StreamingBurnCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var streamProcess: Process?
    private var activeDRBurner: DiscRecordingBurner?
    private var activeBDBurner: BluRayMmcBurner?
    private var ringBuffer: BoundedRingBuffer?
    private var isCancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        isCancelled = true
        let proc = streamProcess
        let dr = activeDRBurner
        let bd = activeBDBurner
        let buf = ringBuffer
        lock.unlock()

        buf?.fail(with: BurnEngineError.cancelled)
        dr?.cancel()
        bd?.cancel()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    /// Executes a zero-temp-file streaming burn onto `config.drive`.
    public func runStreamingBurn(
        config: BurnJobConfiguration,
        bridgeSpec: BridgeLaunchSpec,
        drDevice: DRDevice?,
        onProgress: @escaping @Sendable (BurnProgressSnapshot) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) { [self] in
            let family = DiscFamily(rawValue: config.payload.discFamily) ?? .cd
            let usableSectors = config.payload.geometry.effectiveUsableSectors(for: family)
            let isCdData = family == .cd && !(config.payload.dataDirectory?.isEmpty ?? true)
            let isAudioCD = family == .cd && !isCdData
            let sectorSize = isAudioCD ? 2352 : 2048
            let totalBytes = usableSectors * Int64(sectorSize)

            onLog("[Burn] Target drive: \(config.drive.displayTitle) (FW \(config.drive.firmwareRevision), BSD=\(config.drive.bsdName ?? "n/a"))")
            onLog("[Burn] Media: \(config.drive.mediaStatusSummary) | Speed: \(config.speed.label)")
            onLog("[Burn] Stream mode: \(family.displayName) (\(usableSectors) sectors × \(sectorSize) B = \(totalBytes) B)")

            let encoder = ProjectDocument.makeJSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let reqData = try encoder.encode(config.payload)
            let reqBase64 = reqData.base64EncodedString()

            let buffer = BoundedRingBuffer(capacity: config.bufferCapacityBytes)
            let proc = Process()
            proc.executableURL = bridgeSpec.executableURL
            proc.arguments = bridgeSpec.baseArguments + ["stream", "--request-base64", reqBase64]
            var env = ProcessInfo.processInfo.environment
            env["LC_ALL"] = "C"
            proc.environment = env

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            proc.standardOutput = stdoutPipe
            proc.standardError = stderrPipe

            self.lock.lock()
            self.streamProcess = proc
            self.ringBuffer = buffer
            let alreadyCancelled = self.isCancelled
            self.lock.unlock()
            if alreadyCancelled { throw BurnEngineError.cancelled }

            try proc.run()
            onLog("[Bridge] Streaming generator started (PID \(proc.processIdentifier))")

            let stdoutFD = stdoutPipe.fileHandleForReading.fileDescriptor
            let stderrFD = stderrPipe.fileHandleForReading.fileDescriptor
            let decoder = JSONDecoder()

            // Thread 1: Pump raw binary sectors from bridge stdout -> BoundedRingBuffer
            let producerGroup = DispatchGroup()
            producerGroup.enter()
            Thread.detachNewThread {
                defer { producerGroup.leave() }
                var chunk = [UInt8](repeating: 0, count: 256 * 1024)
                while true {
                    let n = Darwin.read(stdoutFD, &chunk, chunk.count)
                    if n > 0 {
                        let ok = chunk.withUnsafeBufferPointer { ptr in
                            buffer.write(UnsafeBufferPointer(start: ptr.baseAddress, count: n))
                        }
                        if !ok { break }
                    } else if n == 0 {
                        buffer.finishWriting()
                        break
                    } else {
                        if errno == EINTR { continue }
                        buffer.fail(with: BurnEngineError.streamGeneratorFailed("读取生成流失败 (errno=\(errno))"))
                        break
                    }
                }
            }

            // Thread 2: Parse structured JSON event frames from bridge stderr
            var generatorErrorMessage: String?
            let stderrGroup = DispatchGroup()
            stderrGroup.enter()
            Thread.detachNewThread {
                defer { stderrGroup.leave() }
                var readBuf = [UInt8](repeating: 0, count: 8192)
                var acc = Data()
                while true {
                    let n = Darwin.read(stderrFD, &readBuf, readBuf.count)
                    if n > 0 {
                        acc.append(contentsOf: readBuf[0..<n])
                        while let nl = acc.firstIndex(of: 0x0A) {
                            let line = acc.subdata(in: acc.startIndex..<nl)
                            acc.removeSubrange(acc.startIndex...nl)
                            if let frame = try? decoder.decode(StreamEventFrame.self, from: line) {
                                if let msg = frame.message, !msg.isEmpty {
                                    onLog("[Generator] \(msg)")
                                }
                                if frame.event == "error" {
                                    generatorErrorMessage = frame.message ?? "未知流生成错误"
                                    buffer.fail(with: BurnEngineError.streamGeneratorFailed(generatorErrorMessage!))
                                }
                            }
                        }
                    } else if n == 0 {
                        break
                    } else {
                        if errno == EINTR { continue }
                        break
                    }
                }
            }

            // Pre-fill 32 MiB before spinning up the laser to prevent buffer underruns
            let targetPrefill = Int(min(Int64(config.prefillBytes), totalBytes))
            onProgress(BurnProgressSnapshot(
                phase: .prefilling,
                fraction: 0,
                totalBytes: totalBytes,
                bufferFillFraction: 0,
                message: "正在预填充 \(targetPrefill / (1024 * 1024)) MiB 写入缓冲…"
            ))
            try buffer.waitForPrefill(targetBytes: targetPrefill)
            onLog("[Burn] Buffer prefilled (\(buffer.metrics.buffered / (1024 * 1024)) MiB ready)")

            // Drive the hardware writer
            do {
                if family == .bd {
                    let bdBurner = BluRayMmcBurner(ringBuffer: buffer, totalSectors: UInt32(usableSectors))
                    self.lock.lock()
                    self.activeBDBurner = bdBurner
                    self.lock.unlock()
                    try bdBurner.burn(
                        bsdName: config.drive.bsdName,
                        speed: config.speed,
                        ejectAfterBurn: config.ejectAfterBurn,
                        onProgress: onProgress
                    )
                } else {
                    guard let drDevice else {
                        throw BurnEngineError.deviceNotFound(config.drive.id)
                    }
                    let drBurner = DiscRecordingBurner(
                        ringBuffer: buffer,
                        sectorSize: sectorSize,
                        totalSectors: usableSectors,
                        isAudioCD: isAudioCD
                    )
                    self.lock.lock()
                    self.activeDRBurner = drBurner
                    self.lock.unlock()
                    try drBurner.burn(
                        device: drDevice,
                        family: family,
                        speed: config.speed,
                        verifyAfterBurn: config.verifyAfterBurn,
                        ejectAfterBurn: config.ejectAfterBurn,
                        onProgress: onProgress
                    )
                }
            } catch {
                buffer.fail(with: error)
                if proc.isRunning { proc.terminate() }
                producerGroup.wait()
                stderrGroup.wait()
                throw error
            }

            proc.waitUntilExit()
            producerGroup.wait()
            stderrGroup.wait()

            if let genErr = generatorErrorMessage {
                throw BurnEngineError.streamGeneratorFailed(genErr)
            }
            if proc.terminationStatus != 0 {
                throw BurnEngineError.streamGeneratorFailed("流式生成器异常退出（状态码 \(proc.terminationStatus)）")
            }

            onProgress(BurnProgressSnapshot(
                phase: .completed,
                fraction: 1.0,
                generatedBytes: totalBytes,
                writtenBytes: totalBytes,
                totalBytes: totalBytes,
                message: "流式刻录已成功完成！"
            ))
            onLog("[Burn] Completed successfully.")
        }.value
    }

    /// File-mode burning fallback via macOS built-in `drutil` for pre-exported `.iso` or `.wav` artifacts.
    public func runFileModeBurn(
        artifactURL: URL,
        drive: OpticalDriveInfo,
        speed: BurnSpeedOption,
        isAudioTrack: Bool,
        verifyAfterBurn: Bool,
        ejectAfterBurn: Bool,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/drutil")
            var args = ["burn"]
            if isAudioTrack {
                args.append("-audio")
            }
            if let mult = speed.multiplier {
                args.append(contentsOf: ["-speed", "\(Int(mult))"])
            }
            args.append(verifyAfterBurn ? "-verify" : "-noverify")
            args.append(ejectAfterBurn ? "-eject" : "-noeject")
            if let bsd = drive.bsdName, !bsd.isEmpty {
                args.append(contentsOf: ["-drive", bsd])
            }
            args.append(artifactURL.path)
            proc.arguments = args

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            onLog("[drutil] /usr/bin/drutil \(args.joined(separator: " "))")

            try proc.run()
            let fd = pipe.fileHandleForReading.fileDescriptor
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    if let text = String(bytes: buf[0..<n], encoding: .utf8) {
                        for line in text.split(separator: "\n") {
                            onLog("[drutil] \(line)")
                        }
                    }
                } else if n == 0 {
                    break
                } else if errno != EINTR {
                    break
                }
            }
            proc.waitUntilExit()
            if proc.terminationStatus != 0 {
                throw BurnEngineError.burnFailed("drutil 刻录失败（退出码 \(proc.terminationStatus)）。")
            }
            onLog("[drutil] File-mode burn completed.")
        }.value
    }
}
