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
    /// its own, since the one in use holds the database open. One that shares
    /// the phone's database is lent a copy of it.
    init(release: (folder: URL, list: Releases.List), server: URL, mount: String, prepare: @escaping (inout URLRequest) -> Void, data: WKWebsiteDataStore, lender: DatabaseLender? = nil) {
        pages = LocalPages(app: nil, server: server, mount: mount, prepare: prepare, bundled: nil)
        pages.lender = lender
        pages.turn(to: release, shares: lender != nil)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = data
        configuration.applicationNameForUserAgent = HybridTab.agent
        configuration.setURLSchemeHandler(pages, forURLScheme: LocalPages.scheme)
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: configuration)
    }

    /// A broken release is refused for good. One that could not be tried
    /// through, with no network or the app put away, is tried another time.
    enum Outcome { case opened, broken, untried }

    /// `synced` also asks that a sync pass has run, without which a first
    /// release would open on an empty phone.
    func run(path: String, synced: Bool, within seconds: TimeInterval = 45) async -> Outcome {
        defer { web.stopLoading() }
        web.load(URLRequest(url: LocalPages.local(URL(string: path, relativeTo: LocalPages.root)?.absoluteURL ?? LocalPages.root)))
        let clock = ContinuousClock(), end = clock.now + .seconds(seconds)
        var started = false
        while clock.now < end {
            switch await ask(Self.probe, ["synced": synced]) {
            case "opened":
                // What was fetched is written down before this web view goes.
                _ = await ask("await window.__spinel.call('save'); return 'saved'")
                return .opened
            case "broken": return .broken
            case "started": started = true
            default: break
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        // It ran, and had no server to speak to. Or the phone was too busy,
        // which a copy of its database on loan may be too.
        return started || synced || pages.lender != nil ? .untried : .broken
    }

    /// Send what waits in a release that is to be left. True when nothing does.
    func drained(path: String, within seconds: TimeInterval = 30) async -> Bool {
        defer { web.stopLoading() }
        web.load(URLRequest(url: LocalPages.local(URL(string: path, relativeTo: LocalPages.root)?.absoluteURL ?? LocalPages.root)))
        let clock = ContinuousClock(), end = clock.now + .seconds(seconds)
        while clock.now < end {
            if await ask("const pass = await window.__spinel?.call('sync'); return pass && pass.pending === 0 && !pass.held && pass.nextReleaseMs == null && !pass.failed && !pass.fault && !pass.offline ? 'sent' : ''") == "sent" { return true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return false
    }

    // A page that never answers is given up on.
    private func ask(_ script: String, _ arguments: [String: Any] = [:]) async -> String? {
        let timed = "return await Promise.race([(async () => { \(script) })(), new Promise(done => setTimeout(() => done('late'), 8000))])"
        return await withCheckedContinuation { done in
            var answered = false
            let once = { (said: String?) in
                guard !answered else { return }
                answered = true
                done.resume(returning: said)
            }
            web.callAsyncJavaScript(timed, arguments: arguments, in: nil, in: .page) { once((try? $0.get()) as? String) }
            // Nor is a process that died waited for.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { once(nil) }
        }
    }

    private static let probe = """
    const app = window.__spinel
    // The copy it was lent was not to be had just then.
    if (String(app?.lastFault?.exit ?? "").startsWith("database:")) return ""
    if (app?.lastFault) return "broken"
    if (!app?.role || !app.marks?.firstResponse || !document.body?.children.length) return ""
    if ((app.marks.firstStatus ?? 200) !== 200) return "broken"
    if (!synced) return "opened"
    try {
      const pass = await app.call("sync")
      if (pass?.fault) return "broken"
      return pass && !pass.failed && !pass.offline ? "opened" : "started"
    } catch { return "started" }
    """
}
