import AppKit
import DiscStudioKit
import SwiftUI

struct PreviewWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showAdvancedMeasured = false

    var body: some View {
        VStack(spacing: 0) {
            // Stage header
            HStack {
                Picker("预览模式", selection: $model.previewMode) {
                    ForEach(AppModel.PreviewMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)

                Spacer()

                if let path = model.previewImagePath {
                    Button {
                        exportPreviewPNG(from: path)
                    } label: {
                        Label("导出预览 PNG…", systemImage: "square.and.arrow.down")
                    }
                }

                Button {
                    model.runPreview()
                } label: {
                    Label("刷新预览", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isBusy)
            }
            .padding(14)
            .background(.bar)

            Divider()

            // Center monitor
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let path = model.previewImagePath, let img = NSImage(contentsOfFile: path) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(24)
                } else {
                    ContentUnavailableView(
                        model.previewMode == .projection ? "尚未生成设计投影" : "尚未生成成品读回",
                        systemImage: "eye.circle",
                        description: Text("点击右上角「刷新预览」按真实螺旋轨道模拟盘面视觉效果。")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .inspector(isPresented: $model.showInspector) {
            Form {
                Section("工程几何（只读）") {
                    Text(model.project?.geometry.summaryText ?? "-")
                        .font(.caption.monospacedDigit())
                    Button("编辑工程几何…") {
                        model.showProjectSettings = true
                    }
                }

                if model.previewMode == .readback {
                    Section("成品文件") {
                        TextField("ISO / WAV / RAW 路径", text: $model.readbackArtifactPath)
                        Button("选择成品文件…") {
                            chooseArtifactPanel()
                        }
                        if model.project?.discFamily == .cd {
                            Toggle("CD 逆交织 (Deinterleave)", isOn: $model.readbackDeinterleave)
                        }
                    }
                }

                Section {
                    DisclosureGroup("实测参数与预览精度（高级）", isExpanded: $showAdvancedMeasured) {
                        TextField("实测内半径 r₀ (mm)", value: $model.measuredGeometry.innerRadiusMm, format: .number.precision(.fractionLength(4)))
                        TextField("实测外半径 r₁ (mm)", value: $model.measuredGeometry.outerRadiusMm, format: .number.precision(.fractionLength(4)))
                        TextField("预览输出尺寸 (px)", value: $model.previewSize, format: .number)
                        if model.project?.discFamily != .bd {
                            TextField("每扇区采样数", value: $model.previewSamplesPerSector, format: .number)
                        }
                        Button("重置为工程几何") {
                            if let g = model.project?.geometry {
                                model.measuredGeometry = g
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 295, max: 340)
        }
    }

    private func chooseArtifactPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            model.readbackArtifactPath = url.path
        }
    }

    private func exportPreviewPNG(from sourcePath: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(model.project?.name ?? "disc")-preview.png"
        panel.allowedContentTypes = [.png]
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: sourcePath), to: dest)
        }
    }
}
