import Foundation

public enum WorkspaceTab: String, CaseIterable, Identifiable, Sendable {
    case design
    case preview
    case export
    case burn
    case calibration

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .design: return "设计"
        case .preview: return "预览"
        case .export: return "导出"
        case .burn: return "刻录"
        case .calibration: return "标定"
        }
    }

    public var systemImage: String {
        switch self {
        case .design: return "square.stack.3d.up"
        case .preview: return "eye.circle"
        case .export: return "square.and.arrow.up"
        case .burn: return "opticaldisc"
        case .calibration: return "scope"
        }
    }

    public var shortcutDigit: Character {
        switch self {
        case .design: return "1"
        case .preview: return "2"
        case .export: return "3"
        case .burn: return "4"
        case .calibration: return "5"
        }
    }

    public var nextWorkflowStep: WorkspaceTab? {
        switch self {
        case .design: return .preview
        case .preview: return .export
        case .export: return .burn
        case .burn, .calibration: return nil
        }
    }
}

public struct DataRegionMm: Codable, Equatable, Sendable {
    public var innerRadiusMm: Double
    public var outerRadiusMm: Double

    public init(innerRadiusMm: Double, outerRadiusMm: Double) {
        self.innerRadiusMm = innerRadiusMm
        self.outerRadiusMm = outerRadiusMm
    }
}

public struct DataRegionPlanResult: Codable, Equatable, Sendable {
    public var regions: [DataRegionMm]
    public var fileCount: Int
    public var drawingStartSector: Int64
    public var drawingEndSectorExclusive: Int64
    public var outputOuterRadiusMm: Double
    public var capacityExceeded: Bool
    public var errorMessage: String?

    public static let empty = DataRegionPlanResult(
        regions: [],
        fileCount: 0,
        drawingStartSector: 0,
        drawingEndSectorExclusive: 0,
        outputOuterRadiusMm: 58.0,
        capacityExceeded: false,
        errorMessage: nil
    )
}

public enum CompositeResolution: Int, Codable, CaseIterable, Identifiable, Sendable {
    case standard8K = 8192
    case ultra16K = 16384

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .standard8K: return "8192 × 8192 px（标准，推荐）"
        case .ultra16K: return "16384 × 16384 px（超清，需约 1 GB 临时内存）"
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var compositeResolution: CompositeResolution
    public var defaultProjectsDirectory: String
    public var cacheDirectory: String
    public var customBridgePath: String
    public var verifyAfterBurn: Bool
    public var enableHaptics: Bool

    public init(
        compositeResolution: CompositeResolution = .standard8K,
        defaultProjectsDirectory: String = AppSettings.systemDefaultProjectsDirectory,
        cacheDirectory: String = AppSettings.systemDefaultCacheDirectory,
        customBridgePath: String = "",
        verifyAfterBurn: Bool = false,
        enableHaptics: Bool = true
    ) {
        self.compositeResolution = compositeResolution
        self.defaultProjectsDirectory = defaultProjectsDirectory
        self.cacheDirectory = cacheDirectory
        self.customBridgePath = customBridgePath
        self.verifyAfterBurn = verifyAfterBurn
        self.enableHaptics = enableHaptics
    }

    public static var systemDefaultProjectsDirectory: String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents")
        return docs.appendingPathComponent("DiscImageStudio Projects", isDirectory: true).path
    }

    public static var systemDefaultCacheDirectory: String {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("com.discimagestudio.mac", isDirectory: true).path
    }

    public static var userPresetsPath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("DiscImageStudio", isDirectory: true)
            .appendingPathComponent("disc-presets.json")
            .path
    }
}

public struct RecentProjectEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var discFamily: DiscFamily
    public var lastOpenedUtc: Date

    public init(path: String, name: String, discFamily: DiscFamily, lastOpenedUtc: Date = Date()) {
        self.path = path
        self.name = name
        self.discFamily = discFamily
        self.lastOpenedUtc = lastOpenedUtc
    }
}
