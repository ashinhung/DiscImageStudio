import DiscStudioKit
import Foundation
import IOKit
import IOKit.scsi
import IOKit.storage

/// Native macOS IOKit MMC/SCSI sequential streaming writer for single-layer BD-R (25 GB).
/// Bypasses DiscRecording's opaque BD layer and issues direct MMC commands:
/// `SET CD SPEED` (0xBB) -> cluster-aligned 32-sector `WRITE(10)` (0x2A) ->
/// `SYNCHRONIZE CACHE` (0x35) -> `CLOSE TRACK/SESSION` (0x5B) ->
/// `PREVENT ALLOW MEDIUM REMOVAL` (0x1E unlock) -> `START STOP UNIT` (0x1B eject).
public final class BluRayMmcBurner: @unchecked Sendable {
    private static let sectorSize = 2048
    private static let sectorsPerCluster: UInt32 = 32
    private static let clusterBytes = sectorSize * Int(sectorsPerCluster) // 65,536 bytes

    private let ringBuffer: BoundedRingBuffer
    private let totalSectors: UInt32
    private let lock = NSLock()
    private var cancelled = false

    public init(ringBuffer: BoundedRingBuffer, totalSectors: UInt32) {
        self.ringBuffer = ringBuffer
        self.totalSectors = totalSectors
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func burn(
        bsdName: String?,
        speed: BurnSpeedOption,
        ejectAfterBurn: Bool,
        onProgress: @escaping (BurnProgressSnapshot) -> Void
    ) throws {
        guard totalSectors > 0, totalSectors % Self.sectorsPerCluster == 0 else {
            throw BurnEngineError.unsupportedMedia("BD-R 写入扇区数必须为 32 的正整数倍（当前 \(totalSectors)）。")
        }

        let service = try findBluRayMMCTarget(preferredBsdName: bsdName)
        defer { IOObjectRelease(service) }

        var plugInInterface: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let plugRes = IOCreatePlugInInterfaceForService(
            service,
            kIOMMCDeviceUserClientTypeID,
            kIOCFPlugInInterfaceID,
            &plugInInterface,
            &score
        )
        guard plugRes == kIOReturnSuccess, let plugIn = plugInInterface else {
            throw BurnEngineError.exclusiveAccessDenied("无法创建 IOKit MMC 插件接口（0x\(String(plugRes, radix: 16))）")
        }
        defer { _ = plugIn.pointee?.pointee.Release(plugIn) }

        var mmcRaw: LPVOID?
        let mmcQuery = withUnsafeMutablePointer(to: &mmcRaw) { ptr in
            plugIn.pointee?.pointee.QueryInterface(
                plugIn,
                CFUUIDGetUUIDBytes(kIOMMCDeviceInterfaceID),
                ptr
            )
        }
        guard mmcQuery == S_OK, let mmcPtr = mmcRaw?.assumingMemoryBound(to: UnsafeMutablePointer<MMCDeviceInterface>?.self) else {
            throw BurnEngineError.exclusiveAccessDenied("无法获取 MMCDeviceInterface")
        }
        defer { _ = mmcPtr.pointee?.pointee.Release(mmcPtr) }

        guard let taskDevicePtr = mmcPtr.pointee?.pointee.GetSCSITaskDeviceInterface(mmcPtr) else {
            throw BurnEngineError.exclusiveAccessDenied("无法获取 SCSITaskDeviceInterface")
        }
        defer { _ = taskDevicePtr.pointee?.pointee.Release(taskDevicePtr) }

        let exclusiveRes = taskDevicePtr.pointee?.pointee.ObtainExclusiveAccess(taskDevicePtr) ?? kIOReturnError
        guard exclusiveRes == kIOReturnSuccess else {
            throw BurnEngineError.exclusiveAccessDenied("ObtainExclusiveAccess 失败 (0x\(String(exclusiveRes, radix: 16)))")
        }
        defer { _ = taskDevicePtr.pointee?.pointee.ReleaseExclusiveAccess(taskDevicePtr) }

        let startDate = Date()
        let totalBytes = Int64(totalSectors) * Int64(Self.sectorSize)

        onProgress(BurnProgressSnapshot(
            phase: .preparing,
            fraction: 0,
            totalBytes: totalBytes,
            bufferFillFraction: ringBuffer.fillFraction,
            elapsedSeconds: 0,
            message: "已独占锁定 BD-R 光驱，正在配置写入倍速…"
        ))

        // 1. SET CD SPEED (0xBB)
        let writeSpeedKBps = UInt16(clamping: Int(speed.speedKBps(for: .bd) ?? 8992)) // default 2x BD
        var setSpeedCdb = [UInt8](repeating: 0, count: 12)
        setSpeedCdb[0] = 0xBB
        setSpeedCdb[2] = 0xFF; setSpeedCdb[3] = 0xFF // read speed: max
        setSpeedCdb[4] = UInt8((writeSpeedKBps >> 8) & 0xFF)
        setSpeedCdb[5] = UInt8(writeSpeedKBps & 0xFF)
        try executeSCSI(taskDevice: taskDevicePtr, cdb: setSpeedCdb, data: nil, direction: UInt8(kSCSIDataTransfer_NoDataTransfer), timeoutMs: 15_000, name: "SET CD SPEED")

        // 2. Sequential 32-sector cluster WRITE(10) loop
        var clusterBuffer = [UInt8](repeating: 0, count: Self.clusterBytes)
        var currentLba: UInt32 = 0
        var lastReportedPercent = -1

        while currentLba < totalSectors {
            if isCancelled {
                throw BurnEngineError.cancelled
            }

            let readCount = try clusterBuffer.withUnsafeMutableBufferPointer { buf in
                try ringBuffer.readExactly(into: buf.baseAddress!, count: Self.clusterBytes)
            }
            if readCount < Self.clusterBytes {
                throw BurnEngineError.streamGeneratorFailed("蓝光数据流提前结束（LBA \(currentLba)，已读 \(readCount) 字节）")
            }

            var writeCdb = [UInt8](repeating: 0, count: 10)
            writeCdb[0] = 0x2A // WRITE(10)
            writeCdb[2] = UInt8((currentLba >> 24) & 0xFF)
            writeCdb[3] = UInt8((currentLba >> 16) & 0xFF)
            writeCdb[4] = UInt8((currentLba >> 8) & 0xFF)
            writeCdb[5] = UInt8(currentLba & 0xFF)
            writeCdb[7] = UInt8((Self.sectorsPerCluster >> 8) & 0xFF)
            writeCdb[8] = UInt8(Self.sectorsPerCluster & 0xFF)

            try clusterBuffer.withUnsafeMutableBytes { rawBuf in
                try executeSCSI(
                    taskDevice: taskDevicePtr,
                    cdb: writeCdb,
                    data: rawBuf,
                    direction: UInt8(kSCSIDataTransfer_FromInitiatorToTarget),
                    timeoutMs: 120_000,
                    name: "WRITE(10) @ LBA \(currentLba)"
                )
            }

            currentLba += Self.sectorsPerCluster
            let fraction = Double(currentLba) / Double(totalSectors)
            let pct = Int(fraction * 100.0)
            if pct != lastReportedPercent || currentLba == totalSectors {
                lastReportedPercent = pct
                let elapsed = Date().timeIntervalSince(startDate)
                let written = Int64(currentLba) * Int64(Self.sectorSize)
                let mbps = elapsed > 1.0 ? (Double(written) / (1024.0 * 1024.0)) / elapsed : nil
                let metrics = ringBuffer.metrics
                onProgress(BurnProgressSnapshot(
                    phase: .writing,
                    fraction: fraction,
                    generatedBytes: metrics.written,
                    writtenBytes: written,
                    totalBytes: totalBytes,
                    bufferFillFraction: ringBuffer.fillFraction,
                    speedMBps: mbps,
                    elapsedSeconds: elapsed,
                    message: "IOKit MMC 写入中：LBA \(currentLba)/\(totalSectors) (\(pct)%)"
                ))
            }
        }

        // 3. SYNCHRONIZE CACHE (0x35)
        onProgress(BurnProgressSnapshot(
            phase: .closing,
            fraction: 0.99,
            generatedBytes: totalBytes,
            writtenBytes: totalBytes,
            totalBytes: totalBytes,
            elapsedSeconds: Date().timeIntervalSince(startDate),
            message: "正在刷新光驱缓存 (SYNCHRONIZE CACHE)…"
        ))
        var syncCdb = [UInt8](repeating: 0, count: 10)
        syncCdb[0] = 0x35
        try executeSCSI(taskDevice: taskDevicePtr, cdb: syncCdb, data: nil, direction: UInt8(kSCSIDataTransfer_NoDataTransfer), timeoutMs: 300_000, name: "SYNCHRONIZE CACHE")

        // 4. CLOSE TRACK (0x5B, func=0x01, track=1) & CLOSE SESSION (func=0x02)
        onProgress(BurnProgressSnapshot(
            phase: .closing,
            fraction: 0.995,
            generatedBytes: totalBytes,
            writtenBytes: totalBytes,
            totalBytes: totalBytes,
            elapsedSeconds: Date().timeIntervalSince(startDate),
            message: "正在关闭 BD-R 轨道与会话 (CLOSE TRACK/SESSION)…"
        ))
        var closeTrackCdb = [UInt8](repeating: 0, count: 10)
        closeTrackCdb[0] = 0x5B
        closeTrackCdb[2] = 0x01 // Close Track
        closeTrackCdb[5] = 0x01 // Track 1
        try executeSCSI(taskDevice: taskDevicePtr, cdb: closeTrackCdb, data: nil, direction: UInt8(kSCSIDataTransfer_NoDataTransfer), timeoutMs: 300_000, name: "CLOSE TRACK")

        var closeSessionCdb = [UInt8](repeating: 0, count: 10)
        closeSessionCdb[0] = 0x5B
        closeSessionCdb[2] = 0x02 // Close Session / Finalize
        try executeSCSI(taskDevice: taskDevicePtr, cdb: closeSessionCdb, data: nil, direction: UInt8(kSCSIDataTransfer_NoDataTransfer), timeoutMs: 300_000, name: "CLOSE SESSION")

        // 5. Unlock medium removal & eject (avoids 05/53/02 Media removal prevented)
        if ejectAfterBurn {
            onProgress(BurnProgressSnapshot(
                phase: .ejecting,
                fraction: 1.0,
                generatedBytes: totalBytes,
                writtenBytes: totalBytes,
                totalBytes: totalBytes,
                elapsedSeconds: Date().timeIntervalSince(startDate),
                message: "正在解除锁盘并弹出 BD-R…"
            ))
            var unlockCdb = [UInt8](repeating: 0, count: 6)
            unlockCdb[0] = 0x1E // PREVENT ALLOW MEDIUM REMOVAL (prevent = 0)
            _ = try? executeSCSI(taskDevice: taskDevicePtr, cdb: unlockCdb, data: nil, direction: UInt8(kSCSIDataTransfer_NoDataTransfer), timeoutMs: 15_000, name: "ALLOW MEDIUM REMOVAL")

            var ejectCdb = [UInt8](repeating: 0, count: 6)
            ejectCdb[0] = 0x1B // START STOP UNIT
            ejectCdb[4] = 0x02 // LoEj=1, Start=0 -> Eject
            _ = try? executeSCSI(taskDevice: taskDevicePtr, cdb: ejectCdb, data: nil, direction: UInt8(kSCSIDataTransfer_NoDataTransfer), timeoutMs: 30_000, name: "START STOP UNIT (EJECT)")
        }
    }

    private func executeSCSI(
        taskDevice: UnsafeMutablePointer<UnsafeMutablePointer<SCSITaskDeviceInterface>?>,
        cdb: [UInt8],
        data: UnsafeMutableRawBufferPointer?,
        direction: UInt8,
        timeoutMs: UInt32,
        name: String
    ) throws {
        guard let taskPtr = taskDevice.pointee?.pointee.CreateSCSITask(taskDevice) else {
            throw BurnEngineError.burnFailed("CreateSCSITask 失败 (\(name))")
        }
        defer { _ = taskPtr.pointee?.pointee.Release(taskPtr) }

        var cdbTuple = SCSICommandDescriptorBlock(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        withUnsafeMutableBytes(of: &cdbTuple) { dst in
            for i in 0..<min(cdb.count, 16) {
                dst[i] = cdb[i]
            }
        }
        _ = taskPtr.pointee?.pointee.SetCommandDescriptorBlock(taskPtr, cdbTuple, UInt8(cdb.count))
        _ = taskPtr.pointee?.pointee.SetTimeoutDuration(taskPtr, timeoutMs)

        if let data, let base = data.baseAddress, data.count > 0 {
            var range = IOVirtualRange(address: IOVirtualAddress(UInt(bitPattern: base)), length: IOByteCount(data.count))
            _ = withUnsafeMutablePointer(to: &range) { rangePtr in
                taskPtr.pointee?.pointee.SetScatterGatherEntries(
                    taskPtr,
                    rangePtr,
                    1,
                    UInt64(data.count),
                    direction
                )
            }
        }

        var sense = SCSI_Sense_Data()
        var status = SCSITaskStatus(0)
        var transferred: UInt64 = 0

        let kr = taskPtr.pointee?.pointee.ExecuteTaskSync(
            taskPtr,
            &sense,
            &status,
            &transferred
        ) ?? kIOReturnError

        if kr != kIOReturnSuccess || status != kSCSITaskStatus_GOOD {
            let sk = sense.SENSE_KEY & 0x0F
            let asc = sense.ADDITIONAL_SENSE_CODE
            let ascq = sense.ADDITIONAL_SENSE_CODE_QUALIFIER
            throw BurnEngineError.scsiCommandFailed(command: name, senseKey: sk, asc: asc, ascq: ascq)
        }
    }

    private func findBluRayMMCTarget(preferredBsdName: String?) throws -> io_service_t {
        guard let matching = IOServiceMatching("IOSCSIMultimediaCommandsDevice") else {
            throw BurnEngineError.deviceNotFound(preferredBsdName ?? "BD-R")
        }
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else {
            throw BurnEngineError.deviceNotFound(preferredBsdName ?? "BD-R")
        }
        defer { IOObjectRelease(iterator) }

        var fallback: io_service_t = 0
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            if fallback == 0 {
                fallback = entry
                IOObjectRetain(fallback)
            }
            if let preferredBsdName, !preferredBsdName.isEmpty {
                if let bsdProp = IORegistryEntrySearchCFProperty(
                    entry,
                    kIOServicePlane,
                    kIOBSDNameKey as CFString,
                    kCFAllocatorDefault,
                    IOOptionBits(kIORegistryIterateRecursively)
                ) as? String, bsdProp == preferredBsdName {
                    if fallback != 0 { IOObjectRelease(fallback) }
                    return entry
                }
            }
            IOObjectRelease(entry)
        }

        if fallback != 0 {
            return fallback
        }
        throw BurnEngineError.deviceNotFound(preferredBsdName ?? "BD-R")
    }
}
