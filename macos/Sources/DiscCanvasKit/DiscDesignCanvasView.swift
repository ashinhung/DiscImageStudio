import AppKit
import DiscStudioKit
import SwiftUI

/// Native AppKit interactive optical disc canvas supporting:
/// - Trackpad pinch-to-zoom, two-finger layer rotation, and smooth pan
/// - Magnetic center/axis snapping with macOS `NSHapticFeedbackManager` alignment haptics
/// - Realistic CD/DVD/BD disc geometry (60 mm edge, 7.5 mm hole, writable annulus)
/// - Theme-blue occupied data-region overlay rings rendered above artwork
/// - Direct Finder drag-and-drop image import
public struct DiscDesignCanvasView: NSViewRepresentable {
    public var discFamily: DiscFamily
    public var geometry: ProjectGeometry
    public var layers: [ProjectLayer]
    public var selectedLayerId: String?
    public var dataRegions: [DataRegionMm]
    public var enableHaptics: Bool
    @Binding public var zoomScale: Double

    public var onSelectLayer: (String?) -> Void
    public var onUpdateLayer: (ProjectLayer, Bool) -> Void // (layer, isCommit)
    public var onDropFiles: ([URL]) -> Void

    public init(
        discFamily: DiscFamily,
        geometry: ProjectGeometry,
        layers: [ProjectLayer],
        selectedLayerId: String?,
        dataRegions: [DataRegionMm],
        enableHaptics: Bool = true,
        zoomScale: Binding<Double>,
        onSelectLayer: @escaping (String?) -> Void,
        onUpdateLayer: @escaping (ProjectLayer, Bool) -> Void,
        onDropFiles: @escaping ([URL]) -> Void
    ) {
        self.discFamily = discFamily
        self.geometry = geometry
        self.layers = layers
        self.selectedLayerId = selectedLayerId
        self.dataRegions = dataRegions
        self.enableHaptics = enableHaptics
        self._zoomScale = zoomScale
        self.onSelectLayer = onSelectLayer
        self.onUpdateLayer = onUpdateLayer
        self.onDropFiles = onDropFiles
    }

    public func makeNSView(context: Context) -> DiscDesignNSView {
        let view = DiscDesignNSView()
        view.onSelectLayer = onSelectLayer
        view.onUpdateLayer = onUpdateLayer
        view.onDropFiles = onDropFiles
        view.onZoomChanged = { newZoom in
            DispatchQueue.main.async {
                self.zoomScale = newZoom
            }
        }
        return view
    }

    public func updateNSView(_ nsView: DiscDesignNSView, context: Context) {
        nsView.discFamily = discFamily
        nsView.geometry = geometry
        nsView.layers = layers
        nsView.selectedLayerId = selectedLayerId
        nsView.dataRegions = dataRegions
        nsView.enableHaptics = enableHaptics
        if abs(nsView.zoomScale - zoomScale) > 0.001 {
            nsView.zoomScale = zoomScale
        }
        nsView.onSelectLayer = onSelectLayer
        nsView.onUpdateLayer = onUpdateLayer
        nsView.onDropFiles = onDropFiles
        nsView.needsDisplay = true
    }
}

public final class DiscDesignNSView: NSView {
    public var discFamily: DiscFamily = .dvd
    public var geometry: ProjectGeometry = ProjectGeometry(innerRadiusMm: 24.0, outerRadiusMm: 58.0, sectors: 2_295_104)
    public var layers: [ProjectLayer] = []
    public var selectedLayerId: String?
    public var dataRegions: [DataRegionMm] = []
    public var enableHaptics: Bool = true
    public var zoomScale: Double = 1.0 {
        didSet {
            zoomScale = max(0.35, min(6.0, zoomScale))
            needsDisplay = true
        }
    }

    public var onSelectLayer: ((String?) -> Void)?
    public var onUpdateLayer: ((ProjectLayer, Bool) -> Void)?
    public var onDropFiles: (([URL]) -> Void)?
    public var onZoomChanged: ((Double) -> Void)?

    private var panOffsetPt = CGPoint.zero
    private var imageCache: [String: CGImage] = [:]
    private var isDropHighlighted = false

    private enum DragMode {
        case none
        case pan(startMouse: CGPoint, startPan: CGPoint)
        case moveLayer(initial: ProjectLayer, startMm: CGPoint)
        case scaleLayer(initial: ProjectLayer, startDistMm: Double)
        case rotateLayer(initial: ProjectLayer, startAngleRad: Double)
    }

    private var dragMode: DragMode = .none
    private var snappedX = false
    private var snappedY = false
    private var snappedAngle = false
    private var hudText: String?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func resetViewport() {
        panOffsetPt = .zero
        zoomScale = 1.0
        onZoomChanged?(1.0)
        needsDisplay = true
    }

    // MARK: - Coordinate Mapping (mm <-> view pt)

    private var usableOuterRadiusMm: Double {
        geometry.usableOuterRadiusMm(for: discFamily)
    }

    private var pointsPerMm: Double {
        let minDim = Double(min(bounds.width, bounds.height))
        let baseScale = max(1.0, (minDim - 48.0) / 132.0) // 120 mm physical disc + margin
        return baseScale * zoomScale
    }

    private var discCenterPt: CGPoint {
        CGPoint(
            x: bounds.midX + panOffsetPt.x,
            y: bounds.midY + panOffsetPt.y
        )
    }

    private func ptToMm(_ pt: CGPoint) -> CGPoint {
        let ppm = pointsPerMm
        return CGPoint(
            x: (Double(pt.x - discCenterPt.x)) / ppm,
            y: (Double(pt.y - discCenterPt.y)) / ppm
        )
    }

    private func mmToPt(_ mm: CGPoint) -> CGPoint {
        let ppm = pointsPerMm
        return CGPoint(
            x: discCenterPt.x + CGFloat(Double(mm.x) * ppm),
            y: discCenterPt.y + CGFloat(Double(mm.y) * ppm)
        )
    }

    // MARK: - Drawing

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // Subtle dark studio or adaptive canvas backdrop
        let bgColor = NSColor.underPageBackgroundColor
        ctx.setFillColor(bgColor.cgColor)
        ctx.fill(bounds)

        let center = discCenterPt
        let ppm = pointsPerMm
        let physicalOuterPt = CGFloat(60.0 * ppm)
        let innerRecordPt = CGFloat(geometry.innerRadiusMm * ppm)
        let outerRecordPt = CGFloat(usableOuterRadiusMm * ppm)
        let holePt = CGFloat(7.5 * ppm)

        // 1. Physical optical disc base with subtle shadow & polycarbonate sheen
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 6), blur: 20, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        let discRect = CGRect(x: center.x - physicalOuterPt, y: center.y - physicalOuterPt, width: physicalOuterPt * 2, height: physicalOuterPt * 2)
        ctx.addEllipse(in: discRect)
        ctx.setFillColor(discBaseColor().cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Subtle radial gradient simulating optical disc dye layer
        ctx.saveGState()
        let recordAnnulus = CGMutablePath()
        recordAnnulus.addEllipse(in: CGRect(x: center.x - outerRecordPt, y: center.y - outerRecordPt, width: outerRecordPt * 2, height: outerRecordPt * 2))
        recordAnnulus.addEllipse(in: CGRect(x: center.x - innerRecordPt, y: center.y - innerRecordPt, width: innerRecordPt * 2, height: innerRecordPt * 2))
        ctx.addPath(recordAnnulus)
        ctx.clip(using: .evenOdd)

        if let grad = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: discDyeGradientColors() as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: center.x - outerRecordPt, y: center.y - outerRecordPt),
                end: CGPoint(x: center.x + outerRecordPt, y: center.y + outerRecordPt),
                options: []
            )
        }
        ctx.restoreGState()

        // 2. Render visible artwork layers clipped to physical disc (dimmed outside writable annulus)
        ctx.saveGState()
        let discClip = CGMutablePath()
        discClip.addEllipse(in: discRect)
        discClip.addEllipse(in: CGRect(x: center.x - holePt, y: center.y - holePt, width: holePt * 2, height: holePt * 2))
        ctx.addPath(discClip)
        ctx.clip(using: .evenOdd)

        for layer in layers.reversed() where layer.visible {
            drawLayer(layer, in: ctx, center: center, ppm: ppm)
        }

        // Soft vignette outside writable recording ring
        let maskPath = CGMutablePath()
        maskPath.addEllipse(in: discRect)
        maskPath.addEllipse(in: CGRect(x: center.x - outerRecordPt, y: center.y - outerRecordPt, width: outerRecordPt * 2, height: outerRecordPt * 2))
        maskPath.addEllipse(in: CGRect(x: center.x - innerRecordPt, y: center.y - innerRecordPt, width: innerRecordPt * 2, height: innerRecordPt * 2))
        ctx.addPath(maskPath)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 3. Disc physical & recording guide rings
        drawCircle(in: ctx, center: center, radius: physicalOuterPt, stroke: NSColor.separatorColor, width: 1.0, dashed: false)
        drawCircle(in: ctx, center: center, radius: outerRecordPt, stroke: NSColor.controlAccentColor.withAlphaComponent(0.65), width: 1.0, dashed: true)
        drawCircle(in: ctx, center: center, radius: innerRecordPt, stroke: NSColor.controlAccentColor.withAlphaComponent(0.65), width: 1.0, dashed: true)

        // Center spindle hole cutout
        ctx.saveGState()
        let holeRect = CGRect(x: center.x - holePt, y: center.y - holePt, width: holePt * 2, height: holePt * 2)
        ctx.setFillColor(bgColor.cgColor)
        ctx.fillEllipse(in: holeRect)
        ctx.setStrokeColor(NSColor.separatorColor.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: holeRect)
        ctx.restoreGState()

        // 4. Selection bounding box, corner scale handles, and rotation handle
        if let selectedId = selectedLayerId,
           let layer = layers.first(where: { $0.id == selectedId }) {
            drawSelectionOverlay(for: layer, in: ctx, center: center, ppm: ppm)
        }

        // 5. Data-region occupied rings drawn ABOVE artwork & selection (matching upstream v1.8)
        for region in dataRegions {
            let rIn = CGFloat(region.innerRadiusMm * ppm)
            let rOut = CGFloat(region.outerRadiusMm * ppm)
            guard rOut > rIn else { continue }
            ctx.saveGState()
            let path = CGMutablePath()
            path.addEllipse(in: CGRect(x: center.x - rOut, y: center.y - rOut, width: rOut * 2, height: rOut * 2))
            path.addEllipse(in: CGRect(x: center.x - rIn, y: center.y - rIn, width: rIn * 2, height: rIn * 2))
            ctx.addPath(path)
            ctx.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.32).cgColor)
            ctx.fillPath(using: .evenOdd)
            drawCircle(in: ctx, center: center, radius: rIn, stroke: NSColor.controlAccentColor.withAlphaComponent(0.85), width: 1.0, dashed: false)
            drawCircle(in: ctx, center: center, radius: rOut, stroke: NSColor.controlAccentColor.withAlphaComponent(0.85), width: 1.0, dashed: false)
            ctx.restoreGState()
        }

        // 6. Magnetic alignment snap guides
        if snappedX {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.systemYellow.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: center.x, y: center.y - physicalOuterPt - 10))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y + physicalOuterPt + 10))
            ctx.strokePath()
            ctx.restoreGState()
        }
        if snappedY {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.systemYellow.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: center.x - physicalOuterPt - 10, y: center.y))
            ctx.addLine(to: CGPoint(x: center.x + physicalOuterPt + 10, y: center.y))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 7. Live transform HUD pill & drop highlight ring
        if let hudText {
            drawHUD(text: hudText, in: ctx)
        }
        if isDropHighlighted {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(3.0)
            ctx.stroke(bounds.insetBy(dx: 4, dy: 4))
            ctx.restoreGState()
        }
    }

    private func cachedImage(for path: String) -> CGImage? {
        if let img = imageCache[path] { return img }
        if let loaded = DiscDesignComposer.loadImage(atPath: path, maxTargetPixels: 2048) {
            imageCache[path] = loaded
            return loaded
        }
        return nil
    }

    private func drawLayer(_ layer: ProjectLayer, in ctx: CGContext, center: CGPoint, ppm: Double) {
        guard let img = cachedImage(for: layer.imagePath) else { return }
        let baseMm = DiscDesignComposer.baseFittedSizeMm(
            imagePixelSize: CGSize(width: img.width, height: img.height),
            outerRadiusMm: usableOuterRadiusMm
        )
        let w = CGFloat(baseMm.width * layer.scale * ppm)
        let h = CGFloat(baseMm.height * layer.scale * ppm)
        let tx = center.x + CGFloat(layer.translateXMm * ppm)
        let ty = center.y + CGFloat(layer.translateYMm * ppm)

        ctx.saveGState()
        ctx.translateBy(x: tx, y: ty)
        ctx.rotate(by: CGFloat(layer.rotationDeg * Double.pi / 180.0))
        ctx.scaleBy(x: 1, y: -1) // unflip for CGContext.draw in flipped NSView
        ctx.draw(img, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        ctx.restoreGState()
    }

    private func drawSelectionOverlay(for layer: ProjectLayer, in ctx: CGContext, center: CGPoint, ppm: Double) {
        let pixelSize: CGSize
        if let img = cachedImage(for: layer.imagePath) {
            pixelSize = CGSize(width: img.width, height: img.height)
        } else {
            pixelSize = CGSize(width: 512, height: 512)
        }
        let baseMm = DiscDesignComposer.baseFittedSizeMm(imagePixelSize: pixelSize, outerRadiusMm: usableOuterRadiusMm)
        let w = CGFloat(baseMm.width * layer.scale * ppm)
        let h = CGFloat(baseMm.height * layer.scale * ppm)
        let tx = center.x + CGFloat(layer.translateXMm * ppm)
        let ty = center.y + CGFloat(layer.translateYMm * ppm)

        ctx.saveGState()
        ctx.translateBy(x: tx, y: ty)
        ctx.rotate(by: CGFloat(layer.rotationDeg * Double.pi / 180.0))

        let box = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.stroke(box)

        // Rotation stem & knob
        let rotY = -h / 2 - 22
        ctx.move(to: CGPoint(x: 0, y: -h / 2))
        ctx.addLine(to: CGPoint(x: 0, y: rotY))
        ctx.strokePath()
        drawHandle(in: ctx, at: CGPoint(x: 0, y: rotY), fill: NSColor.controlAccentColor)

        // Four corner scale knobs
        for corner in [
            CGPoint(x: -w / 2, y: -h / 2),
            CGPoint(x: w / 2, y: -h / 2),
            CGPoint(x: w / 2, y: h / 2),
            CGPoint(x: -w / 2, y: h / 2),
        ] {
            drawHandle(in: ctx, at: corner, fill: NSColor.white)
        }
        ctx.restoreGState()
    }

    private func drawHandle(in ctx: CGContext, at pt: CGPoint, fill: NSColor) {
        let r: CGFloat = 5.0
        let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
        ctx.setFillColor(fill.cgColor)
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: rect)
    }

    private func drawCircle(in ctx: CGContext, center: CGPoint, radius: CGFloat, stroke: NSColor, width: CGFloat, dashed: Bool) {
        ctx.saveGState()
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(width)
        if dashed { ctx.setLineDash(phase: 0, lengths: [4, 4]) }
        ctx.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.restoreGState()
    }

    private func drawHUD(text: String, in ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let pill = CGRect(x: 14, y: bounds.height - size.height - 22, width: size.width + 18, height: size.height + 10)
        ctx.saveGState()
        let path = CGPath(roundedRect: pill, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
        ctx.fillPath()
        str.draw(at: CGPoint(x: pill.minX + 9, y: pill.minY + 5))
        ctx.restoreGState()
    }

    private func discBaseColor() -> NSColor {
        switch discFamily {
        case .cd: return NSColor(calibratedRed: 0.78, green: 0.84, blue: 0.86, alpha: 1)
        case .dvd: return NSColor(calibratedRed: 0.56, green: 0.48, blue: 0.72, alpha: 1)
        case .bd: return NSColor(calibratedRed: 0.42, green: 0.54, blue: 0.74, alpha: 1)
        }
    }

    private func discDyeGradientColors() -> [CGColor] {
        switch discFamily {
        case .cd:
            return [
                NSColor(calibratedRed: 0.86, green: 0.91, blue: 0.90, alpha: 0.9).cgColor,
                NSColor(calibratedRed: 0.72, green: 0.84, blue: 0.86, alpha: 0.9).cgColor,
                NSColor(calibratedRed: 0.84, green: 0.88, blue: 0.92, alpha: 0.9).cgColor,
            ]
        case .dvd:
            return [
                NSColor(calibratedRed: 0.62, green: 0.52, blue: 0.80, alpha: 0.85).cgColor,
                NSColor(calibratedRed: 0.44, green: 0.36, blue: 0.66, alpha: 0.85).cgColor,
                NSColor(calibratedRed: 0.58, green: 0.50, blue: 0.78, alpha: 0.85).cgColor,
            ]
        case .bd:
            return [
                NSColor(calibratedRed: 0.46, green: 0.60, blue: 0.84, alpha: 0.85).cgColor,
                NSColor(calibratedRed: 0.28, green: 0.40, blue: 0.64, alpha: 0.85).cgColor,
                NSColor(calibratedRed: 0.44, green: 0.58, blue: 0.82, alpha: 0.85).cgColor,
            ]
        }
    }

    // MARK: - Trackpad Gestures & Mouse Interaction

    public override func magnify(with event: NSEvent) {
        let factor = 1.0 + Double(event.magnification)
        zoomScale = max(0.35, min(6.0, zoomScale * factor))
        onZoomChanged?(zoomScale)
    }

    public override func rotate(with event: NSEvent) {
        guard let selectedId = selectedLayerId,
              var layer = layers.first(where: { $0.id == selectedId })
        else { return }
        layer.rotationDeg -= Double(event.rotation)
        let isCommit = event.phase == .ended || event.phase == .cancelled
        onUpdateLayer?(layer, isCommit)
        hudText = String(format: "旋转 %.1f°", layer.rotationDeg)
        if isCommit { hudText = nil }
        needsDisplay = true
    }

    public override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let delta = Double(event.scrollingDeltaY) * 0.01
            zoomScale = max(0.35, min(6.0, zoomScale * (1.0 + delta)))
            onZoomChanged?(zoomScale)
        } else {
            panOffsetPt.x += event.scrollingDeltaX
            panOffsetPt.y += event.scrollingDeltaY
            needsDisplay = true
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragMode = .pan(startMouse: pt, startPan: panOffsetPt)
    }

    public override func rightMouseDragged(with event: NSEvent) {
        guard case let .pan(startMouse, startPan) = dragMode else { return }
        let pt = convert(event.locationInWindow, from: nil)
        panOffsetPt = CGPoint(x: startPan.x + (pt.x - startMouse.x), y: startPan.y + (pt.y - startMouse.y))
        needsDisplay = true
    }

    public override func rightMouseUp(with event: NSEvent) {
        dragMode = .none
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        let mm = ptToMm(pt)

        // Check handles of currently selected layer first
        if let selectedId = selectedLayerId,
           let layer = layers.first(where: { $0.id == selectedId }) {
            let localPt = transformToLayerLocalPt(pt: pt, layer: layer)
            let half = layerHalfSizePt(layer: layer)
            let rotHandle = CGPoint(x: 0, y: -half.height - 22)
            if hypot(localPt.x - rotHandle.x, localPt.y - rotHandle.y) <= 10 {
                let dx = Double(mm.x) - layer.translateXMm
                let dy = Double(mm.y) - layer.translateYMm
                dragMode = .rotateLayer(initial: layer, startAngleRad: Foundation.atan2(dy, dx))
                return
            }
            let corners = [
                CGPoint(x: -half.width, y: -half.height),
                CGPoint(x: half.width, y: -half.height),
                CGPoint(x: half.width, y: half.height),
                CGPoint(x: -half.width, y: half.height),
            ]
            if corners.contains(where: { hypot(localPt.x - $0.x, localPt.y - $0.y) <= 10 }) {
                let dist = max(1.0, Foundation.hypot(Double(mm.x) - layer.translateXMm, Double(mm.y) - layer.translateYMm))
                dragMode = .scaleLayer(initial: layer, startDistMm: dist)
                return
            }
        }

        // Hit-test topmost visible layer
        for layer in layers where layer.visible {
            let localPt = transformToLayerLocalPt(pt: pt, layer: layer)
            let half = layerHalfSizePt(layer: layer)
            if abs(localPt.x) <= half.width && abs(localPt.y) <= half.height {
                onSelectLayer?(layer.id)
                dragMode = .moveLayer(initial: layer, startMm: mm)
                return
            }
        }

        // Clicked empty space -> deselect & pan
        onSelectLayer?(nil)
        dragMode = .pan(startMouse: pt, startPan: panOffsetPt)
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let mm = ptToMm(pt)

        switch dragMode {
        case .none:
            break
        case let .pan(startMouse, startPan):
            panOffsetPt = CGPoint(x: startPan.x + (pt.x - startMouse.x), y: startPan.y + (pt.y - startMouse.y))
            needsDisplay = true
        case let .moveLayer(initial, startMm):
            var updated = initial
            var nx = initial.translateXMm + Double(mm.x - startMm.x)
            var ny = initial.translateYMm + Double(mm.y - startMm.y)

            let snapThresholdMm = 1.2 / zoomScale
            let wasSnappedX = snappedX
            let wasSnappedY = snappedY
            if abs(nx) < snapThresholdMm { nx = 0; snappedX = true } else { snappedX = false }
            if abs(ny) < snapThresholdMm { ny = 0; snappedY = true } else { snappedY = false }
            if enableHaptics && ((snappedX && !wasSnappedX) || (snappedY && !wasSnappedY)) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }

            updated.translateXMm = nx
            updated.translateYMm = ny
            hudText = String(format: "X %.2f mm · Y %.2f mm", nx, ny)
            onUpdateLayer?(updated, false)
            needsDisplay = true
        case let .scaleLayer(initial, startDistMm):
            var updated = initial
            let currentDist = max(0.5, Foundation.hypot(Double(mm.x) - initial.translateXMm, Double(mm.y) - initial.translateYMm))
            updated.scale = max(0.05, min(10.0, initial.scale * (currentDist / startDistMm)))
            hudText = String(format: "缩放 %.1f%%", updated.scale * 100)
            onUpdateLayer?(updated, false)
            needsDisplay = true
        case let .rotateLayer(initial, startAngleRad):
            var updated = initial
            let dx = Double(mm.x) - initial.translateXMm
            let dy = Double(mm.y) - initial.translateYMm
            let deltaDeg = (Foundation.atan2(dy, dx) - startAngleRad) * 180.0 / Double.pi
            var deg = initial.rotationDeg + deltaDeg
            let nearest90 = (deg / 45.0).rounded() * 45.0
            let wasSnapped = snappedAngle
            if abs(deg - nearest90) < 2.2 {
                deg = nearest90
                snappedAngle = true
            } else {
                snappedAngle = false
            }
            if enableHaptics && snappedAngle && !wasSnapped {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            updated.rotationDeg = deg
            hudText = String(format: "旋转 %.1f°", deg)
            onUpdateLayer?(updated, false)
            needsDisplay = true
        }
    }

    public override func mouseUp(with event: NSEvent) {
        defer {
            dragMode = .none
            snappedX = false
            snappedY = false
            snappedAngle = false
            hudText = nil
            needsDisplay = true
        }
        switch dragMode {
        case .moveLayer, .scaleLayer, .rotateLayer:
            if let selectedId = selectedLayerId,
               let layer = layers.first(where: { $0.id == selectedId }) {
                onUpdateLayer?(layer, true)
            }
        default:
            break
        }
    }

    private func transformToLayerLocalPt(pt: CGPoint, layer: ProjectLayer) -> CGPoint {
        let ppm = pointsPerMm
        let tx = discCenterPt.x + CGFloat(layer.translateXMm * ppm)
        let ty = discCenterPt.y + CGFloat(layer.translateYMm * ppm)
        let dx = Double(pt.x - tx)
        let dy = Double(pt.y - ty)
        let rad = -layer.rotationDeg * Double.pi / 180.0
        let cosA = Foundation.cos(rad)
        let sinA = Foundation.sin(rad)
        return CGPoint(x: dx * cosA - dy * sinA, y: dx * sinA + dy * cosA)
    }

    private func layerHalfSizePt(layer: ProjectLayer) -> CGSize {
        let pixelSize: CGSize
        if let img = cachedImage(for: layer.imagePath) {
            pixelSize = CGSize(width: img.width, height: img.height)
        } else {
            pixelSize = CGSize(width: 512, height: 512)
        }
        let baseMm = DiscDesignComposer.baseFittedSizeMm(imagePixelSize: pixelSize, outerRadiusMm: usableOuterRadiusMm)
        let ppm = pointsPerMm
        return CGSize(
            width: CGFloat(baseMm.width * layer.scale * ppm / 2.0),
            height: CGFloat(baseMm.height * layer.scale * ppm / 2.0)
        )
    }

    // MARK: - Finder Drag & Drop

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDropHighlighted = true
        needsDisplay = true
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        isDropHighlighted = false
        needsDisplay = true
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropHighlighted = false
        needsDisplay = true
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] else {
            return false
        }
        let supportedExts = Set(["png", "jpg", "jpeg", "bmp", "tif", "tiff", "webp", "heic", "svg", "pdf"])
        let images = urls.filter { supportedExts.contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else { return false }
        onDropFiles?(images)
        return true
    }
}
