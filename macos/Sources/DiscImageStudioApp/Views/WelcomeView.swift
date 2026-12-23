import DiscStudioKit
import SwiftUI

struct WelcomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedFamily: DiscFamily = .dvd
    @State private var searchText: String = ""

    private var filteredPresets: [UnifiedDiscPreset] {
        let items = model.presets.presets(for: selectedFamily)
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return items }
        return items.filter {
            $0.displayName.localizedCaseInsensitiveContains(searchText)
                || $0.description.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left column: Branding, quick actions & recent projects
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: "opticaldisc.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(.tint)
                        .symbolRenderingMode(.hierarchical)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Disc Image Studio")
                            .font(.title2.weight(.semibold))
                        Text("macOS 原生光盘盘面绘图与刻录工作室")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8)

                HStack(spacing: 10) {
                    Button {
                        model.openProjectPanel()
                    } label: {
                        Label("打开工程…", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                }

                Divider()

                Text("最近工程")
                    .font(.headline)

                if model.recentProjects.isEmpty {
                    ContentUnavailableView(
                        "暂无最近工程",
                        systemImage: "clock",
                        description: Text("从右侧选择一个盘片预设即可立即创建。")
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    List(model.recentProjects) { entry in
                        Button {
                            Task { await model.openProject(at: URL(fileURLWithPath: entry.path)) }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "opticaldisc")
                                    .foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(.body.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(entry.discFamily.displayName) · \(URL(fileURLWithPath: entry.path).lastPathComponent)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.inset)
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(model.capabilities != nil ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(model.bridgeStatusText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(22)
            .frame(width: 310)
            .background(.ultraThinMaterial)

            Divider()

            // Right column: Disc family selector & preset gallery
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("从盘片预设新建工程")
                            .font(.title3.weight(.semibold))
                        Text("内置实测几何参数，与 Windows 版工程文件双向兼容")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("盘型", selection: $selectedFamily) {
                        ForEach(DiscFamily.allCases) { family in
                            Text(family.displayName).tag(family)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }

                TextField("搜索盘片型号、MID 或预设名称…", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                if let err = model.bannerError {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                        Spacer()
                        Button("重试连接") {
                            Task { await model.bootstrap() }
                        }
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }

                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 280), spacing: 14)], spacing: 14) {
                        ForEach(filteredPresets) { preset in
                            PresetTemplateCard(preset: preset) {
                                model.createNewProject(from: preset)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct PresetTemplateCard: View {
    let preset: UnifiedDiscPreset
    let onSelect: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(preset.family.displayName)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Text("\(preset.geometry.sectors.formatted()) 扇区")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Text(preset.displayName)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(preset.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 4)

                Text(String(format: "r₀ %.2f mm · r₁ %.2f mm", preset.geometry.innerRadiusMm, preset.geometry.outerRadiusMm))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(isHovering ? 0.14 : 0.05), radius: isHovering ? 8 : 3, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(isHovering ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isHovering ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
