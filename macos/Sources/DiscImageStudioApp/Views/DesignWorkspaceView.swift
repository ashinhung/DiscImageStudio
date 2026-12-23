import AppKit
import DiscCanvasKit
import DiscStudioKit
import SwiftUI

struct DesignWorkspaceView: View {
    @EnvironmentObject private var model: AppModel

    private var selectedLayerBinding: Binding<ProjectLayer>? {
        guard let selectedId = model.selectedLayerId,
              let proj = model.project,
              let idx = proj.layers.firstIndex(where: { $0.id == selectedId })
        else { return nil }
        return Binding(
            get: { model.project?.layers[idx] ?? proj.layers[idx] },
            set: { updated in
                model.updateLayer(updated, commitUndo: true)
            }
        )
    }

    var body: some View {
        Group {
            if let proj = model.project {
                ZStack(alignment: .bottomLeading) {
                    DiscDesignCanvasView(
                        discFamily: proj.discFamily,
                        geometry: proj.geometry,
                        layers: proj.layers,
                        selectedLayerId: model.selectedLayerId,
                        dataRegions: model.dataRegions.regions,
                        enableHaptics: model.settings.enableHaptics,
                        zoomScale: $model.canvasZoom,
                        onSelectLayer: { id in model.selectedLayerId = id },
                        onUpdateLayer: { layer, isCommit in
                            model.updateLayer(layer, commitUndo: isCommit)
                        },
                        onDropFiles: { urls in
                            model.importLayers(urls: urls)
                        }
                    )

                    // Bottom-left floating legend & zoom pill
                    HStack(spacing: 12) {
                        if !model.dataRegions.regions.isEmpty {
                            HStack(spacing: 5) {
                                Circle().fill(Color.accentColor.opacity(0.6)).frame(width: 8, height: 8)
                                Text("随盘文件占用区 (\(model.dataRegions.fileCount) 文件)")
                                    .font(.caption2)
                            }
                        } else if model.dataRegions.capacityExceeded {
                            Label("随盘文件超出光盘容量", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }

                        Divider().frame(height: 12)

                        Text("\(Int(model.canvasZoom * 100))%")
                            .font(.caption2.monospacedDigit())
                        Button("适配") { model.canvasZoom = 1.0 }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(14)

                    if proj.layers.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 32))
                                .foregroundStyle(.secondary)
                            Text("将 PNG / JPG / SVG 拖到光盘上，或点击导入图层")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Button("导入图片图层…") {
                                model.importLayersPanel()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(22)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .inspector(isPresented: $model.showInspector) {
                    DesignInspectorView(selectedLayerBinding: selectedLayerBinding)
                        .inspectorColumnWidth(min: 270, ideal: 295, max: 340)
                }
            }
        }
    }
}

private struct DesignInspectorView: View {
    @EnvironmentObject private var model: AppModel
    let selectedLayerBinding: Binding<ProjectLayer>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Section 1: Layer Stack
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("图层")
                            .font(.headline)
                        Spacer()
                        Button {
                            model.importLayersPanel()
                        } label: {
                            Label("导入", systemImage: "plus")
                        }
                        .controlSize(.small)
                    }

                    if let layers = model.project?.layers, !layers.isEmpty {
                        VStack(spacing: 4) {
                            ForEach(layers) { layer in
                                HStack(spacing: 8) {
                                    Button {
                                        var copy = layer
                                        copy.visible.toggle()
                                        model.updateLayer(copy, commitUndo: true)
                                    } label: {
                                        Image(systemName: layer.visible ? "eye" : "eye.slash")
                                            .foregroundStyle(layer.visible ? .primary : .tertiary)
                                    }
                                    .buttonStyle(.plain)

                                    Text(layer.name)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(model.selectedLayerId == layer.id ? Color.accentColor.opacity(0.18) : Color.clear)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture { model.selectedLayerId = layer.id }
                                .contextMenu {
                                    Button("居中到盘心") {
                                        var copy = layer
                                        copy.translateXMm = 0
                                        copy.translateYMm = 0
                                        model.updateLayer(copy, commitUndo: true)
                                    }
                                    Button("重置变换") {
                                        var copy = layer
                                        copy.translateXMm = 0
                                        copy.translateYMm = 0
                                        copy.rotationDeg = 0
                                        copy.scale = 1.0
                                        model.updateLayer(copy, commitUndo: true)
                                    }
                                    Divider()
                                    Button("删除图层", role: .destructive) {
                                        model.deleteLayer(id: layer.id)
                                    }
                                }
                            }
                        }
                    } else {
                        Text("尚无图层")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                // Section 2: Transform Inspector
                if let binding = selectedLayerBinding {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        Text("图层变换")
                            .font(.headline)
                        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                            GridRow {
                                Text("位置 X (mm)").font(.caption).foregroundStyle(.secondary)
                                TextField("X", value: binding.translateXMm, format: .number.precision(.fractionLength(2)))
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("位置 Y (mm)").font(.caption).foregroundStyle(.secondary)
                                TextField("Y", value: binding.translateYMm, format: .number.precision(.fractionLength(2)))
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("旋转 (°)").font(.caption).foregroundStyle(.secondary)
                                TextField("Deg", value: binding.rotationDeg, format: .number.precision(.fractionLength(1)))
                                    .textFieldStyle(.roundedBorder)
                            }
                            GridRow {
                                Text("缩放倍率").font(.caption).foregroundStyle(.secondary)
                                TextField("Scale", value: binding.scale, format: .number.precision(.fractionLength(2)))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }

                Divider()

                // Section 3: Live 512px Tone & Color Artwork Panel
                ToneInspectorSection()
            }
            .padding(14)
        }
    }
}

private struct ToneInspectorSection: View {
    @EnvironmentObject private var model: AppModel

    private var toneBinding: Binding<ToneProfile> {
        Binding(
            get: { model.project?.effectiveTone ?? .photo },
            set: { newTone in
                model.project?.tone = newTone
                model.isDirty = true
                model.scheduleLiveDesignRefresh()
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("影调与色彩")
                    .font(.headline)
                Spacer()
                Button("重置") {
                    toneBinding.wrappedValue = .photo
                }
                .controlSize(.mini)
            }

            // 512×512 live disc tone preview rendered by persistent C# Worker
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.black.opacity(0.08))
                    .aspectRatio(1, contentMode: .fit)
                if let path = model.tonePreviewImagePath, let img = NSImage(contentsOfFile: path) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .clipShape(Circle())
                        .padding(6)
                } else {
                    Text("添加图层后即时显示\n512×512 物理影调预览")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            if let family = model.project?.discFamily {
                if family == .bd {
                    Toggle("彩色衍射绘图（实验性）", isOn: Binding(
                        get: { model.project?.bluRay?.useDiffraction ?? false },
                        set: { val in
                            var bd = model.project?.bluRay ?? ProjectBluRaySettings()
                            bd.useDiffraction = val
                            model.project?.bluRay = bd
                            model.isDirty = true
                            model.scheduleLiveDesignRefresh()
                        }
                    ))
                    Toggle("反转 3T/6T 极性", isOn: Binding(
                        get: { model.project?.bluRay?.invertMapping ?? false },
                        set: { val in
                            var bd = model.project?.bluRay ?? ProjectBluRaySettings()
                            bd.invertMapping = val
                            model.project?.bluRay = bd
                            model.isDirty = true
                            model.scheduleLiveDesignRefresh()
                        }
                    ))
                    .disabled(model.project?.bluRay?.useDiffraction ?? false)
                } else if model.isColorArtworkSupported {
                    Toggle("RGBK 彩色衍射绘图", isOn: Binding(
                        get: { model.project?.isColorArtworkEnabled ?? false },
                        set: { val in
                            if family == .cd { model.project?.outputs.cdUseRgbk = val }
                            if family == .dvd { model.project?.outputs.dvdUseRgbk = val }
                            model.isDirty = true
                            model.scheduleLiveDesignRefresh()
                        }
                    ))
                }

                Group {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("抖动强度").font(.caption)
                            Spacer()
                            Text("\(Int(toneBinding.wrappedValue.ditherStrength * 100))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: toneBinding.ditherStrength, in: 0...1)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("亮度偏移").font(.caption)
                            Spacer()
                            Text(String(format: "%+.0f", toneBinding.wrappedValue.brightness))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: toneBinding.brightness, in: -64...64)
                    }

                    Toggle("sRGB 线性伽马校正", isOn: toneBinding.srgbLinearization)
                        .font(.callout)

                    if family == .cd {
                        Picker("灰阶档位", selection: toneBinding.levels) {
                            Text("2 级（高对比黑白）").tag(2)
                            Text("4 级（中间灰阶）").tag(4)
                        }
                        .pickerStyle(.segmented)
                    }
                }
                .disabled(model.project?.isColorArtworkEnabled ?? false)
            }
        }
    }
}
