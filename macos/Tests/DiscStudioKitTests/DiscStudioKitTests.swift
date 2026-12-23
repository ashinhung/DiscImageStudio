import DiscBurnEngine
import DiscStudioKit
import Foundation
import XCTest

final class DiscStudioKitTests: XCTestCase {
    func testProjectDocumentSchema2RoundTrip() throws {
        let doc = ProjectDocument(
            name: "macOS Native Test",
            discFamily: .bd,
            geometry: ProjectGeometry(
                innerRadiusMm: 24.0,
                outerRadiusMm: 58.0,
                sectors: 12_219_392,
                pitchLinear: 0.001,
                pitchQuadratic: -0.0002,
                pitchCubic: 0.00003,
                usableSectors: 12_219_392
            ),
            layers: [
                ProjectLayer(
                    id: "layer-1",
                    name: "Cover",
                    imagePath: "/tmp/cover.png",
                    visible: true,
                    translateXMm: 1.5,
                    translateYMm: -2.0,
                    rotationDeg: 15.0,
                    scale: 0.95
                ),
            ],
            outputs: ProjectOutputs(
                outputPath: "/tmp/out.iso",
                writeCue: false,
                dataDirectory: "",
                volumeLabel: "BD_ART",
                interleave: false,
                filesAtOuterRing: true
            ),
            tone: .photo,
            bluRay: ProjectBluRaySettings(invertMapping: false, useDiffraction: true)
        )

        let data = try ProjectDocument.makeJSONEncoder().encode(doc)
        let decoded = try ProjectDocument.makeJSONDecoder().decode(ProjectDocument.self, from: data)
        XCTAssertEqual(decoded.schemaVersion, 2)
        XCTAssertEqual(decoded.discFamily, .bd)
        XCTAssertEqual(decoded.geometry, doc.geometry)
        XCTAssertEqual(decoded.layers, doc.layers)
        XCTAssertEqual(decoded.bluRay?.useDiffraction, true)
        XCTAssertTrue(decoded.isColorArtworkEnabled)
    }

    func testBoundedRingBufferConcurrentTransfer() throws {
        let buffer = BoundedRingBuffer(capacity: 128 * 1024)
        let totalSize = 512 * 1024
        var source = [UInt8](repeating: 0, count: totalSize)
        for i in 0..<totalSize {
            source[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7)
        }

        let producerExp = expectation(description: "producer")
        DispatchQueue.global(qos: .userInitiated).async {
            var offset = 0
            while offset < totalSize {
                let len = min(4096, totalSize - offset)
                let ok = source.withUnsafeBufferPointer { ptr in
                    buffer.write(UnsafeBufferPointer(start: ptr.baseAddress!.advanced(by: offset), count: len))
                }
                XCTAssertTrue(ok)
                offset += len
            }
            buffer.finishWriting()
            producerExp.fulfill()
        }

        try buffer.waitForPrefill(targetBytes: 64 * 1024)
        var received = [UInt8](repeating: 0, count: totalSize)
        let count = try received.withUnsafeMutableBufferPointer { dst in
            try buffer.readExactly(into: dst.baseAddress!, count: totalSize)
        }

        wait(for: [producerExp], timeout: 5.0)
        XCTAssertEqual(count, totalSize)
        XCTAssertEqual(received, source)
    }

    func testUsableOuterRadiusScaling() {
        let geom = ProjectGeometry(innerRadiusMm: 24.0, outerRadiusMm: 58.0, sectors: 2_295_104, usableSectors: 2_294_496)
        let rOut = geom.usableOuterRadiusMm(for: .dvd)
        XCTAssertLessThan(rOut, 58.0)
        XCTAssertGreaterThan(rOut, 57.9)
    }
}
