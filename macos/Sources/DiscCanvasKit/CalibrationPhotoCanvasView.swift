import AppKit
import DiscStudioKit
import SwiftUI

/// Interactive high-resolution calibration photo canvas featuring:
/// - Smooth pan/zoom for up to 8192×8192 disc photos
/// - Draggable 8+8 outer-edge (cyan) and spindle-hole (orange) rectification control points
/// - Rectified-stage measurement tracing (wide-band 6 points / boundary segments / fine cross trace)
/// - 4× circular magnifying Loupe around the cursor during active dragging for sub-pixel accuracy
/// - Predicted calibration curve overlay
public struct CalibrationPhotoCanvasView: NSViewRepresentable {
    public enum InteractionMode: Equatable {
        case contours   // Dragging 8 outer + 8 hole points on raw photo (pixel coords)
        case trace      // Clicking/dragging points on rectified disc photo (mm coords)
    }

    public var imagePath: String?
    public var mode: InteractionMode
    public var canvasOuterRadiusMm: Double
    public var physicalOuterRadiusMm: Double
    public var outerBoundary: [CalibrationPoint]
    public var holeBoundary: [CalibrationPoint]
    public var tracePoints: [CalibrationPoint]
    public var predictedCurve: [CalibrationPoint]

    public var onUpdateOuterPoint: (Int, CalibrationPoint) -> Void
    public var onUpdateHolePoint: (Int, CalibrationPoint) -> Void
    public var onAddTracePoint: (CalibrationPoint) -> Void

    public init(
        imagePath: String?,
        mode: InteractionMode,
        canvasOuterRadiusMm: Double = 63.0,
        physicalOuterRadiusMm: Double = 60.0,
        outerBoundary: [CalibrationPoint],
        holeBoundary: [CalibrationPoint],
        tracePoints: [CalibrationPoint],
        predictedCurve: [CalibrationPoint],
        onUpdateOuterPoint: @escaping (Int, CalibrationPoint) -> Void,
        onUpdateHolePoint: @escaping (Int, CalibrationPoint) -> Void,
        onAddTracePoint: @escaping (CalibrationPoint) -> Void
    ) {
        self.imagePath = imagePath
        self.mode = mode
        self.canvasOuterRadiusMm = canvasOuterRadiusMm
        self.physicalOuterRadiusMm = physicalOuterRadiusMm
        self.outerBoundary = outerBoundary
        self.holeBoundary = holeBoundary
        self.tracePoints = tracePoints
        self.predictedCurve = predictedCurve
        self.onUpdateOuterPoint = onUpdateOuterPoint
        self.onUpdateHolePoint = onUpdateHolePoint
        self.onAddTracePoint = onAddTracePoint
    }

    public func makeNSView(context: Context) -> CalibrationPhotoNSView {
        let view = CalibrationPhotoNSView()
        view.onUpdateOuterPoint = onUpdateOuterPoint
        view.onUpdateHolePoint = onUpdateHolePoint
        view.onAddTracePoint = onAddTracePoint
        return view
    }

    public func updateNSView(_ nsView: CalibrationPhotoNSView, context: Context) {
        nsView.setImage(path: imagePath)
        nsView.mode = mode
        nsView.canvasOuterRadiusMm = canvasOuterRadiusMm
        nsView.physicalOuterRadiusMm = physicalOuterRadiusMm
        nsView.outerBoundary = outerBoundary
        nsView.holeBoundary = holeBoundary
        nsView.tracePoints = tracePoints
        nsView.predictedCurve = predictedCurve
        nsView.onUpdateOuterPoint = onUpdateOuterPoint
        nsView.onUpdateHolePoint = onUpdateHolePoint
        nsView.onAddTracePoint = onAddTracePoint
        nsView.needsDisplay = true
    }
}

public final class CalibrationPhotoNSView: NSView {
    public var mode: CalibrationPhotoCanvasView.InteractionMode = .contours
    public var canvasOuterRadiusMm: Double = 63.0
    public var physicalOuterRadiusMm: Double = 60.0
    public var outerBoundary: [CalibrationPoint] = []
    public var holeBoundary: [CalibrationPoint] = []
    public var tracePoints: [CalibrationPoint] = []
    public var predictedCurve: [CalibrationPoint] = []

    public var onUpdateOuterPoint: ((Int, CalibrationPoint) -> Void)?
    public var onUpdateHolePoint: ((Int, CalibrationPoint) -> Void)?
    public var onAddTracePoint: ((CalibrationPoint) -> Void)?

    private var loadedPath: String?
    private var cgImage: CGImage?
    private var zoomScale: Double = 1.0
    private var panOffset = CGPoint.zero

    private enum DragTarget {
        case none
        case outer(Int)
        case hole(Int)
        case pan(startMouse: CGPoint, startPan: CGPoint)
    }

    private var dragTarget: DragTarget = .none
    private var loupeCursorPt: CGPoint?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public func setImage(path: String?) {
        guard path != loadedPath else { return }
        loadedPath = path
        if let path {
            cgImage = DiscDesignComposer.loadImage(atPath: path, maxTargetPixels: 4096)
        } else {
            cgImage = nil
        }
        zoomScale = 1.0
        panOffset = .zero
        needsDisplay = true
    }

    private func imageDrawRect() -> CGRect {
        guard let cgImage else { return bounds.insetBy(dx: 24, dy: 24) }
        let iw = Double(cgImage.width)
        let ih = Double(cgImage.height)
        let bw = max(1.0, Double(bounds.width) - 32.0)
        let bh = max(1.0, Double(bounds.height) - 32.0)
        let fit = min(bw / iw, bh / ih) * zoomScale
        let w = iw * fit
        let h = ih * fit
        let x = Double(bounds.midX) + Double(panOffset.x) - w / 2.0
        let y = Double(bounds.midY) + Double(panOffset.y) - h / 2.0
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private func imgPixelToView(_ p: CalibrationPoint, in rect: CGRect) -> CGPoint {
        guard let cgImage else { return .zero }
        let fx = p.x / Double(cgImage.width)
        let fy = p.y / Double(cgImage.height)
        return CGPoint(x: rect.minX + CGFloat(fx) * rect.width, y: rect.minY + CGFloat(fy) * rect.height)
    }

    private func viewToImgPixel(_ pt: CGPoint, in rect: CGRect) -> CalibrationPoint {
        guard let cgImage else { return CalibrationPoint(x: 0, y: 0) }
        let x = Double((pt.x - rect.minX) / rect.width) * Double(cgImage.width)
        let y = Double((pt.y - rect.minY) / rect.height) * Double(cgImage.height)
        return CalibrationPoint(
            x: max(0, min(Double(cgImage.width - 1), x)),
            y: max(0, min(Double(cgImage.height - 1), y))
        )
    }

    private func discMmToView(_ p: CalibrationPoint, in rect: CGRect) -> CGPoint {
        let fx = (p.x + canvasOuterRadiusMm) / (2.0 * canvasOuterRadiusMm)
        let fy = (p.y + canvasOuterRadiusMm) / (2.0 * canvasOuterRadiusMm)
        return CGPoint(x: rect.minX + CGFloat(fx) * rect.width, y: rect.minY + CGFloat(fy) * rect.height)
    }

    private func viewToDiscMm(_ pt: CGPoint, in rect: CGRect) -> CalibrationPoint {
        let fx = Double((pt.x - rect.minX) / rect.width)
        let fy = Double((pt.y - rect.minY) / rect.height)
        return CalibrationPoint(
            x: fx * (2.0 * canvasOuterRadiusMm) - canvasOuterRadiusMm,
            y: fy * (2.0 * canvasOuterRadiusMm) - canvasOuterRadiusMm
        )
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor.underPageBackgroundColor.cgColor)
        ctx.fill(bounds)

        guard let cgImage else {
            let msg = NSAttributedString(
                string: "导入标定盘照片后，可在此对准盘缘/中心孔并描点标定",
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]
            )
            let s = msg.size()
            msg.draw(at: CGPoint(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2))
            return
        }

        let rect = imageDrawRect()
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cgImage, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()

        if mode == .contours {
            drawContourRing(outerBoundary, color: NSColor.systemCyan, in: ctx, rect: rect)
            drawContourRing(holeBoundary, color: NSColor.systemOrange, in: ctx, rect: rect)
        } else {
            // Draw physical outer & hole reference rings on rectified canvas
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let ppm = Double(rect.width) / (2.0 * canvasOuterRadiusMm)
            drawRefCircle(center: center, radius: CGFloat(physicalOuterRadiusMm * ppm), color: NSColor.systemCyan.withAlphaComponent(0.75), in: ctx)
            drawRefCircle(center: center, radius: CGFloat(7.5 * ppm), color: NSColor.systemOrange.withAlphaComponent(0.75), in: ctx)

            // Predicted calibration curve
            if predictedCurve.count >= 2 {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.systemGreen.cgColor)
                ctx.setLineWidth(2.0)
                for (idx, pt) in predictedCurve.enumerated() {
                    let vp = discMmToView(pt, in: rect)
                    if idx == 0 { ctx.move(to: vp) } else { ctx.addLine(to: vp) }
                }
                ctx.strokePath()
                ctx.restoreGState()
            }

            // User traced points
            if !tracePoints.isEmpty {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.systemYellow.withAlphaComponent(0.85).cgColor)
                ctx.setLineWidth(1.2)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                for (idx, pt) in tracePoints.enumerated() {
                    let vp = discMmToView(pt, in: rect)
                    if idx == 0 { ctx.move(to: vp) } else { ctx.addLine(to: vp) }
                }
                ctx.strokePath()
                ctx.restoreGState()

                for pt in tracePoints {
                    let vp = discMmToView(pt, in: rect)
                    drawPin(at: vp, color: NSColor.systemYellow, in: ctx)
                }
            }
        }

        // 4× circular Loupe magnifier during active point placement/dragging
        if let cursor = loupeCursorPt {
            drawLoupe(around: cursor, image: cgImage, imageRect: rect, in: ctx)
        }
    }

    private func drawContourRing(_ points: [CalibrationPoint], color: NSColor, in ctx: CGContext, rect: CGRect) {
        guard !points.isEmpty else { return }
        ctx.saveGState()
        ctx.setStrokeColor(color.withAlphaComponent(0.7).cgColor)
        ctx.setLineWidth(1.2)
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        for (i, p) in points.enumerated() {
            let vp = imgPixelToView(p, in: rect)
            if i == 0 { ctx.move(to: vp) } else { ctx.addLine(to: vp) }
        }
        ctx.closePath()
        ctx.strokePath()
        ctx.restoreGState()

        for p in points {
            drawPin(at: imgPixelToView(p, in: rect), color: color, in: ctx)
        }
    }

    private func drawPin(at pt: CGPoint, color: NSColor, in ctx: CGContext) {
        let r: CGFloat = 5.0
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.7).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
        ctx.restoreGState()
    }

    private func drawRefCircle(center: CGPoint, radius: CGFloat, color: NSColor, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(1.0)
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.restoreGState()
    }

    private func drawLoupe(around cursor: CGPoint, image: CGImage, imageRect: CGRect, in ctx: CGContext) {
        let loupeRadius: CGFloat = 62
        let offsetY: CGFloat = cursor.y > 160 ? -96 : 96
        let center = CGPoint(x: max(loupeRadius + 10, min(bounds.width - loupeRadius - 10, cursor.x)), y: cursor.y + offsetY)
        let loupeRect = CGRect(x: center.x - loupeRadius, y: center.y - loupeRadius, width: loupeRadius * 2, height: loupeRadius * 2)

        let px = viewToImgPixel(cursor, in: imageRect)
        let cropHalf: CGFloat = 24
        let cropRect = CGRect(
            x: max(0, CGFloat(px.x) - cropHalf),
            y: max(0, CGFloat(px.y) - cropHalf),
            width: cropHalf * 2,
            height: cropHalf * 2
        )
        guard let cropped = image.cropping(to: cropRect) else { return }

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 14, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.addEllipse(in: loupeRect)
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addEllipse(in: loupeRect)
        ctx.clip()
        ctx.interpolationQuality = .none
        ctx.translateBy(x: loupeRect.minX, y: loupeRect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cropped, in: CGRect(origin: .zero, size: loupeRect.size))
        ctx.restoreGState()

        // Crosshair inside Loupe
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.systemYellow.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: center.x - 14, y: center.y))
        ctx.addLine(to: CGPoint(x: center.x + 14, y: center.y))
        ctx.move(to: CGPoint(x: center.x, y: center.y - 14))
        ctx.addLine(to: CGPoint(x: center.x, y: center.y + 14))
        ctx.strokePath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(2.0)
        ctx.strokeEllipse(in: loupeRect)
        ctx.restoreGState()
    }

    // MARK: - Interaction

    public override func magnify(with event: NSEvent) {
        zoomScale = max(0.5, min(12.0, zoomScale * (1.0 + Double(event.magnification))))
        needsDisplay = true
    }

    public override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            zoomScale = max(0.5, min(12.0, zoomScale * (1.0 + Double(event.scrollingDeltaY) * 0.015)))
        } else {
            panOffset.x += event.scrollingDeltaX
            panOffset.y += event.scrollingDeltaY
        }
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        guard cgImage != nil else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let rect = imageDrawRect()

        if mode == .contours {
            for (idx, p) in outerBoundary.enumerated() {
                if hypot(pt.x - imgPixelToView(p, in: rect).x, pt.y - imgPixelToView(p, in: rect).y) <= 10 {
                    dragTarget = .outer(idx)
                    loupeCursorPt = pt
                    needsDisplay = true
                    return
                }
            }
            for (idx, p) in holeBoundary.enumerated() {
                if hypot(pt.x - imgPixelToView(p, in: rect).x, pt.y - imgPixelToView(p, in: rect).y) <= 10 {
                    dragTarget = .hole(idx)
                    loupeCursorPt = pt
                    needsDisplay = true
                    return
                }
            }
            dragTarget = .pan(startMouse: pt, startPan: panOffset)
        } else {
            let mm = viewToDiscMm(pt, in: rect)
            if mm.radius <= physicalOuterRadiusMm {
                onAddTracePoint?(mm)
                loupeCursorPt = pt
                needsDisplay = true
            }
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let rect = imageDrawRect()
        switch dragTarget {
        case .none:
            break
        case .outer(let idx):
            loupeCursorPt = pt
            onUpdateOuterPoint?(idx, viewToImgPixel(pt, in: rect))
        case .hole(let idx):
            loupeCursorPt = pt
            onUpdateHolePoint?(idx, viewToImgPixel(pt, in: rect))
        case let .pan(startMouse, startPan):
            panOffset = CGPoint(x: startPan.x + (pt.x - startMouse.x), y: startPan.y + (pt.y - startMouse.y))
        }
        needsDisplay = true
    }

    public override func mouseUp(with event: NSEvent) {
        dragTarget = .none
        loupeCursorPt = nil
        needsDisplay = true
    }
}
