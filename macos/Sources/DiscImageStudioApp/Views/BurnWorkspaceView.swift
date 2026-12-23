import AppKit
import DiscBurnEngine
import DiscStudioKit
import SwiftUI

struct BurnWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showLogs = false

    private var selectedDrive: OpticalDriveInfo? {
        model.driveMonitor.drives.first(where: { $0.id == model.selectedDriveId }) ?? model.driveMonitor.drives.first
    }

    var body: some View {
        ScrollView {
            if let proj = model.project {
                Form {
                    Section("刻录机与盘片状态") {
                        if model.driveMonitor.drives.isEmpty {
                            HStack {
                                Image(systemName: "externaldrive.badge.xmark")
                                    .foregroundStyle(.secondary)
                                Text("未检测到光盘刻录机。插入 USB 刻录机后会自动刷新。")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("刷新") { model.driveMonitor.refresh() }
                            }
                        } else {
                            Picker("目标刻录机", selection: Binding(
                                get: { model.selectedDriveId ?? model.driveMonitor.drives.first?.id ?? "" },
                                set: { model.selectedDriveId = $0 }
                            )) {
                                ForEach(model.driveMonitor.drives) { drive in
                                    Text("\(drive.displayTitle) (\(drive.bsdName ?? drive.id))").tag(drive.id)
                                }
                            }

                            if let drive = selectedDrive {
                                LabeledContent("固件版本", value: drive.firmwareRevision)
                                LabeledContent("当前盘片", value: drive.mediaStatusSummary)
                                HStack {
                                    Button("刷新状态") { model.driveMonitor.refresh() }
                                    Button("弹出光盘") {
                                        Task {
                                            let res = await model.driveMonitor.eject(drive: drive)
                                            if case .failure(let err) = res {
                                                model.bannerError = err.localizedDescription
                                            }
                                        }
                                    }
                                    .disabled(!drive.mediaPresent || model.isBurning)
                                }
                            }
                        }
                    }

                    Section("写入策略（零临时文件流式直刻）") {
                        LabeledContent("底层写入引擎", value: proj.discFamily == .bd ? "IOKit MMC / SCSI (WRITE(10) 32 扇区对齐)" : "macOS 原生 DiscRecording.framework (DAO/SAO)")
                        LabeledContent("缓冲管线", value: "64 MiB 有界环形缓冲（预填充 32 MiB 后起刻）")

                        Picker("请求刻录倍速", selection: $model.burnSpeed) {
                            ForEach(BurnSpeedOption.allCases) { opt in
                                Text(opt.label).tag(opt)
                            }
                        }

                        if proj.discFamily != .bd {
                            Toggle("刻录完成后执行读取校验", isOn: $model.settings.verifyAfterBurn)
                        }
                    }

                    Section("安全确认与操作") {
                        Toggle("我已确认光驱内为匹配的空白 \(proj.discFamily.displayName) 盘片（刻录不可逆）", isOn: $model.burnConfirmBlankMedia)

                        if let bp = model.burnProgress {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(bp.phase.rawValue)
                                        .font(.headline)
                                    Spacer()
                                    if let mbps = bp.speedMBps {
                                        Text(String(format: "%.2f MB/s", mbps))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text("\(Int(bp.fraction * 100))%")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                }

                                ProgressView(value: bp.fraction)

                                HStack(spacing: 16) {
                                    Text("缓冲区水位：\(Int(bp.bufferFillFraction * 100))%")
                                    Text("已写入：\(ByteCountFormatter.string(fromByteCount: bp.writtenBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: bp.totalBytes, countStyle: .file))")
                                }
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)

                                if !bp.message.isEmpty {
                                    Text(bp.message)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 6)
                        }

                        HStack {
                            Button(showLogs ? "隐藏诊断日志" : "查看诊断日志 (\(model.diagnosticLogs.count))") {
                                showLogs.toggle()
                            }
                            Spacer()
                            if model.isBurning {
                                Button("中止刻录", role: .destructive) {
                                    model.cancelActiveTask()
                                }
                                .controlSize(.large)
                            } else {
                                Button {
                                    model.startBurn()
                                } label: {
                                    Label("开始原生流式刻录", systemImage: "flame.fill")
                                        .padding(.horizontal, 12)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.large)
                                .disabled(selectedDrive == nil || !model.burnConfirmBlankMedia || proj.layers.isEmpty)
                            }
                        }
                    }

                    if showLogs {
                        Section("诊断日志") {
                            VStack(alignment: .leading, spacing: 8) {
                                ScrollView {
                                    Text(model.diagnosticLogs.joined(separator: "\n"))
                                        .font(.system(.caption2, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(height: 180)
                                HStack {
                                    Spacer()
                                    Button("复制全部日志") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(model.diagnosticLogs.joined(separator: "\n"), forType: .string)
                                    }
                                    .controlSize(.small)
                                }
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
}
