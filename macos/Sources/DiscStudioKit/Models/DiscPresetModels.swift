import Foundation

public struct CdDiscPresetDefinition: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var description: String
    public var sectors: Int64
    public var innerRadiusMm: Double
    public var outerRadiusMm: Double
    public var linearVelocityMmPerSecond: Double?
    public var contributor: String?
    public var pitchLinear: Double?
    public var pitchQuadratic: Double?
    public var pitchCubic: Double?
    public var usableSectors: Int64?

    public func toGeometry() -> ProjectGeometry {
        ProjectGeometry(
            innerRadiusMm: innerRadiusMm,
            outerRadiusMm: outerRadiusMm,
            sectors: sectors,
            pitchLinear: pitchLinear ?? 0,
            pitchQuadratic: pitchQuadratic ?? 0,
            pitchCubic: pitchCubic ?? 0,
            usableSectors: usableSectors
        )
    }
}

public struct DvdDiscPresetDefinition: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var description: String
    public var totalSectors: Int64
    public var innerRadiusMm: Double
    public var outerRadiusMm: Double
    public var channelBitLengthNm: Double?
    public var pitchLinear: Double?
    public var pitchQuadratic: Double?
    public var pitchCubic: Double?
    public var contributor: String?
    public var usableSectors: Int64?

    public func toGeometry() -> ProjectGeometry {
        ProjectGeometry(
            innerRadiusMm: innerRadiusMm,
            outerRadiusMm: outerRadiusMm,
            sectors: totalSectors,
            pitchLinear: pitchLinear ?? 0,
            pitchQuadratic: pitchQuadratic ?? 0,
            pitchCubic: pitchCubic ?? 0,
            usableSectors: usableSectors
        )
    }
}

public struct BluRayDiscPresetDefinition: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var description: String
    public var totalSectors: Int64
    public var innerRadiusMm: Double
    public var outerRadiusMm: Double
    public var invertMapping: Bool?
    public var contributor: String?
    public var pitchLinear: Double?
    public var pitchQuadratic: Double?
    public var pitchCubic: Double?
    public var usableSectors: Int64?

    public func toGeometry() -> ProjectGeometry {
        ProjectGeometry(
            innerRadiusMm: innerRadiusMm,
            outerRadiusMm: outerRadiusMm,
            sectors: totalSectors,
            pitchLinear: pitchLinear ?? 0,
            pitchQuadratic: pitchQuadratic ?? 0,
            pitchCubic: pitchCubic ?? 0,
            usableSectors: usableSectors
        )
    }
}

/// Unified schema 4 disc preset catalog matching `DiscPresetJsonDocument`.
public struct DiscPresetCatalog: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var cdPresets: [CdDiscPresetDefinition]
    public var dvdPresets: [DvdDiscPresetDefinition]
    public var bluRayPresets: [BluRayDiscPresetDefinition]?
    public var disabledCdPresetIds: [String]?
    public var disabledDvdPresetIds: [String]?
    public var disabledBluRayPresetIds: [String]?

    public static let empty = DiscPresetCatalog(
        schemaVersion: 4,
        cdPresets: [],
        dvdPresets: [],
        bluRayPresets: []
    )

    public var allBluRayPresets: [BluRayDiscPresetDefinition] {
        bluRayPresets ?? []
    }
}

/// Unified UI display item for template galleries and preset pickers.
public struct UnifiedDiscPreset: Identifiable, Hashable, Sendable {
    public let id: String
    public let family: DiscFamily
    public let displayName: String
    public let description: String
    public let contributor: String?
    public let geometry: ProjectGeometry
    public let bluRayInvertMapping: Bool

    public init(
        id: String,
        family: DiscFamily,
        displayName: String,
        description: String,
        contributor: String? = nil,
        geometry: ProjectGeometry,
        bluRayInvertMapping: Bool = false
    ) {
        self.id = id
        self.family = family
        self.displayName = displayName
        self.description = description
        self.contributor = contributor
        self.geometry = geometry
        self.bluRayInvertMapping = bluRayInvertMapping
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(family)
        hasher.combine(id)
    }

    public static func == (lhs: UnifiedDiscPreset, rhs: UnifiedDiscPreset) -> Bool {
        lhs.family == rhs.family && lhs.id == rhs.id
    }
}

public extension DiscPresetCatalog {
    func presets(for family: DiscFamily) -> [UnifiedDiscPreset] {
        switch family {
        case .cd:
            return cdPresets.map { p in
                UnifiedDiscPreset(
                    id: p.id,
                    family: .cd,
                    displayName: p.displayName,
                    description: p.description,
                    contributor: p.contributor,
                    geometry: p.toGeometry()
                )
            }
        case .dvd:
            return dvdPresets.map { p in
                UnifiedDiscPreset(
                    id: p.id,
                    family: .dvd,
                    displayName: p.displayName,
                    description: p.description,
                    contributor: p.contributor,
                    geometry: p.toGeometry()
                )
            }
        case .bd:
            return allBluRayPresets.map { p in
                UnifiedDiscPreset(
                    id: p.id,
                    family: .bd,
                    displayName: p.displayName,
                    description: p.description,
                    contributor: p.contributor,
                    geometry: p.toGeometry(),
                    bluRayInvertMapping: p.invertMapping ?? false
                )
            }
        }
    }
}
