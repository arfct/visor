#if os(macOS)
import Foundation

/// Rereads the config file when it, or a `providers.d` drop-in beside it, changes on disk.
public final class ConfigWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "visor.config")
    private var watcher: FileWatcher?

    /// `changed` gets each load's result on a private queue, including a file that doesn't parse.
    public init(url: URL = VisorConfig.defaultURL, changed: @escaping @Sendable (Result<VisorConfig, Error>) -> Void) {
        // FSEvents misses a folder made after the stream starts, so a new Mac's is made first.
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A config kept elsewhere and linked here changes in its own folder.
        let real = url.resolvingSymlinksInPath()
        let names: Set<String> = [url.lastPathComponent, real.lastPathComponent]
        let dirs = Set([url, real].map { $0.deletingLastPathComponent().path })
        watcher = FileWatcher(paths: dirs.sorted(), queue: queue) { paths in
            guard paths.contains(where: {
                names.contains(($0 as NSString).lastPathComponent) || $0.contains("/providers.d")
            }) else { return }
            changed(Result { try VisorConfig.load(from: url) })
        }
    }

    public func stop() { watcher?.stop(); watcher = nil }
}
#endif
