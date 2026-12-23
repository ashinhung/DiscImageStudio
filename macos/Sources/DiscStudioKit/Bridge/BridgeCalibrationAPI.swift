import Foundation

/// Calibration RPC extensions on `BridgeClient` exposing the full 3-stage calibration math
/// (`calibration.createTarget`, `generateTarget`, `fitWideBand`, `fitBoundary`, `fitCross`,
/// `predictOutline`, `loadSession`, `saveSession`) directly from `DiscImageStudio.Core`.
public extension BridgeClient {
    func predictCalibrationOutline(
        targetJSON: AnyCodable,
        actualJSON: AnyCodable,
        minRadiusMm: Double,
        maxRadiusMm: Double,
        rotationRadians: Double = 0,
        armIndex: Int = 0
    ) async throws -> [CalibrationPoint] {
        struct Params: Encodable {
            let target: AnyCodable
            let actual: AnyCodable
            let minRadiusMm: Double
            let maxRadiusMm: Double
            let rotationRadians: Double
            let armIndex: Int
        }
        struct Res: Decodable {
            let points: [CalibrationPoint]
        }
        let res: Res = try await call(
            method: "calibration.predictOutline",
            params: Params(
                target: targetJSON,
                actual: actualJSON,
                minRadiusMm: minRadiusMm,
                maxRadiusMm: maxRadiusMm,
                rotationRadians: rotationRadians,
                armIndex: armIndex
            )
        )
        return res.points
    }

    func generateCalibrationTarget(
        targetJSON: AnyCodable,
        outputPath: String,
        cdInterleave: Bool = true,
        onProgress: (@Sendable (BridgeProgress) -> Void)? = nil
    ) async throws -> ExportImageResult {
        struct Params: Encodable {
            let target: AnyCodable
            let outputPath: String
            let cdInterleave: Bool
        }
        return try await call(
            method: "calibration.generateTarget",
            params: Params(target: targetJSON, outputPath: outputPath, cdInterleave: cdInterleave),
            onProgress: onProgress
        )
    }
}
