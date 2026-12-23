import AppKit
import DiscBurnEngine
import DiscStudioKit
import Foundation
import SwiftUI
import UserNotifications

@MainActor
public final class AppModel: ObservableObject {
    // MARK: - Core Services
    public let bridge: BridgeClient
    public let driveMonitor: OpticalDriveMonitor
    public let cache: SessionCache
    private var burnCoordinator: StreamingBurnCoordinator?

    // MARK: - App & Navigation State
    @Published public var settings: AppSettings
    @Published public var presets: DiscPresetCatalog = .empty
    @Published public var capabilities: BridgeCapabilities?
    @Published public var bridgeStatusText: String = "正在启动编码引擎…"
    @Published public var recentProjects: [RecentProjectEntry] = []

    @Published public var project: ProjectDocument?
    @Published public var projectURL: URL?
    @Published public var isDirty: Bool = false
    @Published public var activeTab: WorkspaceTab = .design
    @Published public var showInspector: Bool = true
    @Published public var showProjectSettings: Bool = false

    // MARK: - Design State
    @Published public var selectedLayerId: String?
    @Published public var canvasZoom: Double = 1.0
    @Published public var dataRegions: DataRegionPlanResult = .empty
    @Published public var tonePreviewImagePath: String?
    @Published public var isColorArtworkSupported: Bool = false

    // MARK: - Preview State
    public enum PreviewMode: String, CaseIterable, Identifiable {
        case projection = "设计投影"
        case readback = "成品读回"
        public var id: String { rawValue }
    }
    @Published public var previewMode: PreviewMode = .projection
    @Published public var previewImagePath: String?
    @Published public var previewSize: Int = 1600
    @Published public var previewSamplesPerSector: Int = 24
    @Published public var readbackArtifactPath: String = ""
    @Published public var readbackDeinterleave: Bool = true
    @Published public var measuredGeometry: ProjectGeometry = ProjectGeometry(innerRadiusMm: 24.0, outerRadiusMm: 58.0, sectors: 2_295_104)

    // MARK: - Export & Burn State
    @Published public var selectedDriveId: String?
    @Published public var burnSpeed: BurnSpeedOption = .x2
    @Published public var burnModeIsStreaming: Bool = true
    @Published public var burnConfirmBlankMedia: Bool = false
    @Published public var burnProgress: BurnProgressSnapshot?
    @Published public var isBurning: Bool = false
    @Published public var diagnosticLogs: [String] = []

    // MARK: - Calibration State
    @Published public var calibrationStage: CalibrationStage = .coarse
    @Published public var calibrationRawPhotoPath: String?
    @Published public var calibrationRectifiedPhotoPath: String?
    @Published public var calibrationOuterBoundary: [CalibrationPoint] = []
    @Published public var calibrationHoleBoundary: [CalibrationPoint] = []
    @Published public var calibrationTracePoints: [CalibrationPoint] = []
    @Published public var calibrationPredictedCurve: [CalibrationPoint] = []
    @Published public var calibrationRectifiedOuterMm: Double = 63.0
    @Published public var calibrationPhysicalOuterMm: Double = 60.0
    @Published public var calibrationIsRectified: Bool = false
    @Published public var calibrationStatusMessage: String = "选择标定阶段并生成标靶，或导入已有标定盘照片。"

    // MARK: - Activity & Errors
    @Published public var isBusy: Bool = false
    @Published public var activeTaskTitle: String = ""
    @Published public var activeTaskProgress: Double?
    @Published public var bannerError: String?
    @Published public var bannerSuccess: String?

    public let undoManager = UndoManager()
    private var liveUpdateTask: Task<Void, Never>?
    private var activeJobTask: Task<Void, Never>?

    private static let settingsKey = "com.discimagestudio.mac.settings"
    private static let recentsKey = "com.discimagestudio.mac.recents"

    public init() {
        let loadedSettings: AppSettings
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            loadedSettings = decoded
        } else {
            loadedSettings = AppSettings()
        }
        self.settings = loadedSettings
        self.bridge = BridgeClient(customBridgePath: loadedSettings.customBridgePath)
        self.driveMonitor = OpticalDriveMonitor()
        self.cache = SessionCache(baseCachePath: loadedSettings.cacheDirectory)

        if let recData = UserDefaults.standard.data(forKey: Self.recentsKey),
           let decodedRecents = try? ProjectDocument.makeJSONDecoder().decode([RecentProjectEntry].self, from: recData) {
            self.recentProjects = decodedRecents
        }

        Task { await bootstrap() }
    }

    public func bootstrap() async {
        do {
            try await bridge.startIfNeeded()
            let spec = try await bridge.currentLaunchSpec()
            let caps = try await bridge.capabilities()
            let catalog = try await bridge.listPresets(userPresetsPath: AppSettings.userPresetsPath)
            self.capabilities = caps
            self.presets = catalog
            self.bridgeStatusText = "\(spec.sourceLabel) · 协议 v\(caps.protocolVersion)"
            appendLog("[Bridge] Connected: \(spec.executableURL.path) (CD=\(caps.builtInPresets.cd), DVD=\(caps.builtInPresets.dvd), BD=\(caps.builtInPresets.bd))")
        } catch {
            self.bridgeStatusText = "引擎未就绪"
            self.bannerError = error.localizedDescription
            appendLog("[Error] Bridge bootstrap failed: \(error.localizedDescription)")
        }

        if selectedDriveId == nil {
            selectedDriveId = driveMonitor.drives.first?.id
        }
    }

    public func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
        Task {
            await bridge.updateCustomBridgePath(settings.customBridgePath)
            await bootstrap()
        }
    }

    // MARK: - Project Lifecycle

    public func createNewProject(from preset: UnifiedDiscPreset, name: String? = nil) {
        let projName = name ?? "\(preset.family.displayName) 盘面工程"
        let defaultOut = URL(fileURLWithPath: settings.defaultProjectsDirectory)
            .appendingPathComponent("\(projName).\(preset.family.defaultExtension)").path

        let doc = ProjectDocument(
            name: projName,
            discFamily: preset.family,
            geometry: preset.geometry,
            layers: [],
            outputs: ProjectOutputs(
                outputPath: defaultOut,
                writeCue: preset.family == .cd,
                dataDirectory: "",
                volumeLabel: "DISC_IMAGE",
                interleave: true
            ),
            tone: .photo,
            bluRay: preset.family == .bd ? ProjectBluRaySettings(invertMapping: preset.bluRayInvertMapping) : nil
        )

        self.project = doc
        self.projectURL = nil
        self.isDirty = true
        self.selectedLayerId = nil
        self.measuredGeometry = doc.geometry
        self.previewSize = doc.discFamily.defaultPreviewSize
        self.previewImagePath = nil
        self.tonePreviewImagePath = nil
        self.dataRegions = .empty
        self.activeTab = .design
        undoManager.removeAllActions()

        Task { await refreshColorSupport() }
    }

    public func openProjectPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "discproj") ?? .json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            Task { await openProject(at: url) }
        }
    }

    public func openProject(at url: URL) async {
        do {
            let loaded = try await bridge.loadProject(path: url.path)
            self.project = loaded
            self.projectURL = url
            self.isDirty = false
            self.selectedLayerId = loaded.layers.first?.id
            self.measuredGeometry = loaded.geometry
            self.previewSize = loaded.discFamily.defaultPreviewSize
            self.activeTab = .design
            undoManager.removeAllActions()
            recordRecentProject(url: url, doc: loaded)
            await refreshColorSupport()
            scheduleLiveDesignRefresh()
        } catch {
            bannerError = "打开工程失败：\(error.localizedDescription)"
        }
    }

    public func saveProject(saveAs: Bool = false) async {
        guard var doc = project else { return }
        var targetURL = projectURL
        if saveAs || targetURL == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(doc.name).discproj"
            panel.allowedContentTypes = [.init(filenameExtension: "discproj") ?? .json]
            panel.directoryURL = URL(fileURLWithPath: settings.defaultProjectsDirectory)
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            targetURL = chosen
        }
        guard let url = targetURL else { return }

        doc.modifiedUtc = Date()
        doc.thumbnailPngBase64 = DiscDesignComposer.renderThumbnailBase64(
            layers: doc.layers,
            outerRadiusMm: doc.geometry.usableOuterRadiusMm(for: doc.discFamily)
        )

        do {
            try await bridge.saveProject(path: url.path, document: doc)
            self.project = doc
            self.projectURL = url
            self.isDirty = false
            recordRecentProject(url: url, doc: doc)
            bannerSuccess = "已保存工程：\(url.lastPathComponent)"
        } catch {
            bannerError = "保存工程失败：\(error.localizedDescription)"
        }
    }

    private func recordRecentProject(url: URL, doc: ProjectDocument) {
        recentProjects.removeAll { $0.path == url.path }
        recentProjects.insert(
            RecentProjectEntry(path: url.path, name: doc.name, discFamily: doc.discFamily, lastOpenedUtc: Date()),
            at: 0
        )
        if recentProjects.count > 12 {
            recentProjects = Array(recentProjects.prefix(12))
        }
        if let data = try? ProjectDocument.makeJSONEncoder().encode(recentProjects) {
            UserDefaults.standard.set(data, forKey: Self.recentsKey)
        }
    }

    // MARK: - Layer Editing + Native UndoManager

    public func importLayers(urls: [URL]) {
        guard let current = project else { return }
        let oldLayers = current.layers
        var updatedLayers = oldLayers
        for url in urls {
            let name = url.deletingPathExtension().lastPathComponent
            let layer = ProjectLayer(name: name, imagePath: url.path)
            updatedLayers.insert(layer, at: 0)
        }
        applyLayerChange(oldLayers: oldLayers, newLayers: updatedLayers, actionName: "导入图层")
        selectedLayerId = updatedLayers.first?.id
    }

    public func importLayersPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .bmp, .heic, .svg, .pdf]
        if panel.runModal() == .OK {
            importLayers(urls: panel.urls)
        }
    }

    public func updateLayer(_ updated: ProjectLayer, commitUndo: Bool) {
        guard var doc = project,
              let idx = doc.layers.firstIndex(where: { $0.id == updated.id })
        else { return }
        let oldLayers = doc.layers
        doc.layers[idx] = updated
        if commitUndo {
            applyLayerChange(oldLayers: oldLayers, newLayers: doc.layers, actionName: "变换图层")
        } else {
            self.project = doc
            self.isDirty = true
        }
    }

    public func deleteLayer(id: String) {
        guard let doc = project else { return }
        let oldLayers = doc.layers
        let newLayers = oldLayers.filter { $0.id != id }
        applyLayerChange(oldLayers: oldLayers, newLayers: newLayers, actionName: "删除图层")
        if selectedLayerId == id {
            selectedLayerId = newLayers.first?.id
        }
    }

    public func moveLayers(from source: IndexSet, to destination: Int) {
        guard let doc = project else { return }
        let oldLayers = doc.layers
        var newLayers = oldLayers
        newLayers.move(fromOffsets: source, toOffset: destination)
        applyLayerChange(oldLayers: oldLayers, newLayers: newLayers, actionName: "调整图层顺序")
    }

    private func applyLayerChange(oldLayers: [ProjectLayer], newLayers: [ProjectLayer], actionName: String) {
        guard var doc = project else { return }
        doc.layers = newLayers
        self.project = doc
        self.isDirty = true
        undoManager.registerUndo(withTarget: self) { target in
            Task { @MainActor in
                target.applyLayerChange(oldLayers: newLayers, newLayers: oldLayers, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
        scheduleLiveDesignRefresh()
    }

    // MARK: - Debounced Live Tone Preview & Data Region Layout

    public func scheduleLiveDesignRefresh() {
        liveUpdateTask?.cancel()
        liveUpdateTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000) // 250ms debounce
            guard !Task.isCancelled, let self else { return }
            await self.refreshDataRegions()
            await self.refreshLiveTonePreview()
        }
    }

    public func refreshColorSupport() async {
        guard let doc = project else { return }
        if let res = try? await bridge.checkColorSupport(family: doc.discFamily, geometry: doc.geometry) {
            isColorArtworkSupported = res.supported
        }
    }

    public func refreshDataRegions() async {
        guard let doc = project else { return }
        guard !doc.outputs.dataDirectory.isEmpty else {
            dataRegions = .empty
            return
        }
        do {
            dataRegions = try await bridge.computeDataRegions(
                family: doc.discFamily,
                dataDirectory: doc.outputs.dataDirectory,
                volumeLabel: doc.outputs.volumeLabel,
                filesAtOuterRing: doc.outputs.filesAtOuterRing,
                geometry: doc.geometry
            )
        } catch {
            dataRegions = .empty
        }
    }

    public func refreshLiveTonePreview() async {
        guard let doc = project, !doc.layers.isEmpty else {
            tonePreviewImagePath = nil
            return
        }
        let compositeURL = cache.uniqueURL(prefix: "design-2048")
        let toneOutURL = cache.uniqueURL(prefix: "tone-512")
        let outerMm = doc.geometry.usableOuterRadiusMm(for: doc.discFamily)
        do {
            try await Task.detached(priority: .userInitiated) {
                try DiscDesignComposer.renderToPNG(
                    layers: doc.layers,
                    outerRadiusMm: outerMm,
                    pixelSize: 2048,
                    outputURL: compositeURL
                )
            }.value
            let rendered = try await bridge.renderTonePreview(
                family: doc.discFamily,
                sourceImage: compositeURL.path,
                outputPath: toneOutURL.path,
                geometry: doc.geometry,
                tone: doc.effectiveTone,
                size: 512,
                invertMapping: doc.bluRay?.invertMapping ?? false,
                useColor: doc.isColorArtworkEnabled,
                dataDirectory: doc.outputs.dataDirectory.isEmpty ? nil : doc.outputs.dataDirectory,
                volumeLabel: doc.outputs.volumeLabel,
                filesAtOuterRing: doc.outputs.filesAtOuterRing
            )
            self.tonePreviewImagePath = rendered
        } catch {
            if !(error is CancellationError) {
                appendLog("[TonePreview] \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Projection & Readback Preview

    public func runPreview() {
        guard let doc = project else { return }
        activeJobTask?.cancel()
        activeJobTask = Task {
            isBusy = true
            activeTaskTitle = previewMode == .projection ? "正在生成盘面设计投影…" : "正在生成成品读回预览…"
            activeTaskProgress = nil
            bannerError = nil
            defer { isBusy = false; activeTaskTitle = "" }

            do {
                let outURL = cache.uniqueURL(prefix: "preview")
                if previewMode == .projection {
                    let compURL = cache.uniqueURL(prefix: "preview-source")
                    let outerMm = doc.geometry.usableOuterRadiusMm(for: doc.discFamily)
                    try await Task.detached(priority: .userInitiated) {
                        try DiscDesignComposer.renderToPNG(
                            layers: doc.layers,
                            outerRadiusMm: outerMm,
                            pixelSize: min(4096, self.settings.compositeResolution.rawValue),
                            outputURL: compURL
                        )
                    }.value
                    let rendered = try await bridge.renderProjectionPreview(
                        family: doc.discFamily,
                        sourceImage: compURL.path,
                        outputPath: outURL.path,
                        generatedGeometry: doc.geometry,
                        actualGeometry: measuredGeometry,
                        tone: doc.effectiveTone,
                        previewSize: previewSize,
                        samplesPerSector: previewSamplesPerSector,
                        invertMapping: doc.bluRay?.invertMapping ?? false,
                        useColor: doc.isColorArtworkEnabled,
                        dataDirectory: doc.outputs.dataDirectory.isEmpty ? nil : doc.outputs.dataDirectory,
                        volumeLabel: doc.outputs.volumeLabel,
                        filesAtOuterRing: doc.outputs.filesAtOuterRing
                    )
                    self.previewImagePath = rendered
                } else {
                    guard !readbackArtifactPath.isEmpty else {
                        throw BridgeError(code: "missing_artifact", message: "请先选择已导出的 ISO、WAV 或 RAW 成品文件。")
                    }
                    let rendered = try await bridge.renderReadbackPreview(
                        family: doc.discFamily,
                        artifactPath: readbackArtifactPath,
                        outputPath: outURL.path,
                        actualGeometry: measuredGeometry,
                        previewSize: previewSize,
                        samplesPerSector: previewSamplesPerSector,
                        deinterleave: readbackDeinterleave
                    )
                    self.previewImagePath = rendered
                }
            } catch {
                self.previewImagePath = nil
                self.bannerError = error.localizedDescription
            }
        }
    }

    // MARK: - Full Image Export

    public func runExport() {
        guard let doc = project else { return }
        guard !doc.outputs.outputPath.isEmpty else {
            bannerError = "请先指定导出文件路径。"
            return
        }

        activeJobTask?.cancel()
        activeJobTask = Task {
            isBusy = true
            activeTaskTitle = "正在合成高分辨率盘面并导出…"
            activeTaskProgress = 0
            bannerError = nil
            bannerSuccess = nil
            defer {
                isBusy = false
                activeTaskTitle = ""
                activeTaskProgress = nil
                updateDockProgress(nil)
            }

            do {
                let compURL = cache.uniqueURL(prefix: "export-composite")
                let outerMm = doc.geometry.usableOuterRadiusMm(for: doc.discFamily)
                let targetRes = settings.compositeResolution.rawValue
                appendLog("[Export] Composing \(targetRes)×\(targetRes) px disc artwork…")

                try await Task.detached(priority: .userInitiated) {
                    try DiscDesignComposer.renderToPNG(
                        layers: doc.layers,
                        outerRadiusMm: outerMm,
                        pixelSize: targetRes,
                        outputURL: compURL
                    )
                }.value

                let result = try await bridge.exportImage(
                    document: doc,
                    sourceImage: compURL.path,
                    outputPath: doc.outputs.outputPath
                ) { [weak self] progress in
                    Task { @MainActor in
                        self?.activeTaskTitle = progress.message
                        self?.activeTaskProgress = progress.fraction
                        self?.updateDockProgress(progress.fraction)
                    }
                }

                self.readbackArtifactPath = result.outputPath
                self.bannerSuccess = result.summary ?? "已成功导出：\(result.outputPath)"
                appendLog("[Export] \(self.bannerSuccess ?? "")")
                sendNotification(title: "镜像导出完成", body: URL(fileURLWithPath: result.outputPath).lastPathComponent)
            } catch {
                self.bannerError = "导出失败：\(error.localizedDescription)"
                appendLog("[Export Error] \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Native Streaming Burn

    public func startBurn() {
        guard let doc = project else { return }
        guard let drive = driveMonitor.drives.first(where: { $0.id == selectedDriveId }) else {
            bannerError = "未选择可用的光盘刻录机。"
            return
        }
        guard burnConfirmBlankMedia else {
            bannerError = "请先勾选确认已放入匹配类型的空白光盘。"
            return
        }

        isBurning = true
        bannerError = nil
        bannerSuccess = nil
        let coordinator = StreamingBurnCoordinator()
        self.burnCoordinator = coordinator

        activeJobTask = Task {
            defer {
                isBurning = false
                burnCoordinator = nil
                updateDockProgress(nil)
            }

            do {
                let compURL = cache.uniqueURL(prefix: "burn-composite")
                let outerMm = doc.geometry.usableOuterRadiusMm(for: doc.discFamily)
                let targetRes = settings.compositeResolution.rawValue
                burnProgress = BurnProgressSnapshot(phase: .preparing, fraction: 0, message: "正在合成 \(targetRes)×\(targetRes) px 刻录图像…")

                try await Task.detached(priority: .userInitiated) {
                    try DiscDesignComposer.renderToPNG(
                        layers: doc.layers,
                        outerRadiusMm: outerMm,
                        pixelSize: targetRes,
                        outputURL: compURL
                    )
                }.value

                let bridgeSpec = try await bridge.currentLaunchSpec()
                let payload = StreamBurnPayload(
                    discFamily: doc.discFamily,
                    sourceImage: compURL.path,
                    geometry: doc.geometry,
                    tone: doc.effectiveTone,
                    interleave: doc.outputs.interleave,
                    dataDirectory: doc.outputs.dataDirectory.isEmpty ? nil : doc.outputs.dataDirectory,
                    volumeLabel: doc.outputs.volumeLabel,
                    filesAtOuterRing: doc.outputs.filesAtOuterRing,
                    invertMapping: doc.bluRay?.invertMapping ?? false,
                    dvdReadCompatibility: doc.outputs.dvdReadCompatibility,
                    dvdReadCompatibilityMode: doc.outputs.dvdReadCompatibilityMode,
                    useColor: doc.isColorArtworkEnabled,
                    cdLittleEndian: true
                )

                let config = BurnJobConfiguration(
                    drive: drive,
                    payload: payload,
                    speed: burnSpeed,
                    verifyAfterBurn: settings.verifyAfterBurn,
                    ejectAfterBurn: true
                )

                let drDevice = driveMonitor.drDevice(for: drive.id)
                try await coordinator.runStreamingBurn(
                    config: config,
                    bridgeSpec: bridgeSpec,
                    drDevice: drDevice,
                    onProgress: { [weak self] snapshot in
                        Task { @MainActor in
                            self?.burnProgress = snapshot
                            self?.updateDockProgress(snapshot.fraction)
                        }
                    },
                    onLog: { [weak self] line in
                        Task { @MainActor in
                            self?.appendLog(line)
                        }
                    }
                )

                bannerSuccess = "光盘刻录已完成！"
                sendNotification(title: "光盘刻录完成", body: "\(doc.name) 已成功写入 \(drive.displayTitle)")
            } catch {
                burnProgress = BurnProgressSnapshot(phase: .failed, fraction: burnProgress?.fraction ?? 0, message: error.localizedDescription)
                bannerError = error.localizedDescription
                appendLog("[Burn Error] \(error.localizedDescription)")
                sendNotification(title: "刻录中断或失败", body: error.localizedDescription)
            }
        }
    }

    public func cancelActiveTask() {
        burnCoordinator?.cancel()
        activeJobTask?.cancel()
    }

    // MARK: - Calibration Photo Flow

    public func importCalibrationPhotoPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .bmp]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            do {
                let suggested = try await bridge.suggestContours(photoPath: url.path, count: 8)
                self.calibrationRawPhotoPath = url.path
                self.calibrationOuterBoundary = suggested.outer
                self.calibrationHoleBoundary = suggested.hole
                self.calibrationIsRectified = false
                self.calibrationRectifiedPhotoPath = nil
                self.calibrationTracePoints = []
                self.calibrationPredictedCurve = []
                self.calibrationStatusMessage = "已载入照片（\(suggested.imageWidth)×\(suggested.imageHeight)）。请将青色点拖至实体外缘，橙色点拖至中心孔边缘，再点击「计算矫正」。"
            } catch {
                bannerError = "读取标定照片失败：\(error.localizedDescription)"
            }
        }
    }

    public func rectifyCalibrationPhoto() {
        guard let rawPath = calibrationRawPhotoPath else { return }
        Task {
            isBusy = true
            activeTaskTitle = "正在计算透视矫正…"
            defer { isBusy = false; activeTaskTitle = "" }
            do {
                let outURL = cache.uniqueURL(prefix: "cal-rectified")
                let result = try await bridge.rectifyCalibrationPhoto(
                    photoPath: rawPath,
                    outputPath: outURL.path,
                    outerBoundary: calibrationOuterBoundary,
                    holeBoundary: calibrationHoleBoundary,
                    physicalOuterRadiusMm: calibrationPhysicalOuterMm
                )
                self.calibrationRectifiedPhotoPath = result.outputPath
                self.calibrationRectifiedOuterMm = result.canvasOuterRadiusMm
                self.calibrationIsRectified = true
                self.calibrationTracePoints = []
                self.calibrationStatusMessage = String(
                    format: "矫正完成（%d×%d px，外缘 RMS %.2f px，中心孔 RMS %.2f px）。现在可在矫正图上沿目标描点。",
                    result.pixelSize, result.pixelSize, result.outerRmsPixels, result.holeRmsPixels
                )
            } catch {
                bannerError = "照片矫正失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - macOS System Integration (Dock Progress & Notifications)

    public func appendLog(_ line: String) {
        let ts = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        diagnosticLogs.append("[\(ts)] \(line)")
        if diagnosticLogs.count > 2000 {
            diagnosticLogs.removeFirst(500)
        }
    }

    private func updateDockProgress(_ fraction: Double?) {
        guard let dockTile = NSApp?.dockTile else { return }
        if let fraction {
            let pct = Int(max(0, min(100, fraction * 100)))
            dockTile.badgeLabel = "\(pct)%"
        } else {
            dockTile.badgeLabel = nil
        }
        dockTile.display()
    }

    private func sendNotification(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            center.add(request)
        }
    }
}
