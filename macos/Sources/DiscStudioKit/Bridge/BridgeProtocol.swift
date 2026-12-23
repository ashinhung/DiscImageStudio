import Foundation

public struct BridgeError: LocalizedError, Sendable {
    public let code: String
    public let message: String
    public let details: String?

    public init(code: String, message: String, details: String? = nil) {
        self.code = code
        self.message = message
        self.details = details
    }

    public var errorDescription: String? {
        message
    }
}

public struct BridgeProgress: Sendable {
    public let requestId: String
    public let stage: String
    public let message: String
    public let fraction: Double?
    public let completedBytes: Int64?
    public let totalBytes: Int64?
    public let elapsedSeconds: Double?

    public init(
        requestId: String,
        stage: String,
        message: String,
        fraction: Double? = nil,
        completedBytes: Int64? = nil,
        totalBytes: Int64? = nil,
        elapsedSeconds: Double? = nil
    ) {
        self.requestId = requestId
        self.stage = stage
        self.message = message
        self.fraction = fraction
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.elapsedSeconds = elapsedSeconds
    }
}

public struct BridgeCapabilities: Codable, Sendable {
    public struct ColorSupport: Codable, Sendable {
        public let cdRgbk: Bool
        public let dvdRgbk: Bool
        public let bluRayDiffraction: Bool
    }

    public struct PresetCounts: Codable, Sendable {
        public let cd: Int
        public let dvd: Int
        public let bd: Int
    }

    public let protocolVersion: Int
    public let projectSchemaVersion: Int
    public let presetSchemaVersion: Int
    public let families: [String]
    public let colorArtwork: ColorSupport
    public let streaming: Bool
    public let calibrationStages: [String]
    public let builtInPresets: PresetCounts
}

public struct ColorSupportCheck: Codable, Sendable {
    public let supported: Bool
    public let profileId: String?
    public let mediaKind: String?
    public let mode: String?
}

public struct ExportImageResult: Codable, Sendable {
    public let outputPath: String
    public let cueSheetPath: String?
    public let bytesWritten: Int64?
    public let summary: String?
}

public struct StreamEventFrame: Codable, Sendable {
    public let event: String
    public let stage: String?
    public let message: String?
    public let fraction: Double?
    public let completedBytes: Int64?
    public let totalBytes: Int64?
    public let elapsedSeconds: Double?
    public let errorCode: String?
}

/// Request serialized to `disc-image-studio-bridge stream --request-base64`.
public struct StreamBurnPayload: Codable, Sendable {
    public var discFamily: String
    public var sourceImage: String?
    public var geometry: ProjectGeometry
    public var tone: ToneProfile?
    public var interleave: Bool
    public var dataDirectory: String?
    public var volumeLabel: String
    public var filesAtOuterRing: Bool
    public var invertMapping: Bool
    public var dvdReadCompatibility: Bool
    public var dvdReadCompatibilityMode: String?
    public var useColor: Bool
    public var cdLittleEndian: Bool

    public init(
        discFamily: DiscFamily,
        sourceImage: String?,
        geometry: ProjectGeometry,
        tone: ToneProfile?,
        interleave: Bool = true,
        dataDirectory: String? = nil,
        volumeLabel: String = "DISC_IMAGE",
        filesAtOuterRing: Bool = false,
        invertMapping: Bool = false,
        dvdReadCompatibility: Bool = false,
        dvdReadCompatibilityMode: String? = nil,
        useColor: Bool = false,
        cdLittleEndian: Bool = true
    ) {
        self.discFamily = discFamily.rawValue
        self.sourceImage = sourceImage
        self.geometry = geometry
        self.tone = tone
        self.interleave = interleave
        self.dataDirectory = dataDirectory
        self.volumeLabel = volumeLabel
        self.filesAtOuterRing = filesAtOuterRing
        self.invertMapping = invertMapping
        self.dvdReadCompatibility = dvdReadCompatibility
        self.dvdReadCompatibilityMode = dvdReadCompatibilityMode
        self.useColor = useColor
        self.cdLittleEndian = cdLittleEndian
    }
}

/// Type-erased Codable wrapper for dynamic JSON-RPC payloads.
public struct AnyCodable: Codable, @unchecked Sendable {
    public let value: Any

    public init(_ value: Any) {
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int64.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            value = array.map { $0.value }
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            value = dict.mapValues { $0.value }
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON type")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case is NSNull:
            try container.encodeNil()
        case let bool as Bool:
            try container.encode(bool)
        case let int as Int:
            try container.encode(int)
        case let int64 as Int64:
            try container.encode(int64)
        case let double as Double:
            try container.encode(double)
        case let string as String:
            try container.encode(string)
        case let encodable as Encodable:
            try encodable.encode(to: encoder)
        default:
            throw EncodingError.invalidValue(value, .init(codingPath: encoder.codingPath, debugDescription: "Unsupported value"))
        }
    }
}
