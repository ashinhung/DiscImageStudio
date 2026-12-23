# Disc Image Studio — Native macOS App (SwiftUI + AppKit + C# MacBridge)

本项目为 [DiscImageStudio](https://github.com/JiaFeiMiao-K-Cat/DiscImageStudio) 提供纯原生 macOS 桌面应用（macOS 14 Sonoma+，Apple Silicon / Intel），遵循 Apple HIG 设计规范，并与 Windows 桌面版的 `.discproj`（schema 2）、`disc-presets.json`（schema 4）及 `.calibration.json` 保持双向兼容。

## 架构概览

1. **`src/DiscImageStudio.MacBridge/`（.NET 10 C# 桥接层）**
   - **常驻 JSON-RPC Worker (`rpc`)**：应用启动时预热一次 .NET 运行时，低延迟响应盘片预设、随盘文件布局区间、512×512 实时影调预览、设计投影/成品读回（含 CD/DVD RGBK 与 BD 彩色衍射）、全量导出以及三阶段标定透视矫正与拟合。
   - **零临时文件二进制流 (`stream`)**：直接向 `stdout` 输出 CD-DA 小端 PCM / CD Mode 1 / DVD / BD-R 扇区流，向 `stderr` 输出节流 JSON 进度帧。
2. **`macos/Sources/DiscStudioKit/`**
   - 纯 Swift 领域模型、长连接 `BridgeClient` actor（独立 POSIX 阻塞读取线程防快退丢日志）、毫米坐标系 CoreGraphics 合成器 `DiscDesignComposer`（2048 px 预览 / 8192 & 16384 px `autoreleasepool` 内存安全导出）。
3. **`macos/Sources/DiscBurnEngine/`**
   - `OpticalDriveMonitor`：`DRNotificationCenter` 实时热插拔与介质监控 + 处理 `Music.app` 锁盘的安全弹盘。
   - `BoundedRingBuffer`：64 MiB 线程安全环形缓冲 + 32 MiB 预填充防欠载。
   - `DiscRecordingBurner`：原生 `DiscRecording.framework`（CD-DA SAO 0-pregap 与 DVD DAO 流式直刻）。
   - `BluRayMmcBurner`：原生 `IOKit` (`SCSITaskDeviceInterface`) 32 扇区簇对齐 `WRITE(10)` 蓝光直刻与 `PREVENT ALLOW MEDIUM REMOVAL` 解锁弹盘。
4. **`macos/Sources/DiscCanvasKit/`**
   - `DiscDesignCanvasView`：AppKit 高帧率盘面画布，支持触控板双指捏合缩放/旋转、中心磁吸 `NSHapticFeedbackManager` 触觉反馈、随盘文件主题蓝占用环、Finder 拖拽导图。
   - `CalibrationPhotoCanvasView`：支持 8+8 盘缘/中心孔控制点拖拽、矫正图描点、预测曲线叠加，以及拖拽时自动浮出的 **4× 圆形放大镜 Loupe**。
5. **`macos/Sources/DiscImageStudioApp/`**
   - 三栏 `NavigationSplitView` + Unified Toolbar + `.inspector` + 多快捷键（`⌘1..5`、`⌘S`、`⌘Z/⇧⌘Z`、`⌘E`、`⌘,`）+ Dock 进度角标 + 系统通知。

## 在 macOS 上本地构建与运行

前置要求：macOS 14+、Xcode 15.4 / 16+、[.NET 10 SDK](https://dotnet.microsoft.com/)。

```bash
# 1. 构建并测试 C# MacBridge
dotnet build src/DiscImageStudio.MacBridge/DiscImageStudio.MacBridge.csproj -c Release
python3 tests/test_mac_bridge.py

# 2. 运行 Swift 单元测试
swift test --package-path macos

# 3. 打包自包含 DiscImageStudio.app（及可选 .dmg）
chmod +x macos/Scripts/build-app.sh
./macos/Scripts/build-app.sh --rid osx-arm64 --dmg

# 4. 直接启动应用
open macos/dist/DiscImageStudio.app
```

## 开源协议

与上游一致，遵循 **GNU GPL-3.0-or-later**。
