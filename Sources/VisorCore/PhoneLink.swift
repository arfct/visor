import Foundation

/// Which address opens an item on a phone.
public enum PhoneLink {
    /// The addresses to try in order. `appOnly` ones are web addresses to try only as universal
    /// links, which open the site's app; the last resort is the same page in the browser.
    ///
    /// The relay's `discord://-/channels/…` is the desktop app's form. On a phone Discord's app takes
    /// `https://discord.com/channels/…`, so a Discord link is turned into that one, also when a
    /// push carries no `web_url`.
    public static func candidates(url: String?, web: String?) -> [(url: URL, appOnly: Bool)] {
        let app = url.flatMap(allowed), page = web.flatMap(allowed) ?? url.flatMap(discordPage)
        var out: [(url: URL, appOnly: Bool)] = []
        if let page, isWeb(page) { out.append((page, true)) }
        if let app, !isWeb(app) { out.append((app, false)) }
        if let last = page ?? app, isWeb(last) { out.append((last, false)) }
        return out
    }

    /// The page for a `discord://-/channels/…` link.
    static func discordPage(_ s: String) -> URL? {
        guard let c = URLComponents(string: s), c.scheme?.lowercased() == "discord", c.path.hasPrefix("/channels/") else { return nil }
        return URL(string: "https://discord.com" + c.path)
    }

    private static func isWeb(_ u: URL) -> Bool { ["http", "https"].contains(u.scheme?.lowercased() ?? "") }

    /// A file is on another machine, and a script is nobody's page.
    private static func allowed(_ s: String) -> URL? {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), !["file", "javascript", "data", "visor"].contains(scheme) else { return nil }
        return u
    }

    /// `visor://item?key=…`: how the widget, which can only open its own app, names a row.
    public static func item(_ key: String) -> URL? {
        var c = URLComponents()
        c.scheme = AddLink.scheme; c.host = "item"
        c.queryItems = [URLQueryItem(name: "key", value: key)]
        return c.url
    }

    public static func itemKey(_ link: URL) -> String? {
        guard let c = URLComponents(url: link, resolvingAgainstBaseURL: false), c.scheme?.lowercased() == AddLink.scheme,
              c.host == "item" else { return nil }
        return c.queryItems?.first { $0.name == "key" }?.value
    }
}
