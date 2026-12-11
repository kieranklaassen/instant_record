import Foundation
import WebKit
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A hybrid app: the tabs and routes the server's config names, each drawn
/// by a web page, a Ruby screen or a SwiftUI view, whichever this app has.
@MainActor
public final class HybridHost: ObservableObject {
    /// One tab as shown: one of the three.
    struct Shown: Identifiable {
        enum Kind { case page(HybridTab), screen(AppHost), view(String) }
        let id: String
        let tab: HybridConfig.Tab
        let kind: Kind
        var page: HybridTab? { if case .page(let page) = kind { page } else { nil } }
    }

    @Published private(set) var config: HybridConfig
    @Published private(set) var shown: [Shown] = []
    @Published var selected = ""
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
    private var reading = false
    private var releasing = false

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
        } else if releases != nil {
            site.draw(with: nil, pages: LocalPages(app: nil, server: site.server, mount: mount, prepare: prepare))
        }
        // A release in use is there before the first page is asked for.
        if let releases {
            #if DEBUG
            let appBox = WeakBox(app)
            #endif
            site.hold(until: Task { [weak site] in
                #if DEBUG
                // The pages are the Mac's while it draws the app.
                if await Self.isDeveloping(appBox) { return }
                #endif
                await site?.start(with: releases)
            })
        }
        show(config)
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
        releasing = true
        defer { releasing = false }
        #if DEBUG
        // And what waits to be sent is counted in the Mac's database.
        if await Self.isDeveloping(WeakBox(app)) { return }
        #endif
        await site.heed(releases, mount: mount, prepare: prepare)
        await site.retire(releases, mount: mount, prepare: prepare)
        update = await site.update(from: releases, mount: mount, prepare: prepare, waiting: { [weak app = self.app] in app?.status.pending ?? 0 })
        await releases.tell()
    }

    /// Open the place a widget's tap names (DeepLink): in the tab Ruby draws
    /// for a Ruby screen, if there is one, and otherwise over the page on
    /// show. False, and nothing happens, for a URL that names no place links
    /// may open.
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
        let ruby = shown.first { if case .screen = $0.kind { true } else { false } }
        let page = shown.first { $0.id == selected && $0.page != nil } ?? shown.first { $0.page != nil }
        if let app, let ruby, route.isScreen || page == nil {
            selected = ruby.id
            app.go(to: route)
        } else if let page, let tab = page.page {
            selected = page.id
            if tab.path.last != route {
                app?.comesByLink(route)
                tab.path.append(route)
                // The tab may not have been on show, and have no view to say so.
                app?.visited(tab.path, in: ObjectIdentifier(tab))
            }
        } else {
            return false
        }
        return true
    }

    func refresh() async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        let storeBox = UncheckedTransfer(value: store)
        let fresh = await Task.detached { UncheckedTransfer(value: storeBox.value.fetch()) }.value.value
        if let fresh, fresh != config { show(fresh) }
    }

    #if DEBUG
    private nonisolated static func isDeveloping(_ app: WeakBox<AppHost>) async -> Bool {
        await app.value?.develops() == true
    }
    #endif

    // A tab that is still listed keeps its web view, and where it was.
    private func show(_ config: HybridConfig) {
        site.use(config.places(screens: screens, views: views))
        let drawn = config.screenTab(root: app?.home)
        let dropped = shown.compactMap(\.page)
        let entry = config.tabs.firstIndex { $0.path == config.entryPath }
        let before = Dictionary(shown.map { ($0.id, $0) }) { first, _ in first }
        var seen: [String: Int] = [:]
        func id(_ kind: String, _ name: String) -> String {
            seen[kind + name, default: 0] += 1
            return "\(kind) \(name) \(seen[kind + name]!)"
        }
        var entered = false
        shown = config.tabs.enumerated().map { n, tab in
            if n == drawn, let app { return Shown(id: id("screen", ""), tab: tab, kind: .screen(app)) }
            if let view = tab.view, views.has(view) { return Shown(id: id("view", view), tab: tab, kind: .view(view)) }
            // An entry that is no tab's own page is where the first page begins.
            let first = entry == nil && !entered ? config.entryPath : tab.path
            entered = true
            let id = id("page", first)
            return Shown(id: id, tab: tab, kind: .page(before[id]?.page ?? HybridTab(site: site, path: first)))
        }
        self.config = config
        // What a tab that is gone had opened is no longer on show.
        let kept = Set(shown.compactMap(\.page).map(ObjectIdentifier.init))
        for page in dropped where !kept.contains(ObjectIdentifier(page)) { app?.visited([], in: ObjectIdentifier(page)) }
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
