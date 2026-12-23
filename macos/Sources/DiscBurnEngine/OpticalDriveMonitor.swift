import DiscRecording
import DiscStudioKit
import Foundation

/// Monitors macOS optical drives and media insertion/ejection in real time using `DRNotificationCenter`.
@MainActor
public final class OpticalDriveMonitor: ObservableObject {
    @Published public private(set) var drives: [OpticalDriveInfo] = []

    private var notificationObserver: NSObjectProtocol?
    private var drNotificationCenter: DRNotificationCenter?

    public init() {
        refresh()
        startObserving()
    }

    deinit {
        if let observer = notificationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func refresh() {
        guard let rawDevices = DRDevice.devices() as? [DRDevice] else {
            drives = []
            return
        }
        drives = rawDevices.map { Self.describe(device: $0) }
    }

    public func drDevice(for driveId: String) -> DRDevice? {
        guard let rawDevices = DRDevice.devices() as? [DRDevice] else { return nil }
        return rawDevices.first { Self.deviceIdentifier(for: $0) == driveId }
    }

    /// Ejects the disc, falling back to `diskutil unmount force` if macOS Music.app holds a lock on an Audio CD.
    public func eject(drive: OpticalDriveInfo) async -> Result<Void, Error> {
        if let device = drDevice(for: drive.id) {
            if device.ejectMedia() {
                refresh()
                return .success(())
            }
        }

        guard let bsdName = drive.bsdName, !bsdName.isEmpty else {
            return .failure(BurnEngineError.burnFailed("弹盘失败，可能被「音乐」App 或 Finder 占用，请退出后重试。"))
        }

        return await Task.detached(priority: .userInitiated) {
            let unmount = Process()
            unmount.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
            unmount.arguments = ["unmountDisk", "force", "/dev/\(bsdName)"]
            try? unmount.run()
            unmount.waitUntilExit()

            let ejectProc = Process()
            ejectProc.executableURL = URL(fileURLWithPath: "/usr/bin/drutil")
            ejectProc.arguments = ["eject", "-drive", bsdName]
            do {
                try ejectProc.run()
                ejectProc.waitUntilExit()
                if ejectProc.terminationStatus == 0 {
                    return .success(())
                }
                return .failure(BurnEngineError.burnFailed("无法弹出光盘（drutil 退出码 \(ejectProc.terminationStatus)）。请先退出「音乐」App 后重试。"))
            } catch {
                return .failure(error)
            }
        }.value
    }

    private func startObserving() {
        let drCenter = DRNotificationCenter.currentRunLoop()
        self.drNotificationCenter = drCenter

        let names: [String] = [
            DRDeviceAppearedNotification,
            DRDeviceDisappearedNotification,
            DRDeviceStatusChangedNotification,
        ]
        for name in names {
            drCenter?.addObserver(
                self,
                selector: #selector(handleDRDeviceNotification(_:)),
                name: name,
                object: nil
            )
        }
    }

    @objc private func handleDRDeviceNotification(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.refresh()
        }
    }

    private nonisolated static func deviceIdentifier(for device: DRDevice) -> String {
        if let bsd = device.bsdName, !bsd.isEmpty {
            return bsd
        }
        let info = device.info() as? [String: Any] ?? [:]
        if let ioPath = info[DRDeviceIORegistryEntryPathKey] as? String, !ioPath.isEmpty {
            return ioPath
        }
        return "\(info[DRDeviceVendorNameKey] ?? "drive")-\(info[DRDeviceProductNameKey] ?? "0")"
    }

    private nonisolated static func describe(device: DRDevice) -> OpticalDriveInfo {
        let info = device.info() as? [String: Any] ?? [:]
        let status = device.status() as? [String: Any] ?? [:]
        let writeCaps = info[DRDeviceWriteCapabilitiesKey] as? [String: Any] ?? [:]
        let mediaInfo = status[DRDeviceMediaInfoKey] as? [String: Any] ?? [:]

        let vendor = (info[DRDeviceVendorNameKey] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let product = (info[DRDeviceProductNameKey] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let firmware = (info[DRDeviceFirmwareRevisionKey] as? String ?? "unknown").trimmingCharacters(in: .whitespacesAndNewlines)

        let supportsCD = (writeCaps[DRDeviceCanWriteCDKey] as? Bool) ?? false
        let supportsDVD = (writeCaps[DRDeviceCanWriteDVDKey] as? Bool) ?? false
        let supportsBD = (writeCaps[DRDeviceCanWriteBDKey] as? Bool)
            ?? (writeCaps[DRDeviceCanWriteBDRKey] as? Bool)
            ?? false

        let mediaState = status[DRDeviceMediaStateKey] as? String ?? DRDeviceMediaStateNone
        let mediaPresent = mediaState == DRDeviceMediaStateMediaPresent
        let rawMediaType = mediaInfo[DRDeviceMediaTypeKey] as? String ?? "Unknown"
        let cleanMediaType = rawMediaType.replacingOccurrences(of: "DRDeviceMediaType", with: "")
        let isBlank = (mediaInfo[DRDeviceMediaIsBlankKey] as? Bool) ?? false
        let isOverwritable = (mediaInfo[DRDeviceMediaIsOverwritableKey] as? Bool) ?? false

        let freeBlocks = (mediaInfo[DRDeviceMediaFreeSpaceKey] as? NSNumber)?.int64Value ?? 0
        let usedBlocks = (mediaInfo[DRDeviceMediaUsedSpaceKey] as? NSNumber)?.int64Value ?? 0
        let totalBlocks = freeBlocks + usedBlocks

        let speeds = (mediaInfo[DRDeviceBurnSpeedsKey] as? [NSNumber] ?? []).map { $0.doubleValue }
        let busy = (status[DRDeviceIsBusyKey] as? Bool) ?? false

        return OpticalDriveInfo(
            id: deviceIdentifier(for: device),
            bsdName: device.bsdName,
            vendor: vendor,
            product: product,
            firmwareRevision: firmware,
            supportsCD: supportsCD,
            supportsDVD: supportsDVD,
            supportsBD: supportsBD,
            mediaPresent: mediaPresent,
            mediaType: cleanMediaType,
            mediaIsBlank: isBlank,
            mediaIsOverwritable: isOverwritable,
            freeSectors: freeBlocks,
            totalSectors: totalBlocks,
            supportedSpeedsKBps: speeds,
            isBusy: busy
        )
    }
}
