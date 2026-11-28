import Foundation
import WebKit

/// Opens a release where nobody sees it: whether it starts, draws its first
/// page and, the first time, has fetched the app's records.
@MainActor
final class ReleaseTrial {
    private let web: WKWebView
    private let pages: LocalPages

    /// `data` is the app's own store the first time, so that the records it
    /// fetches are there to be used. A later release is tried in a store of
    /// its own, since the one in use holds the database open.
    init(release: (folder: URL, list: Releases.List), server: URL, mount: String, prepare: @escaping (inout URLRequest) -> Void, data: WKWebsiteDataStore) {
        pages = LocalPages(app: nil, server: server, mount: mount, prepare: prepare, bundled: nil)
        pages.turn(to: release)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = data
        configuration.applicationNameForUserAgent = HybridTab.agent
        configuration.setURLSchemeHandler(pages, forURLScheme: LocalPages.scheme)
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: configuration)
    }

    /// `synced` also asks that a sync pass has run, without which a first
    /// release would open on an empty phone.
    func passes(path: String, synced: Bool, within seconds: TimeInterval = 45) async -> Bool {
        web.load(URLRequest(url: LocalPages.local(URL(string: path, relativeTo: LocalPages.root)?.absoluteURL ?? LocalPages.root)))
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let passed = try? await web.callAsyncJavaScript(Self.probe, arguments: ["synced": synced], contentWorld: .page) as? Bool, passed {
                // What was fetched is written down before this web view goes.
                _ = try? await web.callAsyncJavaScript("await window.__spinel.call('save')", contentWorld: .page)
                web.stopLoading()
                return true
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return false
    }

    private static let probe = """
    const app = window.__spinel
    if (!app || !app.role || app.lastFault || !app.marks?.firstResponse || !document.body?.children.length) return false
    if (!synced) return true
    try { const pass = await app.call("sync"); return !!pass && !pass.failed && !pass.fault && !pass.offline } catch { return false }
    """
}
