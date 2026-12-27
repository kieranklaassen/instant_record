import Foundation
import WebKit

/// The Rails server an app's pages come from, shared by every web view in
/// the app: its sign-in, and which of its addresses open as native places.
@MainActor
public final class HybridSite {
    struct Epoch {
        let accountGeneration: UInt64
        let localGeneration: UInt64
        let localID: ObjectIdentifier?
    }

    struct OpeningRelease {
        let number: Int
        let localID: ObjectIdentifier?
        let shares: Bool
        let accountGeneration: UInt64
    }

    public let server: URL
    /// What pages may ask of the device.
    public var capabilities: Capabilities?
    /// Draws pages on the device, in an app with compiled Rails.
    private(set) var local: LocalPages?
    let data: WKWebsiteDataStore
    let outside: @MainActor (URL) -> Void
    /// The native place an address opens, if it opens one.
    private(set) var routes: [HybridConfig.Place] = [] {
        didSet { if routes != oldValue { changed.values.forEach { $0() } } }
    }
    private var changed: [UUID: () -> Void] = [:]
    private var accountSwitched: [UUID: () -> Void] = [:]

    let tasks = SiteTasks()
    private(set) weak var app: AppHost?
    private weak var switchApp: AppHost?
    var activeApp: AppHost? { app ?? switchApp }
    var taking = false
    private(set) var accountGeneration: UInt64 = 0
    private(set) var localGeneration: UInt64 = 0
    var openingRelease: OpeningRelease?
    var storedSeeing: (token: UUID, task: Task<Void, Never>)?
    var seeingTask: Task<Void, Never>? {
        get { storedSeeing?.task }
        set { storedSeeing = newValue.map { (UUID(), $0) } }
    }
    var opening: Releases? {
        didSet {
            if opening !== oldValue { openingRelease = nil }
        }
    }
    var heeding = false
    /// Another account was opened since the app was.
    private(set) var switched = false

    private struct Held { weak var tab: HybridTab? }
    private var tabs: [Held] = []

    /// `outside` opens what is another server's, or mail's, or the phone's.
    public convenience init(server: URL, outside: @escaping @MainActor (URL) -> Void) {
        self.init(server: server, data: .default(), outside: outside)
    }

    init(server: URL, data: WKWebsiteDataStore, outside: @escaping @MainActor (URL) -> Void) {
        self.server = server
        self.data = data
        self.outside = outside
    }

    deinit {
        tasks.cancelAll()
    }

    func captureEpoch() -> Epoch {
        Epoch(
            accountGeneration: accountGeneration,
            localGeneration: localGeneration,
            localID: local.map(ObjectIdentifier.init)
        )
    }

    func isCurrent(_ epoch: Epoch) -> Bool {
        accountGeneration == epoch.accountGeneration
            && localGeneration == epoch.localGeneration
            && local.map(ObjectIdentifier.init) == epoch.localID
    }

    func watchSwitch(on app: AppHost?) {
        if let previous = switchApp, previous !== app {
            previous.switched = nil
        }
        switchApp = app
        app?.switched = { [weak self] in
            self?.accountChanged()
        }
    }

    func draw(with app: AppHost?, pages: LocalPages? = nil) {
        if let previousApp = self.app, previousApp !== app {
            #if DEBUG
            previousApp.redrawn = nil
            #endif
            previousApp.changed = nil
            previousApp.replaced = nil
            previousApp.shared = nil
        }
        self.app = app
        watchSwitch(on: app)
        let previousLocal = local
        let nextLocal = pages ?? LocalPages(app: app, server: server)
        localGeneration &+= 1
        opening = nil
        local = nextLocal
        if let previousLocal, previousLocal !== nextLocal {
            previousLocal.forget()
        }
        scheduleLearn(waitForSettled: true) { site in
            site.tellRoutes()
        }
        guard let app else { return }
        #if DEBUG
        app.redrawn = { [weak self] in
            self?.scheduleLearn { site in
                site.tellRoutes()
                site.tabs.forEach { $0.tab?.redrawn() }
            }
        }
        #endif
        app.changed = { [weak self] in self?.tabs.forEach { $0.tab?.recordsChanged() } }
        // The page that wrote has drawn what it wrote.
        app.replaced = { [weak self] in self?.notifyDatabaseReplaced() }
        app.shared = { [weak self] writer in self?.tabs.forEach { if $0.tab?.web !== writer { $0.tab?.recordsChanged() } } }
    }

    /// Use a release from the next page on. A page on show is left as it is.
    func turn(to release: (folder: URL, list: Releases.List)?, before: URL? = nil, shares: Bool = false) {
        opening = nil
        local?.turn(to: release, before: before, shares: shares)
        tellRoutes()
    }

    /// Say again which addresses the device draws.
    func tellRoutes(reloading: Bool = false) {
        tabs.compactMap(\.tab).forEach { tab in
            tab.tellRoutes()
            if reloading, tab.web.url?.scheme == LocalPages.scheme { tab.reload() }
        }
    }

    func hold(_ tab: HybridTab) {
        tabs.removeAll { $0.tab == nil }
        guard !tabs.contains(where: { $0.tab === tab }) else { return }
        tabs.append(Held(tab: tab))
    }

    func notifyDatabaseReplaced() {
        Code.clearCache()
        tabs.forEach { $0.tab?.databaseReplaced() }
    }

    /// Whether an address is this app's: the server's, or the device's own.
    func owns(_ url: URL) -> Bool {
        url.scheme?.lowercased() == LocalPages.scheme ? local != nil && LocalPages.isAppURL(url) : Origin.matches(url, server)
    }

    func use(_ routes: [HybridConfig.Place]) { self.routes = routes }

    func place(at url: URL) -> (route: Route, sheet: Bool)? {
        guard owns(url) else { return nil }
        // The first that matches decides, also that it is a page.
        guard let place = routes.first(where: { $0.params(for: url) != nil }) else { return nil }
        return place.route(for: url).map { ($0, place.sheet) }
    }

    func accountChanged() {
        Code.clearCache()
        accountGeneration &+= 1
        local?.forget()
        // Records of a release's own are the account's it was taken for.
        switched = true
        if let local {
            if !local.shares { turn(to: nil) }
            scheduleLearn { site in
                site.tellRoutes()
            }
        } else {
            opening = nil
        }
        tabs.forEach { $0.tab?.accountChanged() }
        accountSwitched.values.forEach { $0() }
    }

    func watch(_ id: UUID, _ block: @escaping () -> Void) { changed[id] = block }
    func unwatch(_ id: UUID) { changed[id] = nil }
    func watchAccountSwitch(_ id: UUID, _ block: @escaping () -> Void) { accountSwitched[id] = block }
    func unwatchAccountSwitch(_ id: UUID) { accountSwitched[id] = nil }
}
