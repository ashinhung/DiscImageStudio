import DiscRecording
import DiscStudioKit
import Foundation

/// Streams sectors from `BoundedRingBuffer` directly into Apple's native `DiscRecording.framework`
/// (`DRBurn` + `DRTrack` producer) for CD-DA (SAO, 0-frame pregap, little-endian PCM), CD Mode 1 ISO,
/// and DVD±R/RW data discs — with zero temporary image files on disk.
public final class DiscRecordingBurner: NSObject, DRTrackDataProduction, @unchecked Sendable {
    private let ringBuffer: BoundedRingBuffer
    private let sectorSize: Int
    private let totalSectors: Int64
    private let isAudioCD: Bool
    private var bytesProduced: Int64 = 0
    private var activeBurn: DRBurn?
    private let lock = NSLock()
    private var didCancel = false
    private var onProgress: ((BurnProgressSnapshot) -> Void)?
    private var startDate = Date()

    public init(
        ringBuffer: BoundedRingBuffer,
        sectorSize: Int,
        totalSectors: Int64,
        isAudioCD: Bool
    ) {
        self.ringBuffer = ringBuffer
        self.sectorSize = sectorSize
        self.totalSectors = totalSectors
        self.isAudioCD = isAudioCD
        super.init()
    }

    public func cancel() {
        lock.lock()
        didCancel = true
        let burn = activeBurn
        lock.unlock()
        burn?.abort()
    }

    public func burn(
        device: DRDevice,
        family: DiscFamily,
        speed: BurnSpeedOption,
        verifyAfterBurn: Bool,
        ejectAfterBurn: Bool,
        onProgress: @escaping (BurnProgressSnapshot) -> Void
    ) throws {
        self.onProgress = onProgress
        self.startDate = Date()
        self.bytesProduced = 0

        let track = DRTrack(producer: self)
        var trackProps: [String: Any] = [
            DRTrackLengthKey: DRMSF(frames: UInt(totalSectors)),
            DRBlockSizeKey: NSNumber(value: sectorSize),
            DRVerificationTypeKey: verifyAfterBurn ? DRVerificationTypeProduceAgain : DRVerificationTypeNone,
        ]

        if isAudioCD {
            trackProps[DRBlockTypeKey] = NSNumber(value: kDRBlockTypeAudio)
            trackProps[DRDataFormKey] = NSNumber(value: kDRDataFormAudio)
            trackProps[DRSessionFormatKey] = NSNumber(value: kDRSessionFormatAudio)
            trackProps[DRTrackModeKey] = NSNumber(value: kDRTrackModeAudio)
            trackProps[DRPreGapLengthKey] = DRMSF(frames: 0)
        } else {
            trackProps[DRBlockTypeKey] = NSNumber(value: kDRBlockTypeMode1Data)
            trackProps[DRDataFormKey] = NSNumber(value: kDRDataFormMode1Data)
            trackProps[DRSessionFormatKey] = NSNumber(value: kDRSessionFormatMode1Data)
            trackProps[DRTrackModeKey] = NSNumber(value: kDRTrackMode1Data)
        }
        track.setProperties(trackProps)

        guard let drBurn = DRBurn(for: device) else {
            throw BurnEngineError.deviceNotFound(device.bsdName ?? "DRDevice")
        }

        var burnProps: [String: Any] = [
            DRBurnVerifyDiscKey: NSNumber(value: verifyAfterBurn),
            DRBurnAppendableKey: NSNumber(value: false),
            DRBurnCompletionActionKey: ejectAfterBurn ? DRBurnCompletionActionEject : DRBurnCompletionActionMount,
            DRBurnUnderrunProtectionKey: NSNumber(value: true),
        ]

        if isAudioCD {
            burnProps[DRBurnStrategyKey] = DRBurnStrategyCDSAO
        } else if family == .dvd {
            burnProps[DRBurnStrategyKey] = DRBurnStrategyDVDDAO
        }

        if let kbps = speed.speedKBps(for: family) {
            burnProps[DRBurnRequestedSpeedKey] = NSNumber(value: Float(kbps))
        }

        drBurn.setProperties(burnProps)
        lock.lock()
        self.activeBurn = drBurn
        let alreadyCancelled = didCancel
        lock.unlock()
        if alreadyCancelled {
            throw BurnEngineError.cancelled
        }

        let totalBytes = totalSectors * Int64(sectorSize)
        onProgress(BurnProgressSnapshot(
            phase: .writing,
            fraction: 0,
            totalBytes: totalBytes,
            bufferFillFraction: ringBuffer.fillFraction,
            elapsedSeconds: 0,
            message: "已通过 macOS DiscRecording 启动刻录会话…"
        ))

        let pollGroup = DispatchGroup()
        var stopPolling = false
        pollGroup.enter()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer { pollGroup.leave() }
            while !stopPolling {
                Thread.sleep(forTimeInterval: 0.4)
                guard let self else { break }
                let status = drBurn.status() as? [String: Any] ?? [:]
                let state = status[DRStatusStateKey] as? String ?? ""
                let percent = (status[DRStatusPercentCompleteKey] as? NSNumber)?.doubleValue ?? 0
                let elapsed = Date().timeIntervalSince(self.startDate)
                let metrics = self.ringBuffer.metrics
                let speedMB = elapsed > 1.0 ? (Double(metrics.read) / (1024.0 * 1024.0)) / elapsed : nil

                let phase: BurnPhase
                switch state {
                case DRStatusStatePreparing: phase = .preparing
                case DRStatusStateSessionOpen, DRStatusStateTrackOpen, DRStatusStateTrackWrite: phase = .writing
                case DRStatusStateTrackClose, DRStatusStateSessionClose, DRStatusStateFinishing: phase = .closing
                case DRStatusStateVerifying: phase = .verifying
                case DRStatusStateDone: phase = .completed
                case DRStatusStateFailed: phase = .failed
                default: phase = .writing
                }

                let clampedFraction = percent >= 0 ? percent : (totalBytes > 0 ? Double(metrics.read) / Double(totalBytes) : 0)
                self.onProgress?(BurnProgressSnapshot(
                    phase: phase,
                    fraction: clampedFraction,
                    generatedBytes: metrics.written,
                    writtenBytes: metrics.read,
                    totalBytes: totalBytes,
                    bufferFillFraction: self.ringBuffer.fillFraction,
                    speedMBps: speedMB,
                    elapsedSeconds: elapsed,
                    message: "DiscRecording: \(phase.rawValue) (\(Int(clampedFraction * 100))%)"
                ))
            }
        }

        drBurn.writeLayout(track)
        stopPolling = true
        pollGroup.wait()

        let finalStatus = drBurn.status() as? [String: Any] ?? [:]
        let finalState = finalStatus[DRStatusStateKey] as? String ?? ""
        if didCancel {
            throw BurnEngineError.cancelled
        }
        if finalState == DRStatusStateFailed {
            let errDict = finalStatus[DRErrorStatusKey] as? [String: Any]
            let errString = errDict?[DRErrorStatusErrorStringKey] as? String
                ?? "DiscRecording 报告刻录失败"
            throw BurnEngineError.burnFailed(errString)
        }
    }

    // MARK: - DRTrackDataProduction

    public func estimateLength(of track: DRTrack!) -> UInt64 {
        UInt64(totalSectors) * UInt64(sectorSize)
    }

    public func prepare(_ track: DRTrack!, for burn: DRBurn!, toMedia mediaInfo: [AnyHashable: Any]!) -> Bool {
        true
    }

    public func cleanupTrack(after burn: DRBurn!) {
        lock.lock()
        activeBurn = nil
        lock.unlock()
    }

    public func prepareTrack(forVerification track: DRTrack!) -> Bool {
        false
    }

    public func producePreGap(
        for track: DRTrack!,
        intoBuffer buffer: UnsafeMutablePointer<CChar>!,
        length bufferLength: UInt32,
        atAddress address: UInt64,
        blockSize: UInt32,
        ioFlags flags: UnsafeMutablePointer<UInt32>!
    ) -> UInt32 {
        memset(buffer, 0, Int(bufferLength))
        return bufferLength
    }

    public func produceData(
        for track: DRTrack!,
        intoBuffer buffer: UnsafeMutablePointer<CChar>!,
        length bufferLength: UInt32,
        atAddress address: UInt64,
        blockSize: UInt32,
        ioFlags flags: UnsafeMutablePointer<UInt32>!
    ) -> UInt32 {
        let requested = Int(bufferLength)
        guard requested > 0 else { return 0 }
        let rawPtr = UnsafeMutableRawPointer(buffer).assumingMemoryBound(to: UInt8.self)
        do {
            let readCount = try ringBuffer.readExactly(into: rawPtr, count: requested)
            bytesProduced += Int64(readCount)
            return UInt32(readCount)
        } catch {
            return 0
        }
    }

    public func verifyPreGap(
        for track: DRTrack!,
        inBuffer buffer: UnsafePointer<CChar>!,
        length bufferLength: UInt32,
        atAddress address: UInt64,
        blockSize: UInt32,
        ioFlags flags: UnsafeMutablePointer<UInt32>!
    ) -> Bool {
        true
    }

    public func verifyData(
        for track: DRTrack!,
        inBuffer buffer: UnsafePointer<CChar>!,
        length bufferLength: UInt32,
        atAddress address: UInt64,
        blockSize: UInt32,
        ioFlags flags: UnsafeMutablePointer<UInt32>!
    ) -> Bool {
        true
    }
}
