import AppKit
import DiscStudioKit
import SwiftUI

struct AppSettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView {
            Form {
                Section("盘面合成质量") {
                    Picker("导出/刻录合成图分辨率", selection: $model.settings.compositeResolution) {
                        ForEach(CompositeResolution.allCases) { res in
                            Text(res.label).tag(res)
                        }
                    }
                    Toggle("画布对齐吸附时启用触控板触觉反馈", isOn: $model.settings.enableHaptics)
                }

                Section("目录设置") {
                    HStack {
                        TextField("默认工程目录", text: $model.settings.defaultProjectsDirectory)
                        Button("选择…") {
                            chooseDirectory { model.settings.defaultProjectsDirectory = $0 }
                        }
                    }
                    HStack {
                        TextField("临时缓存根目录", text: $model.settings.cacheDirectory)
                        Button("选择…") {
                            chooseDirectory { model.settings.cacheDirectory = $0 }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem {
                Label("通用", systemImage: "gearshape")
            }

            Form {
                Section("C# 编码引擎桥接") {
                    LabeledContent("当前状态", value: model.bridgeStatusText)
                    HStack {
                        TextField("留空自动查找内置或开发构建的 disc-image-studio-bridge", text: $model.settings.customBridgePath)
                        Button("浏览…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            if panel.runModal() == .OK, let url = panel.url {
                                model.settings.customBridgePath = url.path
                            }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("应用并重连引擎") {
                            model.persistSettings()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem {
                Label("引擎", systemImage: "cpu")
            }
        }
        .frame(width: 540, height: 340)
        .onDisappear {
            model.persistSettings()
        }
    }

    private func chooseDirectory(onSelect: (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            onSelect(url.path)
        }
    }
}
