import DiscBurnEngine
import DiscStudioKit
import SwiftUI

struct MainWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showActivityPopover = false

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $model.activeTab) {
                    Section("工作流") {
                        ForEach([WorkspaceTab.design, .preview, .export, .burn]) { tab in
                            Label(tab.title, systemImage: tab.systemImage)
                                .tag(tab)
                        }
                    }

                    Section("几何校准") {
                        Label(WorkspaceTab.calibration.title, systemImage: WorkspaceTab.calibration.systemImage)
                            .tag(WorkspaceTab.calibration)
                    }
                }
                .listStyle(.sidebar)

                Divider()

                SidebarDriveCard()
                    .padding(12)
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 225, max: 260)
        } detail: {
            VStack(spacing: 0) {
                if let err = model.bannerError {
                    StatusBannerView(message: err, isError: true) {
                        model.bannerError = nil
                    }
                } else if let ok = model.bannerSuccess {
                    StatusBannerView(message: ok, isError: false) {
                        model.bannerSuccess = nil
                    }
                }

                Group {
                    switch model.activeTab {
                    case .design:
                        DesignWorkspaceView()
                    case .preview:
                        PreviewWorkspaceView()
                    case .export:
                        ExportWorkspaceView()
                    case .burn:
                        BurnWorkspaceView()
                    case .calibration:
                        CalibrationWorkspaceView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(windowTitle)
        .navigationSubtitle(model.project?.geometry.summaryText ?? "")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    model.project = nil
                } label: {
                    Label("返回主页", systemImage: "house")
                }
                .help("返回起始页")
            }

            ToolbarItemGroup(placement: .principal) {
                Picker("工作区", selection: $model.activeTab) {
                    ForEach([WorkspaceTab.design, .preview, .export, .burn]) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 260)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if model.isBusy || model.isBurning {
                    Button {
                        showActivityPopover.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            if let pct = model.burnProgress?.fraction ?? model.activeTaskProgress {
                                Text("\(Int(pct * 100))%")
                                    .font(.caption.monospacedDigit())
                            }
                        }
                    }
                    .popover(isPresented: $showActivityPopover) {
                        ActivityPopoverView()
                            .environmentObject(model)
                    }
                }

                Button {
                    model.showProjectSettings = true
                } label: {
                    Label("几何参数", systemImage: "slider.horizontal.3")
                }
                .help("编辑盘片内外半径、扇区数与预设 (⌘E)")

                if let next = model.activeTab.nextWorkflowStep {
                    Button {
                        model.activeTab = next
                    } label: {
                        HStack(spacing: 4) {
                            Text("下一步：\(next.title)")
                            Image(systemName: "chevron.right")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button {
                    model.showInspector.toggle()
                } label: {
                    Label("检查器", systemImage: "sidebar.right")
                }
                .help("显示或隐藏右侧检查器")
            }
        }
        .sheet(isPresented: $model.showProjectSettings) {
            ProjectSettingsSheet()
                .environmentObject(model)
        }
    }

    private var windowTitle: String {
        guard let proj = model.project else { return "Disc Image Studio" }
        return "\(proj.name) [\(proj.discFamily.displayName)]\(model.isDirty ? " — 已修改" : "")"
    }
}

private struct SidebarDriveCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "opticaldisc")
                    .foregroundStyle(.tint)
                Text("光驱与介质")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button {
                    model.driveMonitor.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .help("刷新光驱状态")
            }

            if let drive = model.driveMonitor.drives.first(where: { $0.id == model.selectedDriveId }) ?? model.driveMonitor.drives.first {
                Text(drive.displayTitle)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text("固件 \(drive.firmwareRevision)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    Circle()
                        .fill(drive.mediaPresent ? (drive.mediaIsBlank ? Color.green : Color.orange) : Color.secondary)
                        .frame(width: 6, height: 6)
                    Text(drive.mediaStatusSummary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else {
                Text("未检测到外置光驱")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("仍可离线设计与导出 ISO/WAV")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct ActivityPopoverView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.isBurning ? (model.burnProgress?.phase.rawValue ?? "正在刻录") : model.activeTaskTitle)
                .font(.headline)
            if let pct = model.burnProgress?.fraction ?? model.activeTaskProgress {
                ProgressView(value: pct)
            } else {
                ProgressView()
            }
            if let bp = model.burnProgress {
                Text(bp.message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消任务", role: .destructive) {
                    model.cancelActiveTask()
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}

private struct StatusBannerView: View {
    let message: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(message)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background((isError ? Color.red : Color.green).opacity(0.12))
    }
}
