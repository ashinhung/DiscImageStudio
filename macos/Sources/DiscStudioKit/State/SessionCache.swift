import Foundation

/// Per-launch isolated temporary cache directory for composites, tone previews, and projections.
/// Prevents concurrent app instances from clobbering each other's preview images.
public final class SessionCache: @unchecked Sendable {
    public let sessionDirectory: URL
    private let fm = FileManager.default

    public init(baseCachePath: String = AppSettings.systemDefaultCacheDirectory) {
        let baseURL = URL(fileURLWithPath: baseCachePath, isDirectory: true)
        let sessionId = "session-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8))"
        self.sessionDirectory = baseURL.appendingPathComponent(sessionId, isDirectory: true)
        try? fm.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
    }

    public func fileURL(named filename: String) -> URL {
        sessionDirectory.appendingPathComponent(filename)
    }

    public func uniqueURL(prefix: String, extension ext: String = "png") -> URL {
        sessionDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8)).\(ext)")
    }

    public func cleanup() {
        try? fm.removeItem(at: sessionDirectory)
    }
}
