import Foundation

/// Resolves how to launch `disc-image-studio-bridge` across bundled `.app` builds and local dev checkouts.
public struct BridgeLaunchSpec: Equatable, Sendable {
    public let executableURL: URL
    public let baseArguments: [String]
    public let sourceLabel: String

    public init(executableURL: URL, baseArguments: [String], sourceLabel: String) {
        self.executableURL = executableURL
        self.baseArguments = baseArguments
        self.sourceLabel = sourceLabel
    }
}

public enum BridgeLocator {
    public static func locate(customPath: String? = nil) throws -> BridgeLaunchSpec {
        let fm = FileManager.default

        // 1. User-configured override (Settings -> Bridge Path)
        if let customPath, !customPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: (customPath as NSString).expandingTildeInPath)
            if let spec = makeSpec(for: url, sourceLabel: "自定义路径") {
                return spec
            }
        }

        // 2. Environment variable override (for CI / Xcode schemes)
        if let envPath = ProcessInfo.processInfo.environment["DISC_IMAGE_STUDIO_BRIDGE"], !envPath.isEmpty {
            let url = URL(fileURLWithPath: envPath)
            if let spec = makeSpec(for: url, sourceLabel: "环境变量") {
                return spec
            }
        }

        // 3. Bundled inside DiscImageStudio.app/Contents/Resources/Bridge/ or Contents/Helpers/
        if let resourceURL = Bundle.main.resourceURL {
            let candidates = [
                resourceURL.appendingPathComponent("Bridge/disc-image-studio-bridge"),
                resourceURL.appendingPathComponent("disc-image-studio-bridge"),
            ]
            for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
                return BridgeLaunchSpec(executableURL: candidate, baseArguments: [], sourceLabel: "应用内置引擎")
            }
        }

        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let helper = execDir.appendingPathComponent("disc-image-studio-bridge")
            if fm.isExecutableFile(atPath: helper.path) {
                return BridgeLaunchSpec(executableURL: helper, baseArguments: [], sourceLabel: "应用内置引擎")
            }
        }

        // 4. Local developer checkout fallback (walks upward looking for src/DiscImageStudio.MacBridge)
        var cursor = URL(fileURLWithPath: fm.currentDirectoryPath)
        for _ in 0..<6 {
            let releaseBin = cursor.appendingPathComponent("src/DiscImageStudio.MacBridge/bin/Release/net10.0/disc-image-studio-bridge")
            if fm.isExecutableFile(atPath: releaseBin.path) {
                return BridgeLaunchSpec(executableURL: releaseBin, baseArguments: [], sourceLabel: "本地开发构建 (Release)")
            }
            let releaseDll = cursor.appendingPathComponent("src/DiscImageStudio.MacBridge/bin/Release/net10.0/disc-image-studio-bridge.dll")
            if fm.fileExists(atPath: releaseDll.path), let dotnet = findDotnetExecutable() {
                return BridgeLaunchSpec(executableURL: dotnet, baseArguments: [releaseDll.path], sourceLabel: "本地开发构建 (dotnet)")
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }

        throw BridgeError(
            code: "bridge_not_found",
            message: "未找到 disc-image-studio-bridge 引擎可执行文件。请先运行 macos/Scripts/build-bridge.sh 或在设置中指定路径。"
        )
    }

    private static func makeSpec(for url: URL, sourceLabel: String) -> BridgeLaunchSpec? {
        let fm = FileManager.default
        if url.pathExtension.lowercased() == "dll" {
            guard fm.fileExists(atPath: url.path), let dotnet = findDotnetExecutable() else { return nil }
            return BridgeLaunchSpec(executableURL: dotnet, baseArguments: [url.path], sourceLabel: sourceLabel)
        }
        guard fm.isExecutableFile(atPath: url.path) else { return nil }
        return BridgeLaunchSpec(executableURL: url, baseArguments: [], sourceLabel: sourceLabel)
    }

    private static func findDotnetExecutable() -> URL? {
        let candidates = [
            "/usr/local/share/dotnet/dotnet",
            "/opt/homebrew/bin/dotnet",
            "/usr/local/bin/dotnet",
            "/usr/bin/dotnet",
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }
}
