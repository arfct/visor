import Foundation

/// `visor://` links (protocol 5.10). A web page can open one without the user asking, so a
/// link only proposes a source: the app shows it and adds nothing until the user confirms. A
/// link carries no credentials (`headers`, `token` and user info in the URL are not taken), with
/// one exception: a `kind=paseo` link may carry the daemon password, which authenticates only to
/// the host in the same URL and is shown masked in the confirmation.
public enum AddLink {
    public static let scheme = "visor"
    public static let maxLinkLength = 4096
    public static let maxURLLength = 2048
    public static let maxNameLength = 64
    public static let maxIDLength = 40

    public enum Action: Equatable, Sendable {
        /// `visor://add?url=…&name=…&kind=…`
        case add(Proposal)
        /// `visor://open`: open the panel.
        case open
    }

    public struct Proposal: Equatable, Sendable {
        /// The source to add, with an id unique among the existing sources.
        public var source: VisorConfig.Source
        /// What the link called it, cleaned; the host when it named nothing.
        public var name: String
        /// Index of a configured source with the same URL and kind, when there is one.
        public var existing: Int?
        /// `kind=paseo`: the password, masked, for the confirmation; never the password itself.
        public var maskedPassword: String?
    }

    public enum Failure: Error, Equatable, Sendable, CustomStringConvertible {
        case notVisorLink
        case unknownAction(String)
        case missingURL
        case badURL
        case unsupportedScheme(String)
        case credentialsInURL
        case tooLong
        case unknownKind(String)

        public var description: String {
            switch self {
            case .notVisorLink: return "not a visor:// link"
            case .unknownAction(let a): return "unknown action \"\(a)\""
            case .missingURL: return "the link has no url"
            case .badURL: return "the url is not a valid web address"
            case .unsupportedScheme(let s): return "\(s): URLs can't be added; only http and https (ws, wss or tcp for paseo)"
            case .credentialsInURL: return "the url carries a user name or password"
            case .tooLong: return "the link is too long"
            case .unknownKind(let k): return "unknown kind \"\(k)\"; use activity, poll or paseo"
            }
        }
    }

    public static func parse(_ link: String, existing: [VisorConfig.Source]) throws -> Action {
        guard link.count <= maxLinkLength else { throw Failure.tooLong }
        guard let c = URLComponents(string: link), c.scheme?.lowercased() == scheme else { throw Failure.notVisorLink }
        // `visor://add?…` puts the action in the host; `visor:add?…` in the path.
        let action = (c.host ?? c.path).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        switch action {
        case "open": return .open
        case "add": break
        default: throw Failure.unknownAction(String(action.prefix(32)))
        }
        var params: [String: String] = [:]
        for q in c.queryItems ?? [] where params[q.name] == nil { params[q.name] = q.value ?? "" }

        let kind = (params["kind"].flatMap { $0.isEmpty ? nil : $0 } ?? "activity").lowercased()
        guard kind == "activity" || kind == "poll" || kind == "paseo" else { throw Failure.unknownKind(String(kind.prefix(32))) }

        let raw = (params["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw Failure.missingURL }
        guard raw.count <= maxURLLength else { throw Failure.tooLong }
        if kind == "paseo" { return try paseo(raw, params: params, existing: existing) }
        guard let u = URLComponents(string: raw), let s = u.scheme?.lowercased() else { throw Failure.badURL }
        guard s == "http" || s == "https" else { throw Failure.unsupportedScheme(String(s.prefix(32))) }
        guard let host = u.host, !host.isEmpty else { throw Failure.badURL }
        guard u.user == nil, u.password == nil else { throw Failure.credentialsInURL }
        var url = raw
        if kind == "activity" {
            // A base URL (5.1): no trailing slash, no query or fragment.
            var b = u
            b.query = nil; b.fragment = nil
            url = b.string ?? raw
            while url.hasSuffix("/") { url.removeLast() }
        }

        var name = clean(params["name"] ?? "")
        if name.isEmpty { name = host.lowercased() }

        if let i = existing.firstIndex(where: { $0.kind == kind && sameURL($0.url, url) }) {
            return .add(Proposal(source: existing[i], name: name, existing: i))
        }
        let id = uniqueID(sourceID(name, host: host), among: Set(existing.map(\.id)))
        var source = kind == "activity" ? VisorConfig.Source.activity(id: id, url: url) : VisorConfig.Source(id: id, url: url)
        source.headers = nil; source.token = nil
        return .add(Proposal(source: source, name: name, existing: nil))
    }

    /// `kind=paseo`: a daemon URL in Paseo's form (`ws://host:6767/ws?password=…`, `tcp://…`) or
    /// with user info (`ws://:<password>@host:6767/ws`), or a separate `password` parameter. The
    /// source keeps the URL without the password and the password in its own field.
    static func paseo(_ raw: String, params: [String: String], existing: [VisorConfig.Source]) throws -> Action {
        let e: PaseoWire.Endpoint
        do { e = try PaseoWire.endpoint(raw, password: params["password"]) } catch let err as PaseoWire.EndpointError {
            switch err {
            case .unsupportedScheme(let s): throw Failure.unsupportedScheme(s)
            case .userName: throw Failure.credentialsInURL
            case .badURL: throw Failure.badURL
            }
        }
        let host = e.host
        var name = clean(params["name"] ?? "")
        if name.isEmpty { name = host.lowercased() }
        let url = e.url.absoluteString
        let masked = e.password.map(PaseoWire.mask)
        if let i = existing.firstIndex(where: { $0.kind == "paseo" && sameURL($0.url, url) }) {
            return .add(Proposal(source: existing[i], name: name, existing: i, maskedPassword: masked))
        }
        let id = uniqueID(sourceID(name, host: host), among: Set(existing.map(\.id)))
        return .add(Proposal(source: .paseo(id: id, url: url, password: e.password), name: name, existing: nil,
                             maskedPassword: masked))
    }

    /// The link with every password removed (the `password` parameter, and any password inside
    /// the `url` parameter), for logs and error alerts.
    public static func redacted(_ link: String) -> String {
        guard var c = URLComponents(string: link), let items = c.queryItems else { return PaseoWire.redact(link) }
        c.queryItems = items.map { q in
            switch q.name {
            case "password", "token": return URLQueryItem(name: q.name, value: "redacted")
            case "url": return URLQueryItem(name: q.name, value: q.value.map(PaseoWire.redact))
            default: return q
            }
        }
        return c.string ?? "visor://(unreadable link)"
    }

    /// A display name: control characters as spaces, whitespace collapsed, at most 64 characters.
    static func clean(_ s: String) -> String {
        let scalars = s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : $0 }
        let words = String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace)
        return String(words.joined(separator: " ").prefix(maxNameLength))
    }

    /// Lowercase `[a-z0-9._-]`, other runs as one `-`, trimmed; the host when nothing is left.
    static func sourceID(_ name: String, host: String) -> String {
        func slug(_ s: String) -> String {
            var out = ""
            for ch in s.lowercased().unicodeScalars {
                if ("a"..."z").contains(ch) || ("0"..."9").contains(ch) || ch == "." || ch == "_" || ch == "-" {
                    out.unicodeScalars.append(ch)
                } else if !out.hasSuffix("-") {
                    out += "-"
                }
            }
            let trimmed = String(out.prefix(maxIDLength)).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
            return trimmed
        }
        let a = slug(name)
        if !a.isEmpty { return a }
        let b = slug(host)
        return b.isEmpty ? "source" : b
    }

    static func uniqueID(_ base: String, among ids: Set<String>) -> String {
        let lower = Set(ids.map { $0.lowercased() })
        guard lower.contains(base) else { return base }
        var n = 2
        while lower.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }

    /// Same URL ignoring scheme and host case and trailing slashes.
    public static func sameURL(_ a: String, _ b: String) -> Bool {
        func norm(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespaces)
            while t.hasSuffix("/") { t.removeLast() }
            guard var c = URLComponents(string: t) else { return t }
            c.scheme = c.scheme?.lowercased(); c.host = c.host?.lowercased()
            return c.string ?? t
        }
        return norm(a) == norm(b)
    }

    /// What `<base>/.well-known/activity` says, for the confirmation; nil when it doesn't answer
    /// as an activity server.
    public struct Descriptor: Equatable, Sendable {
        public var originID: String?
        public var name: String?
    }

    public static func describe(_ base: String, timeout: TimeInterval = 3, session: URLSession = .shared) async -> Descriptor? {
        guard let u = URL(string: base + "/.well-known/activity") else { return nil }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (d, resp) = try? await session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              obj["protocol"] as? String == "activity" else { return nil }
        let origin = obj["origin"] as? [String: Any]
        return Descriptor(originID: origin?["id"] as? String, name: origin?["name"] as? String)
    }
}
