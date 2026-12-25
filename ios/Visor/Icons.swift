import SwiftUI
import UIKit
import VisorCore
import WebKit

/// Loads icons once per URL and keeps them as PNGs where the widget finds them. iOS can't decode
/// SVG, so WebKit draws those, as an image with scripts off.
@MainActor
final class Icons {
    static let shared = Icons()
    struct Loaded { var image: UIImage; var svg: Bool }
    private var tasks: [String: Task<Loaded?, Never>] = [:]
    private var web: WKWebView?
    private var turn: Task<Void, Never>?
    static let side: CGFloat = 48
    private static let maxBytes = 2_000_000

    func load(_ icon: ActivityIcon) async -> Loaded? {
        if let t = tasks[icon.url] { return await t.value }
        let t = Task { await fetch(icon) }
        tasks[icon.url] = t
        let r = await t.value
        // A failure is tried again the next time the row appears.
        if r == nil { tasks[icon.url] = nil }
        return r
    }

    private func fetch(_ icon: ActivityIcon) async -> Loaded? {
        guard let u = URL(string: icon.url), ["https", "http", "data"].contains(u.scheme?.lowercased() ?? ""),
              let (data, response) = try? await URLSession.shared.data(from: u), data.count <= Self.maxBytes,
              (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? true else { return nil }
        let svg = String(decoding: data.prefix(1024), as: UTF8.self).contains("<svg")
        guard let image = svg ? await draw(svg: data) : UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 144, height: 144)) else { return nil }
        if let f = IconFiles.url(icon.file) { try? image.pngData()?.write(to: f, options: .atomic) }
        return Loaded(image: image, svg: svg)
    }

    /// One at a time: there is one web view.
    private func draw(svg: Data) async -> UIImage? {
        let before = turn
        let t = Task { () -> UIImage? in
            await before?.value
            return await snapshot(svg)
        }
        turn = Task { _ = await t.value }
        return await t.value
    }

    private func snapshot(_ svg: Data) async -> UIImage? {
        let side = Self.side
        let w = web ?? {
            let c = WKWebViewConfiguration()
            c.defaultWebpagePreferences.allowsContentJavaScript = false
            c.websiteDataStore = .nonPersistent()
            let w = WKWebView(frame: CGRect(x: 0, y: 0, width: side, height: side), configuration: c)
            w.isOpaque = false; w.backgroundColor = .clear; w.scrollView.backgroundColor = .clear
            w.scrollView.contentInsetAdjustmentBehavior = .never
            web = w
            return w
        }()
        let html = """
        <meta name="viewport" content="width=\(Int(side)),initial-scale=1"><style>*{margin:0;background:transparent}\
        img{display:block;width:\(Int(side))px;height:\(Int(side))px;object-fit:contain}</style>\
        <img src="data:image/svg+xml;base64,\(svg.base64EncodedString())">
        """
        let done = Loading()
        w.navigationDelegate = done
        await done.load(w, html)
        let c = WKSnapshotConfiguration()
        c.rect = CGRect(x: 0, y: 0, width: side, height: side)
        c.afterScreenUpdates = true
        return try? await w.takeSnapshot(configuration: c)
    }

    private final class Loading: NSObject, WKNavigationDelegate {
        private var k: CheckedContinuation<Void, Never>?
        func load(_ w: WKWebView, _ html: String) async {
            await withCheckedContinuation { k = $0; w.loadHTMLString(html, baseURL: nil) }
        }
        private func end() { k?.resume(); k = nil }
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { end() }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { end() }
        func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { end() }
        func webViewWebContentProcessDidTerminate(_ w: WKWebView) { end() }
    }
}

/// An item's icon: a template takes the tint `ActivityIcon.tint(for:)` names; a picture gets
/// app-icon corners. With none, the first letter of the project or title in a line square.
struct IconView: View {
    var icon: ActivityIcon?
    var item: ActivityItem
    @State private var loaded: Icons.Loaded?
    @State private var missing = false

    var body: some View {
        Group {
            if let icon, let l = loaded {
                if icon.isTemplate(sniffedSVG: l.svg) {
                    Image(uiImage: l.image).renderingMode(.template).resizable().scaledToFit().foregroundStyle(tint(icon))
                } else {
                    Image(uiImage: l.image).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: l.svg ? 0 : 9, style: .continuous))
                }
            } else if icon == nil || missing {
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Ink.dim, lineWidth: 2.5).padding(4)
                    .overlay(Text(initial).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(Ink.dim))
            } else { Color.clear }
        }
        .accessibilityHidden(true)
        .task(id: icon?.url) {
            guard let icon else { return }
            loaded = await Icons.shared.load(icon)
            missing = loaded == nil
        }
    }

    private var initial: String {
        let name = item.project.flatMap { $0.isEmpty ? nil : $0 } ?? (item.isPrivate ? RowText.privateTitle : item.title)
        return name.first { $0.isLetter || $0.isNumber }.map { String($0).uppercased() } ?? ""
    }

    private func tint(_ icon: ActivityIcon) -> Color {
        switch icon.tint(for: item) {
        case .hex(let h): return Color(hex: h) ?? Ink.text
        case .state, .text: return item.state == .idle ? Ink.dim : Ink.text
        }
    }
}
