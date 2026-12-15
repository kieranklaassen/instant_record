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
    private var activeReleaseTask: (id: UUID, task: Task<Void, Never>)?
    var currentReleaseTask: Task<Void, Never>? { activeReleaseTask?.task }
    private let switchWatchID = UUID()
    private let frontTasks = FrontTaskBag()
    var activeFrontTaskCount: Int { frontTasks.count }
    func activeFrontTasks() -> [Task<Void, Never>] { frontTasks.snapshot() }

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
                guard !Task.isCancelled, let site, site.local === expectedLocal else { return }
                await site.start(with: releases)
            })
        }
        show(config)
    }

    deinit {
        frontTasks.cancelAll()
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
        trackFrontTask { hostBox in
            await Self.runRefresh(hostBox)
        }
        // Not after the config: a server that never ends it would end this.
        // Release checks use WeakBox<HybridHost> so deinit is not delayed, and
        // are not cancelled on deinit while ReleaseStages/ReleaseTrial remain
        // non-cancellable.
        guard releases != nil, !releasing, activeReleaseTask == nil else { return }
        let hostBox = WeakBox(self)
        let id = UUID()
        let releaseTask = Task { @MainActor in
            defer {
                if hostBox.value?.activeReleaseTask?.id == id {
                    hostBox.value?.activeReleaseTask = nil
                }
            }
            await Self.runUpdateReleases(hostBox)
        }
        activeReleaseTask = (id, releaseTask)
    }

    private func trackFrontTask(_ operation: @escaping @MainActor (WeakBox<HybridHost>) async -> Void) {
        let id = UUID()
        let bag = frontTasks
        let hostBox = WeakBox(self)
        let task = Task { @MainActor in
            defer { bag.remove(id) }
            guard !Task.isCancelled else { return }
            await operation(hostBox)
        }
        bag.insert(task, id: id)
    }

    private static func runUpdateReleases(_ hostBox: WeakBox<HybridHost>) async {
        guard !Task.isCancelled else { return }
        struct Context {
            let releases: Releases
            let site: HybridSite
            let mount: String
            let prepare: (inout URLRequest) -> Void
            let generation: UInt64
            let appBox: WeakBox<AppHost>
            let waiting: @MainActor () -> Int
        }
        let context: Context? = {
            guard let host = hostBox.value, let releases = host.releases, !host.releasing else { return nil }
            host.releasing = true
            let appBox = WeakBox(host.app)
            return Context(
                releases: releases,
                site: host.site,
                mount: host.mount,
                prepare: host.prepare,
                generation: host.accountGeneration,
                appBox: appBox,
                waiting: { appBox.value?.status.pending ?? 0 }
            )
        }()
        guard let context else { return }
        defer { hostBox.value?.releasing = false }
        func stillCurrent() -> Bool {
            guard !Task.isCancelled, let host = hostBox.value else { return false }
            return host.accountGeneration == context.generation
        }
        #if DEBUG
        // And what waits to be sent is counted in the Mac's database.
        if await Self.isDeveloping(context.appBox) { return }
        guard stillCurrent() else { return }
        #endif
        await context.site.heed(context.releases, mount: context.mount, prepare: context.prepare)
        guard stillCurrent() else { return }
        await context.site.retire(context.releases, mount: context.mount, prepare: context.prepare)
        guard stillCurrent() else { return }
        let result = await context.site.update(
            from: context.releases,
            mount: context.mount,
            prepare: context.prepare,
            waiting: context.waiting
        )
        guard stillCurrent() else { return }
        hostBox.value?.update = result
        guard !Task.isCancelled else { return }
        await context.releases.tell()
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
        await Self.runRefresh(WeakBox(self))
    }

    private static func runRefresh(_ hostBox: WeakBox<HybridHost>) async {
        guard !Task.isCancelled else { return }
        let initial: (store: HybridConfigStore, generation: UInt64)? = {
            guard let host = hostBox.value else { return nil }
            if let activeGeneration = host.readingGeneration {
                if activeGeneration != host.accountGeneration {
                    host.pendingRefreshGeneration = host.accountGeneration
                }
                return nil
            }
            let generation = host.accountGeneration
            host.readingGeneration = generation
            return (host.store, generation)
        }()
        guard var current = initial else { return }
        defer {
            if let host = hostBox.value {
                host.readingGeneration = nil
                host.pendingRefreshGeneration = nil
            }
        }
        while !Task.isCancelled {
            let storeBox = UncheckedTransfer(value: current.store)
            let fetched = await Self.fetchRaw(storeBox)
            guard !Task.isCancelled else { return }
            let next: (store: HybridConfigStore, generation: UInt64)? = {
                guard let host = hostBox.value else { return nil }
                if host.accountGeneration == current.generation {
                    if let fetched {
                        host.store.keep(fetched.body)
                        if fetched.config != host.config { host.show(fetched.config) }
                    }
                    return nil
                }
                guard host.pendingRefreshGeneration == host.accountGeneration else { return nil }
                host.pendingRefreshGeneration = nil
                let generation = host.accountGeneration
                host.readingGeneration = generation
                return (host.store, generation)
            }()
            guard let next else { return }
            current = next
        }
    }

    private nonisolated static func fetchRaw(
        _ storeBox: UncheckedTransfer<HybridConfigStore>
    ) async -> (config: HybridConfig, body: Data)? {
        guard !Task.isCancelled else { return nil }
        let waiter = AppHost.OneShotWaiter<UncheckedTransfer<(config: HybridConfig, body: Data)?>>()
        let detached = Task.detached {
            waiter.resolve(UncheckedTransfer(value: storeBox.value.fetchRaw()))
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.attach(continuation)
            }
        } onCancel: {
            detached.cancel()
            waiter.resolve(UncheckedTransfer(value: nil), cancelling: true)
        }
        return result.value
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

private final class WeakBox<Value: AnyObject>: @unchecked Sendable {
    weak var value: Value?

    init(_ value: Value?) {
        self.value = value
    }
}

private final class FrontTaskBag: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var cancelled = false

    var count: Int { lock.withLock { tasks.count } }

    func snapshot() -> [Task<Void, Never>] {
        lock.withLock { Array(tasks.values) }
    }

    func insert(_ task: Task<Void, Never>, id: UUID) {
        let shouldCancel: Bool = lock.withLock {
            if cancelled { return true }
            tasks[id] = task
            return false
        }
        if shouldCancel {
            task.cancel()
        }
    }

    func remove(_ id: UUID) {
        lock.withLock {
            tasks[id] = nil
        }
    }

    func cancelAll() {
        let active: [Task<Void, Never>] = lock.withLock {
            cancelled = true
            let values = Array(tasks.values)
            tasks.removeAll()
            return values
        }
        for task in active {
            task.cancel()
        }
    }
}
