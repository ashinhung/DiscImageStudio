import Foundation

/// Long-lived actor managing the background `disc-image-studio-bridge rpc` worker.
/// Uses dedicated POSIX blocking read threads to avoid DispatchSource/terminationHandler EOF races.
public actor BridgeClient {
    private struct PendingCall {
        let continuation: CheckedContinuation<Data, Error>
        let onProgress: (@Sendable (BridgeProgress) -> Void)?
    }

    private var launchSpec: BridgeLaunchSpec?
    private var customBridgePath: String?
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var pending: [String: PendingCall] = [:]
    private var requestCounter: Int64 = 0
    private var isStarting = false
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(customBridgePath: String? = nil) {
        self.customBridgePath = customBridgePath
        self.encoder = ProjectDocument.makeJSONEncoder()
        self.encoder.outputFormatting = [.withoutEscapingSlashes]
        self.decoder = ProjectDocument.makeJSONDecoder()
    }

    public func updateCustomBridgePath(_ path: String?) async {
        self.customBridgePath = path
        await stop()
    }

    public func currentLaunchSpec() throws -> BridgeLaunchSpec {
        if let launchSpec { return launchSpec }
        let spec = try BridgeLocator.locate(customPath: customBridgePath)
        self.launchSpec = spec
        return spec
    }

    public func startIfNeeded() async throws {
        if let process, process.isRunning {
            return
        }
        let spec = try currentLaunchSpec()
        let proc = Process()
        proc.executableURL = spec.executableURL
        proc.arguments = spec.baseArguments + ["rpc"]

        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        try proc.run()
        self.process = proc
        self.stdinHandle = stdinPipe.fileHandleForWriting

        let stdoutFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let stderrFD = stderrPipe.fileHandleForReading.fileDescriptor

        // Dedicated blocking POSIX read thread reads until true EOF, avoiding Foundation readabilityHandler races.
        Thread.detachNewThread { [weak self] in
            Self.readLinesUntilEOF(fileDescriptor: stdoutFD) { lineData in
                Task { [weak self] in
                    await self?.handleStdoutLine(lineData)
                }
            }
            Task { [weak self] in
                await self?.handleWorkerDisconnected(exitStatus: proc.isRunning ? -1 : proc.terminationStatus)
            }
        }

        // Drain stderr so the child process can never block on a full stderr pipe buffer.
        Thread.detachNewThread {
            Self.readLinesUntilEOF(fileDescriptor: stderrFD) { _ in }
        }
    }

    public func stop() async {
        guard let proc = process else { return }
        if proc.isRunning {
            let shutdownReq = #"{"id":"shutdown","method":"shutdown"}"# + "\n"
            if let data = shutdownReq.data(using: .utf8) {
                try? stdinHandle?.write(contentsOf: data)
            }
            try? stdinHandle?.close()
            proc.terminate()
        }
        self.process = nil
        self.stdinHandle = nil
        self.launchSpec = nil
        failAllPending(with: BridgeError(code: "stopped", message: "引擎服务已停止。"))
    }

    /// Sends a typed JSON-RPC request and decodes the `result` payload.
    public func call<Params: Encodable, ResultType: Decodable>(
        method: String,
        params: Params,
        onProgress: (@Sendable (BridgeProgress) -> Void)? = nil
    ) async throws -> ResultType {
        try await startIfNeeded()
        requestCounter += 1
        let requestId = "mac-\(requestCounter)"

        struct Envelope<P: Encodable>: Encodable {
            let id: String
            let method: String
            let params: P
        }

        var lineData = try encoder.encode(Envelope(id: requestId, method: method, params: params))
        lineData.append(0x0A)

        let rawResultData: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[requestId] = PendingCall(continuation: continuation, onProgress: onProgress)
                do {
                    guard let stdinHandle else {
                        throw BridgeError(code: "not_connected", message: "引擎进程未连接。")
                    }
                    try stdinHandle.write(contentsOf: lineData)
                } catch {
                    pending.removeValue(forKey: requestId)
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.sendCancel(targetId: requestId)
            }
        }

        return try decoder.decode(ResultType.self, from: rawResultData)
    }

    /// Sends a parameter-less JSON-RPC request.
    public func call<ResultType: Decodable>(method: String) async throws -> ResultType {
        struct EmptyParams: Encodable {}
        return try await call(method: method, params: EmptyParams())
    }

    private func sendCancel(targetId: String) {
        guard let stdinHandle, let proc = process, proc.isRunning else { return }
        let json = #"{"id":"cancel-\#(targetId)","method":"cancel","params":{"targetId":"\#(targetId)"}}"# + "\n"
        if let data = json.data(using: .utf8) {
            try? stdinHandle.write(contentsOf: data)
        }
    }

    private func handleStdoutLine(_ lineData: Data) {
        guard let jsonObject = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let msgType = jsonObject["type"] as? String
        else { return }

        if msgType == "progress" {
            guard let reqId = jsonObject["requestId"] as? String,
                  let pendingCall = pending[reqId],
                  let onProgress = pendingCall.onProgress
            else { return }
            let progress = BridgeProgress(
                requestId: reqId,
                stage: jsonObject["stage"] as? String ?? "working",
                message: jsonObject["message"] as? String ?? "",
                fraction: jsonObject["fraction"] as? Double,
                completedBytes: (jsonObject["completedBytes"] as? NSNumber)?.int64Value,
                totalBytes: (jsonObject["totalBytes"] as? NSNumber)?.int64Value,
                elapsedSeconds: jsonObject["elapsedSeconds"] as? Double
            )
            onProgress(progress)
            return
        }

        if msgType == "response" {
            guard let reqId = jsonObject["id"] as? String,
                  let pendingCall = pending.removeValue(forKey: reqId)
            else { return }

            let ok = jsonObject["ok"] as? Bool ?? false
            if ok {
                let resultObj = jsonObject["result"] ?? [String: Any]()
                do {
                    let resultData = try JSONSerialization.data(withJSONObject: resultObj)
                    pendingCall.continuation.resume(returning: resultData)
                } catch {
                    pendingCall.continuation.resume(throwing: error)
                }
            } else {
                let errDict = jsonObject["error"] as? [String: Any]
                let err = BridgeError(
                    code: errDict?["code"] as? String ?? "rpc_error",
                    message: errDict?["message"] as? String ?? "未知引擎错误",
                    details: errDict?["details"] as? String
                )
                pendingCall.continuation.resume(throwing: err)
            }
        }
    }

    private func handleWorkerDisconnected(exitStatus: Int32) {
        self.process = nil
        self.stdinHandle = nil
        failAllPending(with: BridgeError(
            code: "worker_exited",
            message: "后台编码引擎意外退出（状态码 \(exitStatus)）。"
        ))
    }

    private func failAllPending(with error: Error) {
        let calls = pending
        pending.removeAll()
        for (_, call) in calls {
            call.continuation.resume(throwing: error)
        }
    }

    private nonisolated static func readLinesUntilEOF(
        fileDescriptor: Int32,
        onLine: @escaping (Data) -> Void
    ) {
        var buffer = [UInt8](repeating: 0, count: 16384)
        var accumulator = Data()
        accumulator.reserveCapacity(16384)

        while true {
            let n = Darwin.read(fileDescriptor, &buffer, buffer.count)
            if n > 0 {
                accumulator.append(contentsOf: buffer[0..<n])
                while let newlineIndex = accumulator.firstIndex(of: 0x0A) {
                    let lineData = accumulator.subdata(in: accumulator.startIndex..<newlineIndex)
                    accumulator.removeSubrange(accumulator.startIndex...newlineIndex)
                    if !lineData.isEmpty {
                        onLine(lineData)
                    }
                }
            } else if n == 0 {
                if !accumulator.isEmpty {
                    onLine(accumulator)
                }
                break
            } else {
                if errno == EINTR { continue }
                break
            }
        }
    }
}

// MARK: - High-Level Typed Bridge API

public extension BridgeClient {
    func capabilities() async throws -> BridgeCapabilities {
        try await call(method: "capabilities")
    }

    func listPresets(userPresetsPath: String? = AppSettings.userPresetsPath) async throws -> DiscPresetCatalog {
        struct Params: Encodable { let userPresetsPath: String? }
        return try await call(method: "presets.list", params: Params(userPresetsPath: userPresetsPath))
    }

    func savePresets(path: String = AppSettings.userPresetsPath, document: DiscPresetCatalog) async throws {
        struct Params: Encodable { let path: String; let document: DiscPresetCatalog }
        struct Ack: Decodable { let saved: Bool }
        let _: Ack = try await call(method: "presets.save", params: Params(path: path, document: document))
    }

    func loadProject(path: String) async throws -> ProjectDocument {
        struct Params: Encodable { let path: String }
        return try await call(method: "project.load", params: Params(path: path))
    }

    func saveProject(path: String, document: ProjectDocument) async throws {
        struct Params: Encodable { let path: String; let document: ProjectDocument }
        struct Ack: Decodable { let saved: Bool }
        let _: Ack = try await call(method: "project.save", params: Params(path: path, document: document))
    }

    func computeDataRegions(
        family: DiscFamily,
        dataDirectory: String,
        volumeLabel: String,
        filesAtOuterRing: Bool,
        geometry: ProjectGeometry
    ) async throws -> DataRegionPlanResult {
        struct Params: Encodable {
            let discFamily: String
            let dataDirectory: String
            let volumeLabel: String
            let filesAtOuterRing: Bool
            let geometry: ProjectGeometry
        }
        return try await call(
            method: "layout.dataRegions",
            params: Params(
                discFamily: family.rawValue,
                dataDirectory: dataDirectory,
                volumeLabel: volumeLabel,
                filesAtOuterRing: filesAtOuterRing,
                geometry: geometry
            )
        )
    }

    func checkColorSupport(family: DiscFamily, geometry: ProjectGeometry) async throws -> ColorSupportCheck {
        struct Params: Encodable { let discFamily: String; let geometry: ProjectGeometry }
        return try await call(method: "color.checkSupport", params: Params(discFamily: family.rawValue, geometry: geometry))
    }

    func renderTonePreview(
        family: DiscFamily,
        sourceImage: String,
        outputPath: String,
        geometry: ProjectGeometry,
        tone: ToneProfile,
        size: Int = 512,
        invertMapping: Bool = false,
        useColor: Bool = false,
        dataDirectory: String? = nil,
        volumeLabel: String = "DISC_IMAGE",
        filesAtOuterRing: Bool = false
    ) async throws -> String {
        struct Params: Encodable {
            let discFamily: String
            let sourceImage: String
            let outputPath: String
            let geometry: ProjectGeometry
            let tone: ToneProfile
            let size: Int
            let invertMapping: Bool
            let useColor: Bool
            let dataDirectory: String?
            let volumeLabel: String
            let filesAtOuterRing: Bool
        }
        struct Res: Decodable { let outputPath: String }
        let res: Res = try await call(
            method: "preview.tone",
            params: Params(
                discFamily: family.rawValue,
                sourceImage: sourceImage,
                outputPath: outputPath,
                geometry: geometry,
                tone: tone,
                size: size,
                invertMapping: invertMapping,
                useColor: useColor,
                dataDirectory: dataDirectory,
                volumeLabel: volumeLabel,
                filesAtOuterRing: filesAtOuterRing
            )
        )
        return res.outputPath
    }

    func renderProjectionPreview(
        family: DiscFamily,
        sourceImage: String,
        outputPath: String,
        generatedGeometry: ProjectGeometry,
        actualGeometry: ProjectGeometry,
        tone: ToneProfile,
        previewSize: Int,
        samplesPerSector: Int = 24,
        invertMapping: Bool = false,
        useColor: Bool = false,
        dataDirectory: String? = nil,
        volumeLabel: String = "DISC_IMAGE",
        filesAtOuterRing: Bool = false
    ) async throws -> String {
        struct Params: Encodable {
            let discFamily: String
            let sourceImage: String
            let outputPath: String
            let generatedGeometry: ProjectGeometry
            let actualGeometry: ProjectGeometry
            let tone: ToneProfile
            let previewSize: Int
            let samplesPerSector: Int
            let invertMapping: Bool
            let useColor: Bool
            let dataDirectory: String?
            let volumeLabel: String
            let filesAtOuterRing: Bool
        }
        struct Res: Decodable { let outputPath: String }
        let res: Res = try await call(
            method: "preview.projection",
            params: Params(
                discFamily: family.rawValue,
                sourceImage: sourceImage,
                outputPath: outputPath,
                generatedGeometry: generatedGeometry,
                actualGeometry: actualGeometry,
                tone: tone,
                previewSize: previewSize,
                samplesPerSector: samplesPerSector,
                invertMapping: invertMapping,
                useColor: useColor,
                dataDirectory: dataDirectory,
                volumeLabel: volumeLabel,
                filesAtOuterRing: filesAtOuterRing
            )
        )
        return res.outputPath
    }

    func renderReadbackPreview(
        family: DiscFamily,
        artifactPath: String,
        outputPath: String,
        actualGeometry: ProjectGeometry,
        previewSize: Int,
        samplesPerSector: Int = 24,
        deinterleave: Bool = true
    ) async throws -> String {
        struct Params: Encodable {
            let discFamily: String
            let artifactPath: String
            let outputPath: String
            let actualGeometry: ProjectGeometry
            let previewSize: Int
            let samplesPerSector: Int
            let deinterleave: Bool
        }
        struct Res: Decodable { let outputPath: String }
        let res: Res = try await call(
            method: "preview.readback",
            params: Params(
                discFamily: family.rawValue,
                artifactPath: artifactPath,
                outputPath: outputPath,
                actualGeometry: actualGeometry,
                previewSize: previewSize,
                samplesPerSector: samplesPerSector,
                deinterleave: deinterleave
            )
        )
        return res.outputPath
    }

    func exportImage(
        document: ProjectDocument,
        sourceImage: String,
        outputPath: String,
        onProgress: (@Sendable (BridgeProgress) -> Void)? = nil
    ) async throws -> ExportImageResult {
        struct Params: Encodable {
            let discFamily: String
            let sourceImage: String
            let outputPath: String
            let geometry: ProjectGeometry
            let tone: ToneProfile
            let interleave: Bool
            let writeCue: Bool
            let dataDirectory: String?
            let volumeLabel: String
            let filesAtOuterRing: Bool
            let invertMapping: Bool
            let dvdReadCompatibility: Bool
            let dvdReadCompatibilityMode: String?
            let useColor: Bool
        }
        return try await call(
            method: "export.image",
            params: Params(
                discFamily: document.discFamily.rawValue,
                sourceImage: sourceImage,
                outputPath: outputPath,
                geometry: document.geometry,
                tone: document.effectiveTone,
                interleave: document.outputs.interleave,
                writeCue: document.outputs.writeCue,
                dataDirectory: document.outputs.dataDirectory.isEmpty ? nil : document.outputs.dataDirectory,
                volumeLabel: document.outputs.volumeLabel,
                filesAtOuterRing: document.outputs.filesAtOuterRing,
                invertMapping: document.bluRay?.invertMapping ?? false,
                dvdReadCompatibility: document.outputs.dvdReadCompatibility,
                dvdReadCompatibilityMode: document.outputs.dvdReadCompatibilityMode,
                useColor: document.isColorArtworkEnabled
            ),
            onProgress: onProgress
        )
    }

    func suggestContours(photoPath: String, count: Int = 8) async throws -> SuggestedContoursResult {
        struct Params: Encodable { let photoPath: String; let count: Int }
        return try await call(method: "calibration.suggestContours", params: Params(photoPath: photoPath, count: count))
    }

    func rectifyCalibrationPhoto(
        photoPath: String,
        outputPath: String,
        outerBoundary: [CalibrationPoint],
        holeBoundary: [CalibrationPoint],
        physicalOuterRadiusMm: Double = 60.0
    ) async throws -> RectifiedPhotoResult {
        struct Params: Encodable {
            let photoPath: String
            let outputPath: String
            let outerBoundary: [CalibrationPoint]
            let holeBoundary: [CalibrationPoint]
            let physicalOuterRadiusMm: Double
        }
        return try await call(
            method: "calibration.rectifyPhoto",
            params: Params(
                photoPath: photoPath,
                outputPath: outputPath,
                outerBoundary: outerBoundary,
                holeBoundary: holeBoundary,
                physicalOuterRadiusMm: physicalOuterRadiusMm
            )
        )
    }
}
