import DiscCanvasKit
import DiscStudioKit
import SwiftUI

struct CalibrationWorkspaceView: View {
    @EnvironmentObject private var model: AppModel
    @State private var activeStep: Int = 2

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("标定阶段", selection: $model.calibrationStage) {
                    ForEach(CalibrationStage.allCases) { stage in
                        Text(stage.shortTitle).tag(stage)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 280)

                Spacer()

                Button {
                    model.importCalibrationPhotoPanel()
                } label: {
                    Label("导入盘面照片…", systemImage: "photo.badge.plus")
                }

                if model.calibrationRawPhotoPath != nil {
                    Button {
                        model.rectifyCalibrationPhoto()
                    } label: {
                        Label("计算透视矫正", systemImage: "viewfinder")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy)
                }
            }
            .padding(14)
            .background(.bar)

            Divider()

            CalibrationPhotoCanvasView(
                imagePath: model.calibrationIsRectified ? model.calibrationRectifiedPhotoPath : model.calibrationRawPhotoPath,
                mode: model.calibrationIsRectified ? .trace : .contours,
                canvasOuterRadiusMm: model.calibrationRectifiedOuterMm,
                physicalOuterRadiusMm: model.calibrationPhysicalOuterMm,
                outerBoundary: model.calibrationOuterBoundary,
                holeBoundary: model.calibrationHoleBoundary,
                tracePoints: model.calibrationTracePoints,
                predictedCurve: model.calibrationPredictedCurve,
                onUpdateOuterPoint: { idx, pt in
                    guard idx < model.calibrationOuterBoundary.count else { return }
                    model.calibrationOuterBoundary[idx] = pt
                },
                onUpdateHolePoint: { idx, pt in
                    guard idx < model.calibrationHoleBoundary.count else { return }
                    model.calibrationHoleBoundary[idx] = pt
                },
                onAddTracePoint: { pt in
                    model.calibrationTracePoints.append(pt)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text(model.calibrationStatusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.calibrationIsRectified {
                    Text("已描点：\(model.calibrationTracePoints.count)")
                        .font(.caption.monospacedDigit())
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
        }
        .inspector(isPresented: $model.showInspector) {
            Form {
                Section("三阶段向导") {
                    Text(model.calibrationStage.title)
                        .font(.headline)
                    Text(model.calibrationStage.guidance)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("步骤 1 · 实体光盘规格") {
                    Picker("实体盘径", selection: $model.calibrationPhysicalOuterMm) {
                        Text("12 cm 标准盘 (r = 60 mm)").tag(60.0)
                        Text("8 cm 迷你盘 (r = 40 mm)").tag(40.0)
                    }
                    .pickerStyle(.radioGroup)
                }

                Section("步骤 2 · 照片矫正") {
                    Button("导入实拍照片…") {
                        model.importCalibrationPhotoPanel()
                    }
                    Button("计算透视矫正") {
                        model.rectifyCalibrationPhoto()
                    }
                    .disabled(model.calibrationRawPhotoPath == nil || model.isBusy)

                    if model.calibrationIsRectified {
                        Button("返回调整 8+8 盘缘点") {
                            model.calibrationIsRectified = false
                        }
                    }
                    Text("提示：拖拽控制点时，指针旁会自动弹出 4× 放大镜 Loupe 以便精确对准实体外缘与中心孔。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Section("步骤 3 · 描点管理") {
                    HStack {
                        Button("撤销上一点") {
                            if !model.calibrationTracePoints.isEmpty {
                                model.calibrationTracePoints.removeLast()
                            }
                        }
                        .disabled(model.calibrationTracePoints.isEmpty)

                        Button("清空描点", role: .destructive) {
                            model.calibrationTracePoints.removeAll()
                            model.calibrationPredictedCurve.removeAll()
                        }
                        .disabled(model.calibrationTracePoints.isEmpty)
                    }
                }
            }
            .formStyle(.grouped)
            .inspectorColumnWidth(min: 270, ideal: 300, max: 350)
        }
    }
}
