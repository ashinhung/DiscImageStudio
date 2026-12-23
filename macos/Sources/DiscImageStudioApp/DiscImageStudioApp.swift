import AppKit
import DiscStudioKit
import SwiftUI

@main
struct DiscImageStudioMacApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Disc Image Studio") {
            Group {
                if model.project == nil {
                    WelcomeView()
                } else {
                    MainWorkspaceView()
                }
            }
            .environmentObject(model)
            .frame(minWidth: 1020, minHeight: 660)
            .onOpenURL { url in
                if url.pathExtension.lowercased() == "discproj" {
                    Task { await model.openProject(at: url) }
                }
            }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建工程…") {
                    model.project = nil
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("打开工程…") {
                    model.openProjectPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                Button("保存工程") {
                    Task { await model.saveProject(saveAs: false) }
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(model.project == nil)

                Button("另存为…") {
                    Task { await model.saveProject(saveAs: true) }
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(model.project == nil)
            }

            CommandGroup(replacing: .undoRedo) {
                Button("撤销") {
                    model.undoManager.undo()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.undoManager.canUndo)

                Button("重做") {
                    model.undoManager.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.undoManager.canRedo)
            }

            CommandMenu("工作区") {
                ForEach(WorkspaceTab.allCases) { tab in
                    Button(tab.title) {
                        model.activeTab = tab
                    }
                    .keyboardShortcut(KeyEquivalent(tab.shortcutDigit), modifiers: .command)
                    .disabled(model.project == nil)
                }

                Divider()

                Button("导入图片图层…") {
                    model.importLayersPanel()
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(model.project == nil)

                Button("工程几何与预设…") {
                    model.showProjectSettings = true
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(model.project == nil)

                Button("重置画布缩放") {
                    model.canvasZoom = 1.0
                }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(model.project == nil)
            }
        }

        Settings {
            AppSettingsView()
                .environmentObject(model)
        }
    }
}
