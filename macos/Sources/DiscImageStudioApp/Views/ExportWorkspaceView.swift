import AppKit
import DiscStudioKit
import SwiftUI

struct ExportWorkspaceView: View {
    @EnvironmentObject private var model: AppModel

    private var outputsBinding: Binding<ProjectOutputs> {
        Binding(
            get: { model.project?.outputs ?? ProjectOutputs() },
            set: { updated in
                model.project?.outputs = updated
                model.isDirty = true
                model.scheduleLiveDesignRefresh()
            }
        )
    }

    var body: some View {
        ScrollView {
            if let proj = model.project {
                Form {
                    Section("输出文件") {
                        HStack {
                            TextField("导出路径", text: outputsBinding.outputPath)
                            Button("浏览…") { chooseOutputPath(for: proj) }
                        }

                        if proj.discFamily == .cd {
                            Toggle("启用延迟交织 (CIRC Interleave)", isOn: outputsBinding.interleave)
                            Toggle("同时生成 .cue 索引表", isOn: outputsBinding.writeCue)
                        }

                        if proj.discFamily == .dvd {
                            Toggle("DVD 读取兼容性保护 (WriteSafe)", isOn: outputsBinding.dvdReadCompatibility)
                        }
                    }

                    Section("随盘数据文件（可选，兼顾存储与图案）") {
                        HStack {
                            TextField("留空表示纯绘图盘", text: outputsBinding.dataDirectory)
                            Button("选择文件夹…") { chooseDataDirectory() }
                            if !proj.outputs.dataDirectory.isEmpty {
                                Button("清除") {
                                    outputsBinding.wrappedValue.dataDirectory = ""
                                }
                            }
                        }

                        if !proj.outputs.dataDirectory.isEmpty {
                            TextField("光盘卷标", text: outputsBinding.volumeLabel)
                            Picker("文件放置位置", selection: outputsBinding.filesAtOuterRing) {
                                Text("内圈（默认）").tag(false)
                                Text("外圈").tag(true)
                            }
                            .pickerStyle(.segmented)

                            if model.dataRegions.capacityExceeded {
                                Label(model.dataRegions.errorMessage ?? "文件总大小超出光盘可用容量", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                    .font(.caption)
                            } else if model.dataRegions.fileCount > 0 {
                                Label("已规划 \(model.dataRegions.fileCount) 个文件，占用 \(model.dataRegions.regions.count) 处环形区域", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.caption)
                            }
                        }
                    }

                    Section("当前参数摘要") {
                        LabeledContent("盘片几何", value: proj.geometry.summaryText)
                        LabeledContent("合成图分辨率", value: model.settings.compositeResolution.label)
                        LabeledContent("色彩模式", value: proj.isColorArtworkEnabled ? "彩色衍射 / RGBK" : "单色影调（可在设计页调整）")
                    }

                    Section {
                        HStack {
                            if model.isBusy {
                                ProgressView(value: model.activeTaskProgress ?? 0)
                                    .frame(maxWidth: 260)
                                Text(model.activeTaskTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("取消", role: .destructive) {
                                    model.cancelActiveTask()
                                }
                            } else {
                                Spacer()
                                Button {
                                    model.runExport()
                                } label: {
                                    Label("开始导出镜像", systemImage: "square.and.arrow.up.fill")
                                        .padding(.horizontal, 12)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                                .disabled(proj.layers.isEmpty || model.dataRegions.capacityExceeded)
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .frame(maxWidth: 780)
                .padding(20)
            }
        }
    }

    private func chooseOutputPath(for proj: ProjectDocument) {
        let panel = NSSavePanel()
        let ext = proj.outputs.dataDirectory.isEmpty ? proj.discFamily.defaultExtension : "iso"
        panel.nameFieldStringValue = "\(proj.name).\(ext)"
        if panel.runModal() == .OK, let url = panel.url {
            outputsBinding.wrappedValue.outputPath = url.path
        }
    }

    private func chooseDataDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            outputsBinding.wrappedValue.dataDirectory = url.path
        }
    }
}
