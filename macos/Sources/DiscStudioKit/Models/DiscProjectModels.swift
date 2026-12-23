import Foundation

/// Optical disc family matching `ProjectDocument.DiscFamily` ("cd" / "dvd" / "bd").
public enum DiscFamily: String, Codable, CaseIterable, Identifiable, Sendable {
    case cd = "cd"
    case dvd = "dvd"
    case bd = "bd"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cd: return "CD"
        case .dvd: return "DVD"
        case .bd: return "Blu-ray"
        }
    }

    public var mediaSubtitle: String {
        switch self {
        case .cd: return "CD-R / CD-RW"
        case .dvd: return "DVD±R / DVD±RW (4.7 GB)"
        case .bd: return "BD-R / BD-RE (25 GB)"
        }
    }

    public var defaultPreviewSize: Int {
        switch self {
        case .cd: return 1600
        case .dvd: return 1200
        case .bd: return 2048
        }
    }

    public var defaultExtension: String {
        switch self {
        case .cd: return "wav"
        case .dvd, .bd: return "iso"
        }
    }

    public var sectorAlignment: Int64 {
        switch self {
        case .cd: return 1
        case .dvd: return 16
        case .bd: return 32
        }
    }

    public func defaultUsableSectors(for totalSectors: Int64) -> Int64 {
        switch self {
        case .cd: return max(1, totalSectors - 2)
        case .dvd: return max(16, (totalSectors - 608) / 16 * 16)
        case .bd: return max(32, totalSectors / 32 * 32)
        }
    }
}

/// Disc physical geometry matching `DiscImageStudio.Core.ProjectGeometry`.
public struct ProjectGeometry: Codable, Equatable, Sendable {
    public var innerRadiusMm: Double
    public var outerRadiusMm: Double
    public var sectors: Int64
    public var pitchLinear: Double
    public var pitchQuadratic: Double
    public var pitchCubic: Double
    public var usableSectors: Int64?

    public init(
        innerRadiusMm: Double,
        outerRadiusMm: Double,
        sectors: Int64,
        pitchLinear: Double = 0,
        pitchQuadratic: Double = 0,
        pitchCubic: Double = 0,
        usableSectors: Int64? = nil
    ) {
        self.innerRadiusMm = innerRadiusMm
        self.outerRadiusMm = outerRadiusMm
        self.sectors = sectors
        self.pitchLinear = pitchLinear
        self.pitchQuadratic = pitchQuadratic
        self.pitchCubic = pitchCubic
        self.usableSectors = usableSectors
    }

    public func effectiveUsableSectors(for family: DiscFamily) -> Int64 {
        usableSectors ?? family.defaultUsableSectors(for: sectors)
    }

    /// Approximate outer radius of the usable writable area for design canvas scaling.
    public func usableOuterRadiusMm(for family: DiscFamily) -> Double {
        let usable = Double(effectiveUsableSectors(for: family))
        let total = Double(max(1, sectors))
        if usable >= total { return outerRadiusMm }
        let ratio = max(0.0, min(1.0, usable / total))
        let r0Sq = innerRadiusMm * innerRadiusMm
        let r1Sq = outerRadiusMm * outerRadiusMm
        return Foundation.sqrt(r0Sq + (r1Sq - r0Sq) * ratio)
    }

    public var summaryText: String {
        let usableText = usableSectors.map { " / 可用 \($0.formatted())" } ?? ""
        return String(
            format: "r₀ %.3f mm · r₁ %.3f mm · %@ 扇区%@",
            innerRadiusMm,
            outerRadiusMm,
            sectors.formatted(),
            usableText
        )
    }
}

/// Single design layer matching `DiscImageStudio.Core.ProjectLayer`.
public struct ProjectLayer: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var imagePath: String
    public var visible: Bool
    public var translateXMm: Double
    public var translateYMm: Double
    public var rotationDeg: Double
    public var scale: Double

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        imagePath: String,
        visible: Bool = true,
        translateXMm: Double = 0,
        translateYMm: Double = 0,
        rotationDeg: Double = 0,
        scale: Double = 1.0
    ) {
        self.id = id
        self.name = name
        self.imagePath = imagePath
        self.visible = visible
        self.translateXMm = translateXMm
        self.translateYMm = translateYMm
        self.rotationDeg = rotationDeg
        self.scale = scale
    }
}

/// Output settings matching `DiscImageStudio.Core.ProjectOutputs`.
public struct ProjectOutputs: Codable, Equatable, Sendable {
    public var outputPath: String
    public var writeCue: Bool
    public var dataDirectory: String
    public var volumeLabel: String
    public var interleave: Bool
    public var filesAtOuterRing: Bool
    public var dvdReadCompatibility: Bool
    public var outerRingBleed: Bool
    public var dvdReadCompatibilityMode: String?
    public var dvdUseRgbk: Bool
    public var cdUseRgbk: Bool

    public init(
        outputPath: String = "",
        writeCue: Bool = true,
        dataDirectory: String = "",
        volumeLabel: String = "DISC_IMAGE",
        interleave: Bool = true,
        filesAtOuterRing: Bool = false,
        dvdReadCompatibility: Bool = false,
        outerRingBleed: Bool = false,
        dvdReadCompatibilityMode: String? = nil,
        dvdUseRgbk: Bool = false,
        cdUseRgbk: Bool = false
    ) {
        self.outputPath = outputPath
        self.writeCue = writeCue
        self.dataDirectory = dataDirectory
        self.volumeLabel = volumeLabel
        self.interleave = interleave
        self.filesAtOuterRing = filesAtOuterRing
        self.dvdReadCompatibility = dvdReadCompatibility
        self.outerRingBleed = outerRingBleed
        self.dvdReadCompatibilityMode = dvdReadCompatibilityMode
        self.dvdUseRgbk = dvdUseRgbk
        self.cdUseRgbk = cdUseRgbk
    }

    enum CodingKeys: String, CodingKey {
        case outputPath, writeCue, dataDirectory, volumeLabel, interleave
        case filesAtOuterRing, dvdReadCompatibility, outerRingBleed
        case dvdReadCompatibilityMode, dvdUseRgbk, cdUseRgbk
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        outputPath = try c.decodeIfPresent(String.self, forKey: .outputPath) ?? ""
        writeCue = try c.decodeIfPresent(Bool.self, forKey: .writeCue) ?? true
        dataDirectory = try c.decodeIfPresent(String.self, forKey: .dataDirectory) ?? ""
        volumeLabel = try c.decodeIfPresent(String.self, forKey: .volumeLabel) ?? "DISC_IMAGE"
        interleave = try c.decodeIfPresent(Bool.self, forKey: .interleave) ?? true
        filesAtOuterRing = try c.decodeIfPresent(Bool.self, forKey: .filesAtOuterRing) ?? false
        dvdReadCompatibility = try c.decodeIfPresent(Bool.self, forKey: .dvdReadCompatibility) ?? false
        outerRingBleed = try c.decodeIfPresent(Bool.self, forKey: .outerRingBleed) ?? false
        dvdReadCompatibilityMode = try c.decodeIfPresent(String.self, forKey: .dvdReadCompatibilityMode)
        dvdUseRgbk = try c.decodeIfPresent(Bool.self, forKey: .dvdUseRgbk) ?? false
        cdUseRgbk = try c.decodeIfPresent(Bool.self, forKey: .cdUseRgbk) ?? false
    }
}

/// Blu-ray polarity and diffraction artwork mode matching `ProjectBluRaySettings`.
public struct ProjectBluRaySettings: Codable, Equatable, Sendable {
    public var invertMapping: Bool
    public var useDiffraction: Bool

    public init(invertMapping: Bool = false, useDiffraction: Bool = false) {
        self.invertMapping = invertMapping
        self.useDiffraction = useDiffraction
    }

    enum CodingKeys: String, CodingKey {
        case invertMapping, useDiffraction
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        invertMapping = try c.decodeIfPresent(Bool.self, forKey: .invertMapping) ?? false
        useDiffraction = try c.decodeIfPresent(Bool.self, forKey: .useDiffraction) ?? false
    }
}

/// Shared tone mapping curve matching `DiscImageStudio.Core.ToneProfile`.
public struct ToneProfile: Codable, Equatable, Sendable {
    public var ditherStrength: Double
    public var levels: Int
    public var brightness: Double
    public var srgbLinearization: Bool

    public static let photo = ToneProfile(ditherStrength: 0.75, levels: 2, brightness: 0, srgbLinearization: false)
    public static let legacyBinary = ToneProfile(ditherStrength: 0, levels: 2, brightness: 0, srgbLinearization: false)

    public init(
        ditherStrength: Double = 0.75,
        levels: Int = 2,
        brightness: Double = 0,
        srgbLinearization: Bool = false
    ) {
        self.ditherStrength = ditherStrength
        self.levels = levels
        self.brightness = brightness
        self.srgbLinearization = srgbLinearization
    }

    public func normalized(for family: DiscFamily) -> ToneProfile {
        ToneProfile(
            ditherStrength: max(0, min(1, ditherStrength.isFinite ? ditherStrength : 0)),
            levels: (family == .cd && levels == 4) ? 4 : 2,
            brightness: max(-64, min(64, brightness.isFinite ? brightness : 0)),
            srgbLinearization: srgbLinearization
        )
    }
}

/// On-disk `.discproj` project document (schemaVersion 2), bidirectionally compatible with Windows.
public struct ProjectDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var name: String
    public var discFamily: DiscFamily
    public var geometry: ProjectGeometry
    public var layers: [ProjectLayer]
    public var outputs: ProjectOutputs
    public var calibrationSessionPath: String?
    public var thumbnailPngBase64: String?
    public var createdUtc: Date
    public var modifiedUtc: Date
    public var tone: ToneProfile?
    public var bluRay: ProjectBluRaySettings?

    public init(
        schemaVersion: Int = ProjectDocument.currentSchemaVersion,
        name: String,
        discFamily: DiscFamily,
        geometry: ProjectGeometry,
        layers: [ProjectLayer] = [],
        outputs: ProjectOutputs = ProjectOutputs(),
        calibrationSessionPath: String? = nil,
        thumbnailPngBase64: String? = nil,
        createdUtc: Date = Date(),
        modifiedUtc: Date = Date(),
        tone: ToneProfile? = .photo,
        bluRay: ProjectBluRaySettings? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.name = name
        self.discFamily = discFamily
        self.geometry = geometry
        self.layers = layers
        self.outputs = outputs
        self.calibrationSessionPath = calibrationSessionPath
        self.thumbnailPngBase64 = thumbnailPngBase64
        self.createdUtc = createdUtc
        self.modifiedUtc = modifiedUtc
        self.tone = tone
        self.bluRay = discFamily == .bd ? (bluRay ?? ProjectBluRaySettings()) : nil
    }

    public var effectiveTone: ToneProfile {
        (tone ?? .legacyBinary).normalized(for: discFamily)
    }

    public var isColorArtworkEnabled: Bool {
        switch discFamily {
        case .cd: return outputs.cdUseRgbk
        case .dvd: return outputs.dvdUseRgbk
        case .bd: return bluRay?.useDiffraction ?? false
        }
    }

    public static func makeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func makeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let str = try dec.singleValueContainer().decode(String.self)
            let isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = isoFrac.date(from: str) { return date }
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            if let date = iso.date(from: str) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: dec.codingPath, debugDescription: "Invalid ISO8601 date: \(str)"))
        }
        return decoder
    }
}
