#if os(macOS)
import Foundation

/// Finds activity servers with no config (protocol 5.9, steps 2 and 3): the loopback ports, then
/// `https://mux.<MagicDNSSuffix>` when Tailscale is running. A server counts when it answers the
/// descriptor or, for a board that predates the protocol, `/api/fleet`.
public enum Discovery {
    public struct Found: Equatable, Sendable {
        public var id: String
        public var url: String
        /// The descriptor's origin id; nil for a pre-v1 board.
        public var origin: String?
        public var how: String   // "loopback" or "tailnet"
    }

    /// The `tailscale` CLI: the app's bundled binary, then `PATH`.
    public static func tailscaleBinary(fm: FileManager = .default) -> String? {
        let app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        if fm.isExecutableFile(atPath: app) { return app }
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/opt/homebrew/bin:/usr/bin").split(separator: ":") {
            let p = "\(dir)/tailscale"
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// `MagicDNSSuffix` from `tailscale status --json`, or nil when Tailscale is absent or stopped.
    public static func magicDNSSuffix(binary: String? = tailscaleBinary()) -> String? {
        guard let binary else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["status", "--json"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return magicDNSSuffix(fromStatus: data)
    }

    public static func magicDNSSuffix(fromStatus data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let state = obj["BackendState"] as? String, state != "Running" { return nil }
        let s = (obj["MagicDNSSuffix"] as? String) ?? ((obj["CurrentTailnet"] as? [String: Any])?["MagicDNSSuffix"] as? String)
        guard var suffix = s?.trimmingCharacters(in: .whitespaces), !suffix.isEmpty else { return nil }
        if suffix.hasSuffix(".") { suffix.removeLast() }
        return suffix
    }

    /// The descriptor's origin id (`.some(id)`), `.some(nil)` for a pre-v1 board, nil for neither.
    public static func probe(_ base: String, timeout: TimeInterval = 2, session: URLSession = .shared) async -> String?? {
        guard let b = URL(string: base + "/") else { return nil }
        func get(_ path: String) async -> (Int, Data)? {
            guard let u = URL(string: path, relativeTo: b) else { return nil }
            var r = URLRequest(url: u, timeoutInterval: timeout)
            r.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (d, resp) = try? await session.data(for: r) else { return nil }
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, d)
        }
        if let (code, data) = await get(".well-known/activity"), code == 200,
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["protocol"] as? String == "activity" {
            return .some((obj["origin"] as? [String: Any])?["id"] as? String)
        }
        if let (code, data) = await get("api/fleet"), code == 200, (try? MultiplexerAdapter().items(from: data)) != nil {
            return .some(nil)
        }
        return nil
    }

    /// Runs steps 2 and 3. `skip` holds base URLs already configured; servers with the same
    /// origin id are kept once, loopback first.
    public static func run(_ d: VisorConfig.Discover, skip: Set<String> = [], suffix: (() -> String?)? = nil,
                           session: URLSession = .shared) async -> [Found] {
        var candidates: [(id: String, url: String, how: String)] = d.loopback.map { ("127.0.0.1:\($0)", "http://127.0.0.1:\($0)", "loopback") }
        if d.tailscale, !d.rendezvous.isEmpty, let s = (suffix ?? { magicDNSSuffix() })() {
            candidates.append(("\(d.rendezvous).\(s)", "https://\(d.rendezvous).\(s)", "tailnet"))
        }
        let norm = { (s: String) in s.hasSuffix("/") ? String(s.dropLast()) : s }
        let skipped = Set(skip.map(norm))
        var found: [Found] = []
        for c in candidates where !skipped.contains(c.url) {
            guard let origin = await probe(c.url, session: session) else { continue }
            if let origin, found.contains(where: { $0.origin == origin }) { continue }
            found.append(Found(id: c.id, url: c.url, origin: origin, how: c.how))
        }
        return found
    }
}
#endif
