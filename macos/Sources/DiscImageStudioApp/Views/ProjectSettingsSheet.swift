import DiscStudioKit
import SwiftUI

struct ProjectSettingsSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var innerRadiusMm: Double = 24.0
    @State private var outerRadiusMm: Double = 58.0
    @State private var sectors: Int64 = 2_295_104
    @State private var usableSectors: Int64 = 2_294_496
    @State private var pitchLinear: Double = 0
    @State private var pitchQuadratic: Double = 0
    @State private var pitchCubic: Double = 0
    @State private var selectedPresetId: String = ""

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if let proj = model.project {
                    Section("基本信息") {
                        TextField("工程名称", text: $name)
                        LabeledContent("光盘类型", value: "\(proj.discFamily.displayName)（\(proj.discFamily.mediaSubtitle)）")
                    }

                    Section("快速应用预设") {
                        Picker("盘片预设", selection: $selectedPresetId) {
                            Text("保持当前自定义参数").tag("")
                            ForEach(model.presets.presets(for: proj.discFamily)) { preset in
                                Text(preset.displayName).tag(preset.id)
                            }
                        }
                        .onChange(of: selectedPresetId) { _, newId in
                            if let preset = model.presets.presets(for: proj.discFamily).first(where: { $0.id == newId }) {
                                apply(geometry: preset.geometry, family: proj.discFamily)
                            }
                        }
                    }

                    Section("物理几何参数") {
                        TextField("内半径 r₀ (mm)", value: $innerRadiusMm, format: .number.precision(.fractionLength(6)))
                        TextField("外半径 r₁ (mm)", value: $outerRadiusMm, format: .number.precision(.fractionLength(6)))
                        TextField("几何总扇区数", value: $sectors, format: .number)
                        TextField("可用扇区数（写入上限）", value: $usableSectors, format: .number)
                    }

                    Section("三次轨距分布系数（标定反推结果）") {
                        TextField("一次项 c₁", value: $pitchLinear, format: .number.precision(.fractionLength(6)))
                        TextField("二次项 c₂", value: $pitchQuadratic, format: .number.precision(.fractionLength(6)))
                        TextField("三次项 c₃", value: $pitchCubic, format: .number.precision(.fractionLength(6)))
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("应用几何参数") {
                    commitChanges()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 480, height: 520)
        .onAppear {
            if let proj = model.project {
                name = proj.name
                apply(geometry: proj.geometry, family: proj.discFamily)
            }
        }
    }

    private func apply(geometry: ProjectGeometry, family: DiscFamily) {
        innerRadiusMm = geometry.innerRadiusMm
        outerRadiusMm = geometry.outerRadiusMm
        sectors = geometry.sectors
        usableSectors = geometry.effectiveUsableSectors(for: family)
        pitchLinear = geometry.pitchLinear
        pitchQuadratic = geometry.pitchQuadratic
        pitchCubic = geometry.pitchCubic
    }

    private func commitChanges() {
        guard var proj = model.project else { return }
        proj.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? proj.name : name
        proj.geometry = ProjectGeometry(
            innerRadiusMm: innerRadiusMm,
            outerRadiusMm: outerRadiusMm,
            sectors: sectors,
            pitchLinear: pitchLinear,
            pitchQuadratic: pitchQuadratic,
            pitchCubic: pitchCubic,
            usableSectors: usableSectors
        )
        model.project = proj
        model.measuredGeometry = proj.geometry
        model.isDirty = true
        Task { await model.refreshColorSupport() }
        model.scheduleLiveDesignRefresh()
    }
}
