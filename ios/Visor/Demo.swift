import Foundation
import VisorCore

/// Sample items for pictures and tests (`-demo` at launch), after the Mac's `Demo`.
enum Demo {
    static func seed(_ store: ActivityStore) {
        let now = Date()
        func item(_ id: String, _ source: String, _ title: String, _ project: String, _ state: ActivityItem.State, ago: TimeInterval,
                  reason: String? = nil, ask: String? = nil, detail: String? = nil, unread: Bool = false) -> ActivityItem {
            var i = ActivityItem(id: id, source: source, title: title, detail: detail, project: project, state: state,
                                 updatedAt: now.addingTimeInterval(-ago), origin: "studio")
            i.reason = reason; i.ask = ask; i.unread = unread; i.stateSince = i.updatedAt
            i.url = "https://example.com/\(id)"
            return i
        }
        var pinned = item("16", "claude-code", "Launch checklist", "storefront", .needsInput, ago: 900, ask: "3 decisions pending")
        pinned.pinned = true
        var secret = item("15", "claude-code", "Draft the offer letter", "hiring", .running, ago: 30, detail: "editing offer.md")
        secret.isPrivate = true
        var build = item("3", "ci", "Build the iPhone app", "mobile app", .running, ago: 200)
        build.progress = 0.62; build.color = "#00c8ff"
        store.setOriginName("Studio", for: "studio")
        store.setDirectory(ActivityDirectory(projects: ["storefront": .init(symbol: ActivityIcon(url: hexagon, template: true, color: "#e8457a")),
                                                        "mobile app": .init(symbol: ActivityIcon(url: hexagon, template: true, color: "#5b8def"))],
                                             people: ["ana": .init(name: "Ana"), "ben": .init(name: "Ben")]), path: "demo")
        secret.people = ["ana"]
        var checkout = item("6", "claude-code", "Fix the checkout bug", "storefront", .needsInput, ago: 20, reason: "permission", ask: "Allow it to run the tests?")
        checkout.people = ["ana"]
        var dark = item("7", "github", "Add dark mode to settings", "mobile app", .blocked, ago: 45, reason: "checks")
        dark.people = ["ben"]
        store.upsert([
            pinned, secret, build, checkout, dark,
            item("17", "cron", "📬 Send the weekly digest", "marketing", .waiting, ago: 60, unread: true),
            item("1", "codex", "Translate the help center", "support", .running, ago: 5, detail: "French, 40 of 120 pages"),
            item("2", "claude-code", "Update the pricing page", "website", .waiting, ago: 90, detail: "waiting for approval"),
            item("5", "gemini", "Plan next week's newsletter", "marketing", .idle, ago: 10800),
        ], defaultSource: "demo")
    }

    static let hexagon = "data:image/svg+xml;base64," + Data((#"<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="32 32 192 192">"#
        + #"<g fill="none" stroke="currentColor" stroke-width="16" stroke-linecap="round" stroke-linejoin="round"><path d="M128 48L200 88V168L128 208L56 168V88Z"/>"#
        + #"<path d="M124 96a32 32 0 0 0 0 64"/><path d="M148 100V156M172 112V144"/></g></svg>"#).utf8).base64EncodedString()
}
