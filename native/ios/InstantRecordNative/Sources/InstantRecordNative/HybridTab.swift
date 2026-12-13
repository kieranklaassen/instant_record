import Foundation
import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// One tab of a hybrid app: a web view with its own history, the native
/// elements its page asks for, and what a tap on one of them does.
@MainActor
public final class HybridTab: NSObject, ObservableObject {
    @Published public private(set) var signals: PageSignals?
    @Published public private(set) var canGoBack = false
    /// Why the page could not be loaded, if it could not.
    @Published public private(set) var failure: String?
    @Published public private(set) var toast: PageSignals.Toast?
    /// An address a page asked to share.
    @Published public var sharing: URL?

    /// The native places this page opened over itself, oldest first.
    @Published var path: [Route] = []
    @Published var sheet: Route?
    struct PendingReplace: Equatable {
        let id = UUID()
        let route: Route
    }
    @Published var pendingReplace: PendingReplace?
    var forwardsReplace = false

    public let web: WKWebView
    private let site: HybridSite
    private let start: String
    private var server: URL { site.server }
    private var started = false
    private var asked: URL?
    private var committedURL: URL?
    private var provisionalNavigation: WKNavigation?
    private var navigationGeneration: UInt64 = 0
    private var pendingNavigation: Task<Void, Never>?
    private var watching: [NSKeyValueObservation] = []
    private let watchID = UUID()
    private let forms = NSHashTable<WKBackForwardListItem>.weakObjects()
    private var isCommitted: Bool { committedURL != nil && provisionalNavigation == nil }

    private func hasCommittedScheme(_ scheme: String?) -> Bool {
        guard let scheme, isCommitted, let committed = committedURL, let current = web.url else { return false }
        return committed.scheme == scheme && current.scheme == scheme
    }

    init(site: HybridSite, path: String) {
        self.site = site
        start = path
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = site.data
        if let local = site.local { configuration.setURLSchemeHandler(local, forURLScheme: LocalPages.scheme) }
        configuration.applicationNameForUserAgent = Self.agent
        configuration.userContentController.addUserScript(
            WKUserScript(source: HybridBridge.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: configuration)
        super.init()
        configuration.userContentController.add(Ears(self), contentWorld: .page, name: HybridBridge.handler)
        configuration.userContentController.addScriptMessageHandler(Answers(self), contentWorld: .page, name: HybridBridge.caller)
        web.navigationDelegate = self
        web.uiDelegate = self
        // The edge swipe would stop at forms, which Back passes over.
        web.allowsBackForwardNavigationGestures = false
        watching = [
            web.observe(\.url) { [weak self] _, _ in Task { @MainActor [weak self] in self?.moved() } },
            web.observe(\.canGoBack) { [weak self] _, _ in Task { @MainActor [weak self] in self?.moved() } },
        ]
        site.hold(self)
        site.watch(watchID) { [weak self] in self?.tellRoutes() }
        #if DEBUG
        web.isInspectable = true
        #endif
    }

    deinit {
        let site = site, id = watchID
        Task { @MainActor in site.unwatch(id) }
    }

    /// What `native_app?` reads, and a server's log.
    static var agent: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let os = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        let system = "iOS"
        #else
        let system = "macOS"
        #endif
        return "InstantRecordNative/1 \(system)/\(os.majorVersion).\(os.minorVersion) App/\(info["CFBundleShortVersionString"] as? String ?? "1.0")"
    }

    /// Load the tab's first page, once.
    func load() {
        guard !started else { return }
        started = true
        go(start)
    }

    public func retry() {
        beginNavigation(stopLoading: true)
        failure = nil
        if let asked { web.load(URLRequest(url: asked)) } else { go(start) }
    }

    public func reload() {
        beginNavigation()
        if failure == nil, isCommitted, web.url != nil, web.reload() != nil { return }
        retry()
    }

    @discardableResult
    private func beginNavigation(stopLoading: Bool = false) -> UInt64 {
        navigationGeneration &+= 1
        pendingNavigation?.cancel()
        pendingNavigation = nil
        if stopLoading, web.isLoading { web.stopLoading() }
        return navigationGeneration
    }

    /// Go to an address, written as a page would write it: a native place
    /// when the address is one's, and a page otherwise.
    public func visit(_ href: String, replace: Bool = false) {
        guard let url = URL(string: href, relativeTo: web.url ?? server)?.absoluteURL else { return }
        if let place = site.place(at: url) {
            if place.sheet {
                if sheet != place.route { sheet = place.route }
            } else if replace {
                if !path.isEmpty {
                    if path[path.count - 1] != place.route { path[path.count - 1] = place.route }
                } else if forwardsReplace {
                    pendingReplace = PendingReplace(route: place.route)
                } else {
                    path.append(place.route)
                }
            } else {
                path.append(place.route)
            }
            return
        }
        go(href, replace: replace)
    }

    private func go(_ href: String, replace: Bool = false) {
        guard let url = URL(string: href, relativeTo: web.url ?? server)?.absoluteURL else { return }
        switch decide(url) {
        case .outside: site.outside(url)
        case .refuse: break
        case .stay:
            let generation = beginNavigation(stopLoading: true)
            if let local = site.local {
                let site = self.site
                let server = self.server
                let here = LocalPages.local(url)
                pendingNavigation = Task { [weak self] in
                    await site.settled()
                    guard !Task.isCancelled, self?.navigationGeneration == generation else { return }
                    if local.routes.isEmpty { await local.learn() }
                    guard !Task.isCancelled, let self, self.navigationGeneration == generation else { return }
                    self.pendingNavigation = nil
                    self.move(to: local.has(here) ? here : LocalPages.remote(url, server: server), replace: replace)
                }
                return
            }
            move(to: url, replace: replace)
        }
    }

    private func decide(_ url: URL, mainFrame: Bool = true, method: String = "GET") -> HybridNavigation {
        site.owns(url) ? .stay : HybridNavigation.decide(url, server: server, mainFrame: mainFrame, method: method)
    }

    private static let selectDirtyScript = """
    const selectDirty = field => {
      const options = [...field.options]
      if (field.multiple) return options.some(option => option.selected !== option.defaultSelected)
      const fallback = field.size > 1 ? null : (options.find(option => !option.disabled && !option.closest("optgroup")?.disabled) ?? null)
      const initial = options.findLast(option => option.defaultSelected) ?? fallback
      const current = field.selectedIndex >= 0 ? options[field.selectedIndex] : null
      return current !== initial
    }
    """

    /// The app's data changed: a page drawn from it is drawn again in place.
    func recordsChanged() {
        // A release redraws its own pages, from its own database.
        guard web.url?.scheme == LocalPages.scheme, site.local?.release == nil else {
            if site.local?.shares == true, web.url?.scheme == LocalPages.scheme { run("window.__spinel?.changed?.()") }
            return
        }
        // Not under a form that is being filled in or sent: it would be lost.
        run("""
        \(Self.selectDirtyScript)
        const event = new CustomEvent("instant-record:records-changed", { cancelable: true })
        const fields = [...document.querySelectorAll("input, textarea, select")].filter(field => field.type !== "hidden")
        const filled = fields.some(field => field.type === "checkbox" || field.type === "radio" ? field.checked !== field.defaultChecked :
          field.options ? selectDirty(field) : field.value !== field.defaultValue)
        const busy = document.querySelector("[aria-busy=true]") || document.activeElement?.matches?.("input, textarea, select, [contenteditable]") || form
        if (window.dispatchEvent(event) && !busy && !filled) window.Turbo?.session?.refresh?.(location.href)
        """, ["form": signals?.form ?? false])
    }

    #if DEBUG
    /// The Ruby that draws this page was saved. A page that cannot be drawn
    /// now is left as it is, with what is typed, which is put back in one
    /// that can.
    func redrawn() {
        guard hasCommittedScheme(LocalPages.scheme), failure == nil, let url = web.url, let local = site.local, local.release == nil else { return }
        let generation = navigationGeneration
        tellRoutes()
        Task { [weak self] in
            guard await local.answer(URLRequest(url: url)).status < 500,
                  let self, self.isCommitted, self.navigationGeneration == generation, self.web.url == url else { return }
            self.run("""
            \(Self.selectDirtyScript)
            const at = location.href
            const fields = () => [...document.querySelectorAll("input, textarea, select")].filter(field => !["hidden", "file", "password"].includes(field.type))
            const name = (field, n) => field.id ? "#" + field.id : (field.name || "") + ":" + n
            const chosen = field => field.options ? [...field.options].filter(option => option.selected).map(option => option.value) : null
            const said = fields().map((field, n) => ({ name: name(field, n), value: field.value, checked: field.checked, chosen: chosen(field),
              changed: field.type === "checkbox" || field.type === "radio" ? field.checked !== field.defaultChecked :
                field.options ? selectDirty(field) : field.value !== field.defaultValue })).filter(field => field.changed)
            const inside = fields().indexOf(document.activeElement)
            const focused = inside < 0 ? null : name(document.activeElement, inside)
            const back = () => {
              if (location.href !== at) return
              fields().forEach((field, n) => {
                const was = said.find(one => one.name === name(field, n))
                if (was) {
                  if (field.options) [...field.options].forEach(option => { option.selected = was.chosen.includes(option.value) })
                  else field.value = was.value
                  field.checked = was.checked
                }
                if (focused === name(field, n)) field.focus({ preventScroll: true })
              })
            }
            if (window.Turbo?.visit) {
              addEventListener("turbo:load", back, { once: true })
              setTimeout(() => removeEventListener("turbo:load", back), 3000)
              window.Turbo.visit(at, { action: "replace" })
            } else if (!said.length && !focused) location.reload()
            """)
        }
    }
    #endif

    /// The database under a page that shares it is another file.
    func databaseReplaced() {
        guard site.local?.shares == true else { return }
        reloadLocal()
    }

    /// What is on show is another account's.
    func accountChanged() {
        path = []
        sheet = nil
        pendingReplace = nil
        site.activeApp?.visited([], in: ObjectIdentifier(self))
        signals = nil
        toast = nil
        sharing = nil
        canGoBack = false
        forms.removeAllObjects()
        reloadForAccountChange()
    }

    private func reloadLocal() {
        let hadPending = pendingNavigation != nil
        if hasCommittedScheme(LocalPages.scheme), failure == nil {
            let current = web.url
            beginNavigation()
            if let navigation = web.reload() {
                committedURL = nil
                provisionalNavigation = navigation
                if let current { asked = current }
                return
            }
        }
        let localTarget = asked?.scheme == LocalPages.scheme ? asked : (web.url?.scheme == LocalPages.scheme ? web.url : nil)
        let pendingStart = !isCommitted && started && site.local != nil && (hadPending || asked == nil)
        guard localTarget != nil || pendingStart else { return }
        beginNavigation(stopLoading: true)
        failure = nil
        if let localTarget {
            committedURL = nil
            asked = localTarget
            provisionalNavigation = web.load(URLRequest(url: localTarget))
        } else {
            go(start)
        }
    }

    private func reloadForAccountChange() {
        let hadPending = pendingNavigation != nil
        if isCommitted, failure == nil, let current = web.url, site.owns(current) {
            beginNavigation()
            committedURL = nil
            asked = current
            if let navigation = web.reload() {
                provisionalNavigation = navigation
            } else {
                provisionalNavigation = web.load(URLRequest(url: current))
            }
            return
        }
        let target: URL? = if let asked, site.owns(asked) {
            asked
        } else if let current = web.url, site.owns(current) {
            current
        } else {
            nil
        }
        let pendingStart = !isCommitted && started && (hadPending || asked == nil)
        beginNavigation(stopLoading: true)
        committedURL = nil
        provisionalNavigation = nil
        failure = nil
        if let target {
            asked = target
            provisionalNavigation = web.load(URLRequest(url: target))
        } else if pendingStart {
            go(start)
        }
    }

    private func move(to url: URL, replace: Bool) {
        asked = url
        // A page that is committed moves itself, so that Turbo and history
        // are its own. Without one the web view loads.
        guard hasCommittedScheme(url.scheme), failure == nil else {
            web.load(URLRequest(url: url))
            return
        }
        run("window.instantRecordHybrid.visit(url, replace)", ["url": url.absoluteString, "replace": replace])
    }

    /// A tap on a native element.
    public func tap(_ item: PageSignals.Item, replace: Bool = false) {
        if let href = item.href {
            visit(href, replace: replace || item.replace)
        } else if let click = item.click {
            run("window.instantRecordHybrid.click(selector)", ["selector": click])
        }
    }

    public func back() {
        guard let earlier = target() else { return }
        beginNavigation(stopLoading: true)
        web.go(to: earlier)
    }

    /// The address a share element shares: its own, or the page's.
    public func shared(_ item: PageSignals.Item) -> URL {
        (item.shareURL.flatMap { URL(string: $0, relativeTo: web.url ?? server)?.absoluteURL } ?? web.url ?? server).atServer(server)
    }

    func dismissToast() { toast = nil }

    private func target() -> WKBackForwardListItem? {
        let earlier = web.backForwardList.backList
        return HybridNavigation.back(over: earlier.map(forms.contains)).map { earlier[$0] }
    }

    func tellRoutes() {
        let drawn = site.local?.routes.filter { $0.verb == "GET" }.map(\.pattern) ?? []
        run("window.instantRecordHybrid?.routes(patterns, drawn)", ["patterns": site.routes.map { ["pattern": $0.pattern, "page": $0.page] as [String: Any] }, "drawn": drawn])
    }

    private func moved() {
        guard committedURL != nil else { return }
        tellRoutes()
        canGoBack = target() != nil
        run("window.instantRecordHybrid?.back(can)", ["can": canGoBack])
        run("window.instantRecordHybrid?.gather()")
    }

    private func run(_ script: String, _ arguments: [String: Any] = [:]) {
        web.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) { _ in }
    }

    // Only the main frame of the app's own server is listened to.
    private func trusts(_ message: WKScriptMessage) -> Bool {
        let from = message.frameInfo.securityOrigin
        if from.protocol == LocalPages.scheme { return message.frameInfo.isMainFrame && site.local != nil && from.host == "app" }
        return message.frameInfo.isMainFrame && Origin.matches(Origin(scheme: from.protocol, host: from.host, port: from.port), Origin(server))
    }

    fileprivate func answer(_ message: WKScriptMessage) async -> (Any?, String?) {
        guard committedURL != nil, trusts(message), let body = message.body as? [String: Any], let name = body["name"] as? String else { return (nil, "Not allowed") }
        guard let capabilities = site.capabilities else { return (nil, "This app was given no capabilities") }
        do {
            let said = try await capabilities.call(name, Capabilities.arguments(body["arguments"]))
            return JSONSerialization.isValidJSONObject(said) ? (said, nil) : (nil, "\(name) answered what is not JSON")
        } catch { return (nil, error.localizedDescription) }
    }

    fileprivate func hear(_ message: WKScriptMessage) {
        guard committedURL != nil, trusts(message), let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "signals": receive(body["signals"] as? String ?? "")
        case "back": back()
        case "visit": visit(body["url"] as? String ?? "", replace: body["replace"] as? Bool ?? false)
        case "share": share(body["url"] as? String ?? "")
        case "haptic": feel(body["feedback"] as? String ?? "")
        default: break
        }
    }

    private func receive(_ json: String) {
        guard committedURL != nil, let said = try? JSONDecoder().decode(PageSignals.self, from: Data(json.utf8)) else { return }
        // A snapshot that arrives late is another page's.
        guard said.url == web.url?.absoluteString else { return }
        if said.drawn == true, web.url?.scheme == LocalPages.scheme { site.saw() }
        if said != signals { signals = said }
        if let new = said.toast { toast = new }
        if let current = web.backForwardList.currentItem {
            if said.form { forms.add(current) } else { forms.remove(current) }
        }
        canGoBack = target() != nil
    }

    private func share(_ address: String) {
        guard let url = URL(string: address, relativeTo: web.url ?? server)?.absoluteURL, site.owns(url) || Origin(url) != nil else { return }
        // What is shared is the server's address: the device's opens nowhere else.
        sharing = url.scheme == LocalPages.scheme ? LocalPages.remote(url, server: server) : url
    }

    private func feel(_ feedback: String) {
        Haptics.play(feedback)
    }
}

// The web view keeps its message handler, so a tab that was its own would
// never go away.
private final class Ears: NSObject, WKScriptMessageHandler {
    weak var tab: HybridTab?
    init(_ tab: HybridTab) { self.tab = tab }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { tab?.hear(message) }
    }
}

private final class Answers: NSObject, WKScriptMessageHandlerWithReply {
    weak var tab: HybridTab?
    init(_ tab: HybridTab) { self.tab = tab }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard let tab else { return (nil, "Closed") }
        return await tab.answer(message)
    }
}

extension HybridTab: WKNavigationDelegate, WKUIDelegate {
    private static func isUserInitiated(_ type: WKNavigationType) -> Bool {
        switch type {
        case .linkActivated, .formSubmitted, .formResubmitted:
            return true
        case .backForward, .reload, .other:
            return false
        @unknown default:
            return false
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        // No target frame is a new window, which this app has none of.
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        let userInitiated = Self.isUserInitiated(action.navigationType)
        if mainFrame, pendingNavigation != nil, !userInitiated {
            return decisionHandler(.cancel)
        }
        let method = (action.request.httpMethod ?? "GET").uppercased()
        switch decide(url, mainFrame: mainFrame, method: method) {
        case .stay:
            if url.scheme == LocalPages.scheme {
                // A frame shows no page of the device, and only a page of its own sends one a form.
                let source = action.sourceFrame.securityOrigin
                let own = source.protocol == LocalPages.scheme && source.host == "app" && action.sourceFrame.isMainFrame
                guard mainFrame, method == "GET" || own else { return decisionHandler(.cancel) }
            }
            if mainFrame {
                if userInitiated { beginNavigation() }
                asked = url
            }
            decisionHandler(.allow)
        case .outside:
            site.outside(url)
            decisionHandler(.cancel)
        case .refuse: decisionHandler(.cancel)
        }
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // decidePolicyFor has sent an address of another server outside.
        guard let url = action.request.url, decide(url, method: action.request.httpMethod ?? "GET") == .stay else { return nil }
        let userInitiated = Self.isUserInitiated(action.navigationType)
        guard pendingNavigation == nil || userInitiated else { return nil }
        if userInitiated { beginNavigation() }
        webView.load(action.request)
        return nil
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        provisionalNavigation = navigation
    }

    // Before the page's images have come: it is already there to be tapped.
    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let current = provisionalNavigation, current !== navigation { return }
        committedURL = webView.url
        provisionalNavigation = nil
        site.local?.committed(webView)
        moved()
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let current = provisionalNavigation, current !== navigation { return }
        if provisionalNavigation === navigation { provisionalNavigation = nil }
        failure = nil
        ended()
        moved()
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let current = provisionalNavigation, current !== navigation { return }
        if provisionalNavigation === navigation { provisionalNavigation = nil }
        failed(error)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let current = provisionalNavigation, current !== navigation { return }
        if provisionalNavigation === navigation { provisionalNavigation = nil }
        failed(error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        let currentURL = isCommitted && failure == nil ? webView.url : nil
        committedURL = nil
        provisionalNavigation = nil
        // It may have had the database on loan.
        site.local?.lender?.revoke(from: webView)
        if let currentURL { asked = currentURL }
        reload()
    }

    private func failed(_ error: Error) {
        ended()
        let error = error as NSError
        // Not failures: a load another took the place of, and one that became
        // something else (the policy said no).
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        failure = error.localizedDescription
    }

    private func ended() {
        #if os(iOS)
        web.scrollView.refreshControl?.endRefreshing()
        #endif
    }

    /// Ensures a WebKit dialog completion handler is called exactly once, even
    /// when a presented alert is declined or dismissed without a button tap.
    final class OnceAnswer: @unchecked Sendable {
        private var fallback: (@MainActor @Sendable () -> Void)?

        @MainActor
        init(otherwise: @escaping @MainActor @Sendable () -> Void) {
            self.fallback = otherwise
        }

        @MainActor
        func answer(_ perform: () -> Void) {
            guard fallback != nil else { return }
            fallback = nil
            perform()
        }

        deinit {
            guard let fallback else { return }
            Task { @MainActor in fallback() }
        }
    }

    #if os(iOS)
    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        ask(message, [("OK", .default, { _ in completionHandler() })], otherwise: completionHandler)
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        ask(message, [("Cancel", .cancel, { _ in completionHandler(false) }), ("OK", .default, { _ in completionHandler(true) })],
            otherwise: { completionHandler(false) })
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (String?) -> Void) {
        ask(prompt, field: defaultText ?? "", [("Cancel", .cancel, { _ in completionHandler(nil) }), ("OK", .default, { completionHandler($0.textFields?.first?.text) })],
            otherwise: { completionHandler(nil) })
    }

    // WebKit must be answered exactly once, also when nothing can be shown or
    // the alert is dismissed programmatically without tapping a button.
    private func ask(_ message: String, field: String? = nil, _ choices: [(String, UIAlertAction.Style, (UIAlertController) -> Void)], otherwise: @escaping @MainActor @Sendable () -> Void) {
        var top = web.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard !choices.isEmpty, let top, top.viewIfLoaded?.window != nil, !top.isBeingDismissed, !top.isBeingPresented, top.transitionCoordinator == nil else {
            return otherwise()
        }
        let once = OnceAnswer(otherwise: otherwise)
        let panel = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        if let field { panel.addTextField { $0.text = field } }
        for (title, style, answer) in choices {
            panel.addAction(UIAlertAction(title: title, style: style) { [unowned panel] _ in
                once.answer { answer(panel) }
            })
        }
        top.present(panel, animated: true)
    }
    #elseif os(macOS)
    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        let panel = NSAlert()
        panel.messageText = message
        panel.runModal()
        completionHandler()
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        let panel = NSAlert()
        panel.messageText = message
        panel.addButton(withTitle: "OK")
        panel.addButton(withTitle: "Cancel")
        completionHandler(panel.runModal() == .alertFirstButtonReturn)
    }
    #endif
}

private extension URL {
    func atServer(_ server: URL) -> URL { scheme == LocalPages.scheme ? LocalPages.remote(self, server: server) : self }
}
