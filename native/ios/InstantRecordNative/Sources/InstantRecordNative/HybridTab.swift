import Foundation
import WebKit

/// One tab of a hybrid app: a web view with its own history, the native
/// elements its page asks for, and what a tap on one of them does.
@MainActor
public final class HybridTab: NSObject, ObservableObject {
    @Published public internal(set) var signals: PageSignals?
    @Published public internal(set) var canGoBack = false
    /// Why the page could not be loaded, if it could not.
    @Published public internal(set) var failure: String?
    @Published public internal(set) var toast: PageSignals.Toast?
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
    let site: HybridSite
    let start: String
    private var server: URL { site.server }
    private(set) var started = false
    var asked: URL?
    var committedURL: URL?
    var provisionalNavigation: WKNavigation?
    private(set) var navigationGeneration: UInt64 = 0
    private let pendingNavigationSlot = HybridTabTaskSlot()
    var pendingNavigation: Task<Void, Never>? { pendingNavigationSlot.current }
    #if DEBUG
    let redrawnSlot = HybridTabTaskSlot()
    var redrawnTask: Task<Void, Never>? { redrawnSlot.current }
    #endif
    private var watching: [NSKeyValueObservation] = []
    private let watchID = UUID()
    let forms = NSHashTable<WKBackForwardListItem>.weakObjects()
    var isCommitted: Bool { committedURL != nil && provisionalNavigation == nil }

    func hasCommittedScheme(_ scheme: String?) -> Bool {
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
        pendingNavigationSlot.cancel()
        #if DEBUG
        redrawnSlot.cancel()
        #endif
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
    func beginNavigation(stopLoading: Bool = false) -> UInt64 {
        navigationGeneration &+= 1
        pendingNavigationSlot.cancel()
        #if DEBUG
        redrawnSlot.cancel()
        #endif
        if stopLoading, web.isLoading { web.stopLoading() }
        return navigationGeneration
    }

    private func resolve(_ href: String) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = web.url ?? server
        if let encoded = HybridConfig.encodeNonASCIIForURI(trimmed),
           URL(string: encoded, encodingInvalidCharacters: false) != nil,
           let components = URLComponents(string: encoded, encodingInvalidCharacters: false),
           !(components.encodedHost?.contains("%") ?? false),
           let resolved = components.url(relativeTo: base)?.absoluteURL {
            return resolved
        }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    /// Go to an address, written as a page would write it: a native place
    /// when the address is one's, and a page otherwise.
    public func visit(_ href: String, replace: Bool = false) {
        guard let url = resolve(href) else { return }
        if let place = site.place(at: url) {
            if place.sheet {
                if sheet != place.route { sheet = place.route }
            } else if replace {
                if !path.isEmpty {
                    if path[path.count - 1] != place.route {
                        path[path.count - 1] = place.route
                        Opens.tellReplaced()
                    }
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

    func go(_ href: String, replace: Bool = false) {
        guard let url = resolve(href) else { return }
        switch decide(url) {
        case .outside: site.outside(url)
        case .refuse: break
        case .stay:
            let generation = beginNavigation(stopLoading: true)
            if let local = site.local {
                let site = self.site
                let server = self.server
                let here = LocalPages.local(url)
                let slot = pendingNavigationSlot
                let token = UUID()
                let task = Task { [weak self] in
                    defer { slot.clear(matching: token) }
                    guard !Task.isCancelled else { return }
                    await site.awaitSettled()
                    guard !Task.isCancelled, self?.navigationGeneration == generation else { return }
                    if local.routes.isEmpty { await local.learn() }
                    guard !Task.isCancelled, let self, self.navigationGeneration == generation else { return }
                    slot.clear(matching: token)
                    self.move(to: local.has(here) ? here : LocalPages.remote(url, server: server), replace: replace)
                }
                slot.replace(with: task, token: token)?.cancel()
                return
            }
            move(to: url, replace: replace)
        }
    }

    func decide(_ url: URL, mainFrame: Bool = true, method: String = "GET") -> HybridNavigation {
        site.owns(url) ? .stay : HybridNavigation.decide(url, server: server, mainFrame: mainFrame, method: method)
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

    func moved() {
        guard committedURL != nil else { return }
        tellRoutes()
        canGoBack = target() != nil
        run("window.instantRecordHybrid?.back(can)", ["can": canGoBack])
        run("window.instantRecordHybrid?.gather()")
    }

    func run(_ script: String, _ arguments: [String: Any] = [:]) {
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

private extension URL {
    func atServer(_ server: URL) -> URL { scheme == LocalPages.scheme ? LocalPages.remote(self, server: server) : self }
}

final class HybridTabTaskSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var entry: (token: UUID, task: Task<Void, Never>)?

    var current: Task<Void, Never>? {
        lock.withLock { entry?.task }
    }

    @discardableResult
    func replace(with task: Task<Void, Never>?, token: UUID = UUID()) -> Task<Void, Never>? {
        lock.withLock {
            let previous = entry?.task
            entry = task.map { (token: token, task: $0) }
            return previous == task ? nil : previous
        }
    }

    func clear(matching token: UUID) {
        lock.withLock {
            if entry?.token == token {
                entry = nil
            }
        }
    }

    func cancel() {
        replace(with: nil)?.cancel()
    }
}
