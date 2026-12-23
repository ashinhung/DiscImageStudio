import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders the project's millimetre-space layer stack into a square composite PNG
/// whose centre is the disc centre and whose width/height equals `2 × usableOuterRadiusMm`.
/// Mirrors Windows `DesignComposer` coordinate semantics (+x right, +y down, clockwise rotation).
public enum DiscDesignComposer {
    public enum ComposeError: LocalizedError {
        case invalidOutputSize
        case contextCreationFailed
        case pngEncodeFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidOutputSize: return "合成图尺寸无效。"
            case .contextCreationFailed: return "无法创建 CoreGraphics 渲染上下文。"
            case .pngEncodeFailed(let path): return "写入合成图 PNG 失败：\(path)"
            }
        }
    }

    /// Computes a layer's base fitted size in millimetres (scale = 1.0 fits inside the outer diameter).
    public static func baseFittedSizeMm(imagePixelSize: CGSize, outerRadiusMm: Double) -> CGSize {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0 else { return .zero }
        let diameterMm = outerRadiusMm * 2.0
        let aspect = imagePixelSize.width / imagePixelSize.height
        if aspect >= 1.0 {
            return CGSize(width: diameterMm, height: diameterMm / aspect)
        } else {
            return CGSize(width: diameterMm * aspect, height: diameterMm)
        }
    }

    /// Renders all visible layers to a PNG file inside an `autoreleasepool` so 8192/16384 px
    /// buffers (~256 MB / ~1 GB) are reclaimed immediately after writing to disk.
    public static func renderToPNG(
        layers: [ProjectLayer],
        outerRadiusMm: Double,
        pixelSize: Int,
        outputURL: URL,
        backgroundWhite: Bool = false
    ) throws {
        guard pixelSize >= 64, pixelSize <= 16384 else {
            throw ComposeError.invalidOutputSize
        }

        try autoreleasepool {
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let ctx = CGContext(
                data: nil,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: pixelSize * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                throw ComposeError.contextCreationFailed
            }

            ctx.interpolationQuality = .high
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)

            if backgroundWhite {
                ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
            } else {
                ctx.clear(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
            }

            // Flip coordinate system to top-left origin (+x right, +y down) matching Windows WPF canvas.
            ctx.translateBy(x: 0, y: CGFloat(pixelSize))
            ctx.scaleBy(x: 1, y: -1)

            let pxPerMm = Double(pixelSize) / (outerRadiusMm * 2.0)
            let centerPx = Double(pixelSize) / 2.0

            // Layers are stored top-first (index 0 is frontmost), so draw bottom-to-top.
            for layer in layers.reversed() where layer.visible {
                guard let cgImage = loadImage(atPath: layer.imagePath, maxTargetPixels: pixelSize) else {
                    continue
                }
                let baseMm = baseFittedSizeMm(
                    imagePixelSize: CGSize(width: cgImage.width, height: cgImage.height),
                    outerRadiusMm: outerRadiusMm
                )
                let drawWidth = baseMm.width * layer.scale * pxPerMm
                let drawHeight = baseMm.height * layer.scale * pxPerMm

                ctx.saveGState()
                let tx = centerPx + layer.translateXMm * pxPerMm
                let ty = centerPx + layer.translateYMm * pxPerMm
                ctx.translateBy(x: tx, y: ty)
                ctx.rotate(by: layer.rotationDeg * Double.pi / 180.0)
                // Undo the vertical flip locally so the bitmap draws right-side up.
                ctx.scaleBy(x: 1, y: -1)
                let rect = CGRect(x: -drawWidth / 2.0, y: -drawHeight / 2.0, width: drawWidth, height: drawHeight)
                ctx.draw(cgImage, in: rect)
                ctx.restoreGState()
            }

            guard let cgOutput = ctx.makeImage() else {
                throw ComposeError.contextCreationFailed
            }

            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            guard let destination = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                throw ComposeError.pngEncodeFailed(outputURL.path)
            }
            CGImageDestinationAddImage(destination, cgOutput, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw ComposeError.pngEncodeFailed(outputURL.path)
            }
        }
    }

    /// Renders a 256×256 base64 PNG thumbnail embedded into `.discproj`.
    public static func renderThumbnailBase64(layers: [ProjectLayer], outerRadiusMm: Double) -> String? {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("dis-thumb-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        do {
            try renderToPNG(
                layers: layers,
                outerRadiusMm: outerRadiusMm,
                pixelSize: 256,
                outputURL: tempURL,
                backgroundWhite: false
            )
            let data = try Data(contentsOf: tempURL)
            return data.base64EncodedString()
        } catch {
            return nil
        }
    }

    /// Loads bitmap images (or rasterizes vector images) safely using ImageIO / NSImage.
    public static func loadImage(atPath path: String, maxTargetPixels: Int) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        // Fast path via ImageIO with optional downsampling for interactive previews.
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(64, maxTargetPixels),
            ]
            if let img = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return img
            }
            if let img = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return img
            }
        }

        // Fallback via NSImage (handles PDF/EPS and macOS-supported vector representations).
        if let nsImage = NSImage(contentsOf: url) {
            var rect = CGRect(origin: .zero, size: nsImage.size)
            if rect.width <= 0 || rect.height <= 0 {
                rect = CGRect(x: 0, y: 0, width: CGFloat(min(maxTargetPixels, 2048)), height: CGFloat(min(maxTargetPixels, 2048)))
            }
            return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }

        return nil
    }
}
