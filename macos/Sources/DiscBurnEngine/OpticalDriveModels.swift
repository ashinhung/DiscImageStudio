import DiscStudioKit
import Foundation

public struct OpticalDriveInfo: Identifiable, Hashable, Sendable {
    public let id: String           // BSD name or IORegistry identifier
    public let bsdName: String?
    public let vendor: String
    public let product: String
    public let firmwareRevision: String
    public let supportsCD: Bool
    public let supportsDVD: Bool
    public let supportsBD: Bool
    public let mediaPresent: Bool
    public let mediaType: String
    public let mediaIsBlank: Bool
    public let mediaIsOverwritable: Bool
    public let freeSectors: Int64
    public let totalSectors: Int64
    public let supportedSpeedsKBps: [Double]
    public let isBusy: Bool

    public var displayTitle: String {
        let combined = "\(vendor) \(product)".trimmingCharacters(in: .whitespaces)
        return combined.isEmpty ? "光盘刻录机 (\(id))" : combined
    }

    public var mediaStatusSummary: String {
        guard mediaPresent else { return "未检测到光盘" }
        let state = mediaIsBlank ? "空白可写" : (mediaIsOverwritable ? "可覆写" : "已写入/只读")
        let sectors = freeSectors > 0 ? " · 可写 \(freeSectors.formatted()) 扇区" : ""
        return "\(mediaType)（\(state)\(sectors)）"
    }

    public var mediaFamilyHint: DiscFamily? {
        let upper = mediaType.uppercased()
        if upper.contains("BD") { return .bd }
        if upper.contains("DVD") { return .dvd }
        if upper.contains("CD") { return .cd }
        return nil
    }
}

public enum BurnSpeedOption: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case x1 = "1x"
    case x2 = "2x"
    case x4 = "4x"
    case x8 = "8x"
    case x10 = "10x"
    case x16 = "16x"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return "自动（推荐最低稳定倍速）"
        case .x1: return "1×"
        case .x2: return "2×"
        case .x4: return "4×"
        case .x8: return "8×"
        case .x10: return "10×"
        case .x16: return "16×"
        }
    }

    public var multiplier: Double? {
        switch self {
        case .auto: return nil
        case .x1: return 1
        case .x2: return 2
        case .x4: return 4
        case .x8: return 8
        case .x10: return 10
        case .x16: return 16
        }
    }

    /// Returns kilobytes per second for DiscRecording / MMC `SET CD SPEED`.
    public func speedKBps(for family: DiscFamily) -> Double? {
        guard let m = multiplier else { return nil }
        switch family {
        case .cd: return m * 176.4
        case .dvd: return m * 1385.0
        case .bd: return m * 4496.0
        }
    }
}

public enum BurnPhase: String, Sendable {
    case preparing = "准备刻录环境"
    case prefilling = "预填充缓冲区"
    case writing = "正在流式写入"
    case closing = "正在封盘收尾"
    case verifying = "正在校验光盘"
    case ejecting = "正在弹出光盘"
    case completed = "刻录完成"
    case cancelled = "已取消"
    case failed = "刻录失败"
}

public struct BurnProgressSnapshot: Sendable {
    public let phase: BurnPhase
    public let fraction: Double
    public let generatedBytes: Int64
    public let writtenBytes: Int64
    public let totalBytes: Int64
    public let bufferFillFraction: Double
    public let speedMBps: Double?
    public let elapsedSeconds: Double
    public let message: String

    public init(
        phase: BurnPhase,
        fraction: Double,
        generatedBytes: Int64 = 0,
        writtenBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        bufferFillFraction: Double = 0,
        speedMBps: Double? = nil,
        elapsedSeconds: Double = 0,
        message: String = ""
    ) {
        self.phase = phase
        self.fraction = max(0, min(1, fraction))
        self.generatedBytes = generatedBytes
        self.writtenBytes = writtenBytes
        self.totalBytes = totalBytes
        self.bufferFillFraction = max(0, min(1, bufferFillFraction))
        self.speedMBps = speedMBps
        self.elapsedSeconds = elapsedSeconds
        self.message = message
    }
}

public struct BurnJobConfiguration: Sendable {
    public let drive: OpticalDriveInfo
    public let payload: StreamBurnPayload
    public let speed: BurnSpeedOption
    public let verifyAfterBurn: Bool
    public let ejectAfterBurn: Bool
    public let bufferCapacityBytes: Int
    public let prefillBytes: Int

    public init(
        drive: OpticalDriveInfo,
        payload: StreamBurnPayload,
        speed: BurnSpeedOption = .x2,
        verifyAfterBurn: Bool = false,
        ejectAfterBurn: Bool = true,
        bufferCapacityBytes: Int = 64 * 1024 * 1024,
        prefillBytes: Int = 32 * 1024 * 1024
    ) {
        self.drive = drive
        self.payload = payload
        self.speed = speed
        self.verifyAfterBurn = verifyAfterBurn
        self.ejectAfterBurn = ejectAfterBurn
        self.bufferCapacityBytes = bufferCapacityBytes
        self.prefillBytes = prefillBytes
    }
}

public enum BurnEngineError: LocalizedError, Sendable {
    case deviceNotFound(String)
    case mediaNotReady(String)
    case unsupportedMedia(String)
    case exclusiveAccessDenied(String)
    case scsiCommandFailed(command: String, senseKey: UInt8, asc: UInt8, ascq: UInt8)
    case streamGeneratorFailed(String)
    case burnFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .deviceNotFound(let id):
            return "未找到目标光驱：\(id)。请确认 USB 连接正常且供电充足。"
        case .mediaNotReady(let msg):
            return "光盘介质未就绪：\(msg)"
        case .unsupportedMedia(let msg):
            return "不支持的介质类型：\(msg)"
        case .exclusiveAccessDenied(let msg):
            return "无法获取光驱独占写入权限（\(msg)）。请检查是否有「音乐」App、Finder 或其他刻录程序正在占用光驱。"
        case let .scsiCommandFailed(cmd, sk, asc, ascq):
            return String(
                format: "MMC/SCSI 命令 %@ 执行失败（Sense %02X/%02X/%02X）。若是外置轻薄 USB 光驱，请确认辅助供电线已接入独立电源。",
                cmd, sk, asc, ascq
            )
        case .streamGeneratorFailed(let msg):
            return "底层光盘流生成失败：\(msg)"
        case .burnFailed(let msg):
            return "刻录失败：\(msg)"
        case .cancelled:
            return "刻录任务已取消。"
        }
    }
}
