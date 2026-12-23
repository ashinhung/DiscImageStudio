import Foundation

public struct CalibrationPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var radius: Double {
        Foundation.hypot(x, y)
    }
}

public enum CalibrationStage: String, Codable, CaseIterable, Identifiable, Sendable {
    case coarse
    case boundary
    case fine

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .coarse: return "一 · 粗标定（宽带 + 角度标记）"
        case .boundary: return "二 · 边界标定（分段明暗交界）"
        case .fine: return "三 · 精细标定（十字臂 + 三次轨距）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .coarse: return "粗标定"
        case .boundary: return "边界标定"
        case .fine: return "精细标定"
        }
    }

    public var guidance: String {
        switch self {
        case .coarse:
            return "在矫正照片同一侧由内向外依次点击三条宽带的 6 个边界（1内/1外/2内/2外/3内/3外）。"
        case .boundary:
            return "沿清晰可见的明暗交界连续描点，遇到反光可分段跳过；合计覆盖至少 55% 绘图环宽。"
        case .fine:
            return "从盘心向外沿一条清晰的十字细臂中线均匀描点；12 点以上且覆盖 60% 环宽可拟合三次轨距分布。"
        }
    }
}

public struct CalibrationBoundarySegment: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var points: [CalibrationPoint]

    enum CodingKeys: String, CodingKey {
        case points
    }

    public init(id: UUID = UUID(), points: [CalibrationPoint] = []) {
        self.id = id
        self.points = points
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = UUID()
        points = try c.decode([CalibrationPoint].self, forKey: .points)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(points, forKey: .points)
    }
}

public struct CalibrationCrossTrace: Codable, Equatable, Sendable {
    public var armIndex: Int
    public var points: [CalibrationPoint]

    public init(armIndex: Int = 0, points: [CalibrationPoint] = []) {
        self.armIndex = armIndex
        self.points = points
    }
}

public struct CalibrationRingObservation: Codable, Equatable, Sendable {
    public var ringIndex: Int
    public var radiusMm: Double
    public var points: [CalibrationPoint]?

    public init(ringIndex: Int, radiusMm: Double, points: [CalibrationPoint]? = nil) {
        self.ringIndex = ringIndex
        self.radiusMm = radiusMm
        self.points = points
    }
}

public struct SuggestedContoursResult: Codable, Equatable, Sendable {
    public var imageWidth: Int
    public var imageHeight: Int
    public var outer: [CalibrationPoint]
    public var hole: [CalibrationPoint]
}

public struct RectifiedPhotoResult: Codable, Equatable, Sendable {
    public var outputPath: String
    public var pixelSize: Int
    public var canvasOuterRadiusMm: Double
    public var outerRmsPixels: Double
    public var holeRmsPixels: Double
    public var discToSourceMatrix9: [Double]
}

public struct CalibrationFitCandidateSummary: Codable, Identifiable, Equatable, Sendable {
    public var id: String { "\(innerRadiusMm)-\(outerRadiusMm)-\(rmsErrorMm)" }
    public var innerRadiusMm: Double
    public var outerRadiusMm: Double
    public var pitchLinear: Double
    public var pitchQuadratic: Double
    public var pitchCubic: Double
    public var rotationRadians: Double
    public var rmsErrorMm: Double
    public var maxErrorMm: Double
    public var outlierCount: Int

    public init(
        innerRadiusMm: Double,
        outerRadiusMm: Double,
        pitchLinear: Double = 0,
        pitchQuadratic: Double = 0,
        pitchCubic: Double = 0,
        rotationRadians: Double = 0,
        rmsErrorMm: Double = 0,
        maxErrorMm: Double = 0,
        outlierCount: Int = 0
    ) {
        self.innerRadiusMm = innerRadiusMm
        self.outerRadiusMm = outerRadiusMm
        self.pitchLinear = pitchLinear
        self.pitchQuadratic = pitchQuadratic
        self.pitchCubic = pitchCubic
        self.rotationRadians = rotationRadians
        self.rmsErrorMm = rmsErrorMm
        self.maxErrorMm = maxErrorMm
        self.outlierCount = outlierCount
    }
}
