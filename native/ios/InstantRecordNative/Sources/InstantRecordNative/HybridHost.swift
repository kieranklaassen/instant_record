import Foundation
import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// One SwiftUI view tab of a hybrid app, holding the places pushed or
/// presented over it.
@MainActor
final class ViewTab: ObservableObject {
    let name: String
    @Published var path: [Route] = []
    @Published var sheet: Route?

    init(name: String) {
        self.name = name
    }
}

/// A hybrid app: the tabs and routes the server's config names, each drawn
/// by a web page, a Ruby screen or a SwiftUI view, whichever this app has.
@MainActor
public final class HybridHost: ObservableObject {
    /// One tab as shown: one of the three.
    struct Shown: Identifiable {
        enum Kind { case page(HybridTab), screen(AppHost), view(ViewTab) }
        let id: String
        let tab: HybridConfig.Tab
        let kind: Kind
        var page: HybridTab? { if case .page(let page) = kind { page } else { nil } }
        var view: ViewTab? { if case .view(let view) = kind { view } else { nil } }
        var guestID: ObjectIdentifier? {
            switch kind {
            case .page(let page): ObjectIdentifier(page)
            case .view(let view): ObjectIdentifier(view)
            case .screen: nil
            }
        }
    }

    @Published private(set) var config: HybridConfig
    @Published private(set) var shown: [Shown] = []
    @Published var selected = ""
    @Published private(set) var accountGeneration: UInt64 = 0
    public let site: HybridSite
    /// The app whose Ruby draws screens, when there is one.
    let app: AppHost?
    let views: Screens
    /// The app's widgets. Those of `app`, unless it has none.
    public var widgets: Widgets? {
        get { ownWidgets ?? app?.widgets }
        set { ownWidgets = newValue }
    }
    private var ownWidgets: Widgets?
    private let screens: Set<String>
    private let store: HybridConfigStore
    private let releases: Releases?
    private let mount: String
    private let prepare: (inout URLRequest) -> Void
    /// The release last taken over the air, or why one was not.
    @Published public private(set) var update: Result<Int, Error>?
    private var readingGeneration: UInt64?
    private var pendingRefreshGeneration: UInt64?
    private var releasing = false
    private let switchWatchID = UUID()

    /// - app: the compiled app, started. A tab that names its first screen is
    ///   drawn by it.
    /// - screens: the Ruby screens a route may open, by name.
    /// - views: SwiftUI views for an app with no compiled Ruby. With `app`,
    ///   its own are used.
    public convenience init(server: URL, mount: String = "/instant_record", app: AppHost? = nil, screens: Set<String> = [], views: Screens = Screens(), capabilities: Capabilities? = nil, releases: Releases? = nil, prepare: @escaping (inout URLRequest) -> Void = { _ in }, outside: @escaping @MainActor (URL) -> Void = HybridHost.open) {
        let site = HybridSite(server: server, outside: outside)
        // Given none, the standard ones. An empty one allows none.
        let capabilities = capabilities ?? Capabilities()
        site.capabilities = capabilities
        if app?.capabilities == nil { app?.capabilities = capabilities }
        self.init(site: site, releases: releases, prepare: prepare, app: app, screens: screens, views: views, mount: mount, defaults: .standard, exchange: Transport(prepare: prepare).exchange)
    }

    init(site: HybridSite, releases: Releases? = nil, prepare: @escaping (inout URLRequest) -> Void = { _ in }, app: AppHost?, screens: Set<String>, views: Screens, mount: String = "/instant_record", defaults: UserDefaults, exchange: @escaping (String) -> String) {
        self.site = site
        self.releases = releases
        self.mount = mount
        self.prepare = prepare
        self.app = app
        self.screens = app == nil ? [] : screens
        self.views = app?.views ?? views
        store = HybridConfigStore(server: site.server, mount: mount, defaults: defaults, exchange: exchange)
        config = store.kept() ?? .bare
        app?.site = site
        // With compiled Rails its pages are drawn here, with or without a network.
        if let app, app.drawsPages {
            site.draw(with: app, pages: LocalPages(app: app, server: site.server, mount: mount, prepare: prepare))
        } else {
            if releases != nil {
                site.draw(with: nil, pages: LocalPages(app: nil, server: site.server, mount: mount, prepare: prepare))
            }
            site.watchSwitch(on: app)
        }
        site.watchAccountSwitch(switchWatchID) { [weak self] in self?.accountChanged() }
        // A release in use is there before the first page is asked for.
        if let releases {
            let expectedLocal = site.local
            #if DEBUG
            let appBox = WeakBox(app)
            #endif
            site.hold(until: Task { [weak site, weak expectedLocal] in
                #if DEBUG
                // The pages are the Mac's while it draws the app.
                if await Self.isDeveloping(appBox) { return }
                #endif
                guard let site, site.local === expectedLocal else { return }
                await site.start(with: releases)
            })
        }
        show(config)
    }

    deinit {
        let site = site, id = switchWatchID
        Task { @MainActor in site.unwatchAccountSwitch(id) }
    }

    func accountChanged() {
        for tab in shown.compactMap(\.view) {
            tab.path = []
            tab.sheet = nil
            app?.visited([], in: ObjectIdentifier(tab))
        }
        for tab in shown.compactMap(\.page) {
            app?.visited([], in: ObjectIdentifier(tab))
        }
        accountGeneration &+= 1
    }

    /// In the browser, or whichever app an address is.
    public static func open(_ url: URL) {
        #if os(iOS)
        UIApplication.shared.open(url)
        #elseif os(macOS)
        NSWorkspace.shared.open(url)
        #endif
    }

    /// The app came to the front: read the config again.
    public func front() {
        Task { [weak self] in
            await self?.refresh()
        }
        // Not after the config: a server that never ends it would end this.
        Task { [weak self] in
            await self?.updateReleases()
        }
    }

    private func updateReleases() async {
        guard let releases, !releasing else { return }
        let generation = accountGeneration
        releasing = true
        defer { releasing = false }
        #if DEBUG
        // And what waits to be sent is counted in the Mac's database.
        if await Self.isDeveloping(WeakBox(app)) { return }
        guard accountGeneration == generation else { return }
        #endif
        await site.heed(releases, mount: mount, prepare: prepare)
        guard accountGeneration == generation else { return }
        await site.retire(releases, mount: mount, prepare: prepare)
        guard accountGeneration == generation else { return }
        let result = await site.update(from: releases, mount: mount, prepare: prepare, waiting: { [weak app = self.app] in app?.status.pending ?? 0 })
        guard accountGeneration == generation else { return }
        update = result
        await releases.tell()
    }

    /// Open the place a widget's tap names (DeepLink): in a matching SwiftUI
    /// view tab, in the tab Ruby draws for a Ruby screen, over the page on
    /// show, or over a SwiftUI view tab when there is no page tab. False, and
    /// nothing happens, for a URL that names no place links may open.
    @discardableResult
    public func open(_ url: URL) -> Bool {
        guard let widgets else { return false }
        // What links may open, of what the app can draw.
        let drawn = app.map { screens.union([$0.home]) } ?? []
        guard let route = DeepLink.route(url, scheme: widgets.scheme, opens: widgets.opens.union(app.map { [$0.home] } ?? []), views: views, server: site.server),
              !route.isScreen || drawn.contains(route.screen) else { return false }
        // Nothing stays over what is opened.
        app?.sheet = nil
        for tab in shown.compactMap(\.page) where tab.sheet != nil {
            tab.sheet = nil
            app?.visited(tab.path, in: ObjectIdentifier(tab))
        }
        for tab in shown.compactMap(\.view) where tab.sheet != nil {
            tab.sheet = nil
            app?.visited(tab.path, in: ObjectIdentifier(tab))
        }
        func push(_ route: Route, onto path: inout [Route], in stack: ObjectIdentifier) {
            guard path.last != route else { return }
            app?.comesByLink(route)
            path.append(route)
            // The tab may not have been on show, and have no view to say so.
            app?.visited(path, in: stack)
        }
        let ruby = shown.first { if case .screen = $0.kind { true } else { false } }
        let page = shown.first { $0.id == selected && $0.page != nil } ?? shown.first { $0.page != nil }
        let view = shown.first { $0.id == selected && $0.view != nil } ?? shown.first { $0.view != nil }
        if let name = route.viewName,
           let matched = shown.first(where: { $0.id == selected && $0.view?.name == name }) ?? shown.first(where: { $0.view?.name == name }),
           let tab = matched.view {
            selected = matched.id
            if route.params.isEmpty {
                if !tab.path.isEmpty {
                    tab.path = []
                    app?.visited([], in: ObjectIdentifier(tab))
                }
            } else {
                push(route, onto: &tab.path, in: ObjectIdentifier(tab))
            }
        } else if let app, let ruby, route.isScreen || (page == nil && view == nil) {
            selected = ruby.id
            app.go(to: route)
        } else if let page, let tab = page.page {
            selected = page.id
            push(route, onto: &tab.path, in: ObjectIdentifier(tab))
        } else if let view, let tab = view.view {
            selected = view.id
            push(route, onto: &tab.path, in: ObjectIdentifier(tab))
        } else {
            return false
        }
        return true
    }

    func refresh() async {
        if let activeGeneration = readingGeneration {
            if activeGeneration != accountGeneration {
                pendingRefreshGeneration = accountGeneration
            }
            return
        }
        defer {
            readingGeneration = nil
            pendingRefreshGeneration = nil
        }
        while true {
            let generation = accountGeneration
            readingGeneration = generation
            let storeBox = UncheckedTransfer(value: store)
            let fetched = await Task.detached { UncheckedTransfer(value: storeBox.value.fetchRaw()) }.value.value
            if accountGeneration == generation {
                if let fetched {
                    store.keep(fetched.body)
                    if fetched.config != config { show(fetched.config) }
                }
                return
            }
            guard pendingRefreshGeneration == accountGeneration else { return }
            pendingRefreshGeneration = nil
        }
    }

    #if DEBUG
    private nonisolated static func isDeveloping(_ app: WeakBox<AppHost>) async -> Bool {
        await app.value?.develops() == true
    }
    #endif

    // A tab that is still listed keeps its web view or view stack, and where it was.
    private func show(_ config: HybridConfig) {
        site.use(config.places(screens: screens, views: views))
        let drawn = config.screenTab(root: app?.home)
        let previous = shown
        let entry = config.tabs.firstIndex { $0.path == config.entryPath }
        let before = Dictionary(previous.map { ($0.id, $0) }) { first, _ in first }
        var seen: [String: Int] = [:]
        func id(_ kind: String, _ name: String) -> String {
            seen[kind + name, default: 0] += 1
            return "\(kind) \(name) \(seen[kind + name]!)"
        }
        var entered = false
        shown = config.tabs.enumerated().map { n, tab in
            if n == drawn, let app { return Shown(id: id("screen", ""), tab: tab, kind: .screen(app)) }
            if let view = tab.view, views.has(view) {
                let id = id("view", view)
                return Shown(id: id, tab: tab, kind: .view(before[id]?.view ?? ViewTab(name: view)))
            }
            // An entry that is no tab's own page is where the first page begins.
            let first = entry == nil && !entered ? config.entryPath : tab.path
            entered = true
            let id = id("page", first)
            return Shown(id: id, tab: tab, kind: .page(before[id]?.page ?? HybridTab(site: site, path: first)))
        }
        self.config = config
        // What a tab that is gone had opened is no longer on show.
        let kept = Set(shown.compactMap(\.guestID))
        for tabID in previous.compactMap(\.guestID) where !kept.contains(tabID) { app?.visited([], in: tabID) }
        if !shown.contains(where: { $0.id == selected }) {
            selected = (entry.flatMap { shown.indices.contains($0) ? shown[$0] : nil } ?? shown.first)?.id ?? ""
        }
        // The one on show now, so that it is drawn by the time it is seen, and
        // those that ask for it.
        for tab in shown where tab.tab.eager || tab.id == selected { tab.page?.load() }
    }
}

private struct UncheckedTransfer<Value>: @unchecked Sendable {
    let value: Value
}

#if DEBUG
private final class WeakBox<Value: AnyObject>: @unchecked Sendable {
    weak var value: Value?

    init(_ value: Value?) {
        self.value = value
    }
}
#endif
