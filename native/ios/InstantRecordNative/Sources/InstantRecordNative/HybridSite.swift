import Foundation
import WebKit

/// The Rails server an app's pages come from, shared by every web view in
/// the app: its sign-in, and which of its addresses open as native places.
@MainActor
public final class HybridSite {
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
    private var changed: [ObjectIdentifier: () -> Void] = [:]

    /// `outside` opens what is another server's, or mail's, or the phone's.
    public convenience init(server: URL, outside: @escaping @MainActor (URL) -> Void) {
        self.init(server: server, data: .default(), outside: outside)
    }

    init(server: URL, data: WKWebsiteDataStore, outside: @escaping @MainActor (URL) -> Void) {
        self.server = server
        self.data = data
        self.outside = outside
    }

    func draw(with app: AppHost?, pages: LocalPages? = nil) {
        local = pages ?? LocalPages(app: app, server: server)
        let local = local
        Task { [weak self] in
            await self?.settled()
            await local?.learn()
            self?.tabs.forEach { $0.tab?.tellRoutes() }
        }
        guard let app else { return }
        self.app = app
        app.switched = { [weak self] in
            self?.local?.forget()
            // Records of a release's own are the account's it was taken for.
            self?.switched = true
            if self?.local?.shares != true { self?.turn(to: nil) }
            Task { await self?.local?.learn() }
            self?.tabs.forEach { $0.tab?.accountChanged() }
        }
        #if DEBUG
        app.redrawn = { [weak self] in
            Task {
                await self?.local?.learn()
                self?.tabs.forEach { $0.tab?.redrawn() }
            }
        }
        #endif
        app.changed = { [weak self] in self?.tabs.forEach { $0.tab?.recordsChanged() } }
        // The page that wrote has drawn what it wrote.
        app.replaced = { [weak self] in self?.tabs.forEach { $0.tab?.databaseReplaced() } }
        app.shared = { [weak self] writer in self?.tabs.forEach { if $0.tab?.web !== writer { $0.tab?.recordsChanged() } } }
    }

    private(set) weak var app: AppHost?
    private var taking = false
    var opening: Releases?
    var heeding = false
    /// Another account was opened since the app was.
    private(set) var switched = false

    /// The release in use at launch, watched until a page of it has opened.
    func start(with releases: Releases) async {
        guard let release = await releases.start() else { return }
        // One goes on as it was taken into use: with the phone's database, or
        // with one of its own, in which writes may wait.
        guard await releases.sharers().contains(release.list.number) else {
            turn(to: release, before: await releases.previous())
            opening = releases
            return
        }
        // Nothing of it is in a database of its own, so the library may take over at once.
        if await releases.caughtUp() { return await releases.retire() }
        // Its schema is no longer the library's, which has its records and draws.
        guard await app?.shares(release.list) == true else { return await releases.left() }
        turn(to: release, before: await releases.previous(), shares: true)
        opening = releases
    }

    /// A page of this app was seen.
    func saw() {
        guard let releases = opening, local?.release != nil else { return }
        opening = nil
        Task { await releases.wasSeen() }
    }

    /// The app's own library is as new as the release: send what waits in
    /// the release, and draw with the library from the next launch.
    func retire(_ releases: Releases, mount: String, prepare: @escaping (inout URLRequest) -> Void) async {
        guard let release = await releases.current(), await releases.caughtUp() else { return }
        // One with no database of its own has nothing to send.
        if await releases.sharers().contains(release.list.number), local?.release == nil || local?.shares == true {
            await releases.retire()
            if local?.shares == true { turn(to: nil) }
            return
        }
        let trial = ReleaseTrial(release: release, server: server, mount: mount, prepare: prepare, data: data)
        let path = release.list.routes.first { $0.hasPrefix("GET /") && !$0.contains(":") }.map { String($0.dropFirst(4)) } ?? "/"
        if await trial.drained(path: path) { await releases.retire() }
    }

    private var ready: Task<Void, Never>?
    func hold(until task: Task<Void, Never>) { ready = task }
    func settled() async { await ready?.value }

    /// Look for a newer release, try it, and use it from the next page on.
    /// Writes of the library's that still wait to sync would be left behind
    /// by the first one, so it waits for them.
    @discardableResult
    func update(from releases: Releases, mount: String, prepare: @escaping (inout URLRequest) -> Void, waiting: @escaping () -> Int, synced: Bool = true) async -> Result<Int, Error> {
        guard let local, !taking else { return .failure(Releases.Trouble.old) }
        taking = true
        defer { taking = false }
        do {
            let release = try await releases.take()
            let shares = await app?.shares(release.list) ?? false
            // It would open on an empty database of its own.
            let first = !shares && (local.release == nil || local.shares)
            let path = release.list.routes.first { $0.hasPrefix("GET /") && !$0.contains(":") }.map { String($0.dropFirst(4)) } ?? "/"
            let copy = shares ? await app?.trial() : nil
            guard !shares || copy != nil else { return .failure(Releases.Trouble.untried) }
            defer { copy?.done() }
            let trial = ReleaseTrial(release: release, server: server, mount: mount, prepare: prepare, data: first ? data : .nonPersistent(), lender: copy?.lender)
            switch await trial.run(path: path, synced: synced && first) {
            case .opened: break
            case .untried: return .failure(Releases.Trouble.untried)
            case .broken:
                await releases.refuse(release.list.number)
                await releases.note(release.list.number, .refused, "trial")
                return .failure(Releases.Trouble.refused)
            }
            guard !first || waiting() == 0 else { return .failure(Releases.Trouble.old) }
            // What waits in the own database of the one in use is sent before it is left.
            let own = shares && !local.shares ? local.release : nil
            func drained() async -> Bool {
                guard let own else { return true }
                return await ReleaseTrial(release: own, server: server, mount: mount, prepare: prepare, data: data).drained(path: path)
            }
            guard await drained() else { return .failure(Releases.Trouble.untried) }
            // Written down first: the app may be put away before all is sent.
            if let own { await releases.drain(own.list.number) }
            try await releases.use(release.list.number, shares: shares)
            turn(to: release, before: await releases.previous(), shares: shares)
            if own != nil {
                // Its pages would go on writing where nobody looks any more,
                // and what one wrote until now is sent.
                tabs.forEach { $0.tab?.databaseReplaced() }
                if await drained() { await releases.drained() }
            }
            // Seen at the next launch: a page on show now is of what was before.
            opening = nil
            return .success(release.list.number)
        } catch { return .failure(error) }
    }

    /// Use a release from the next page on. A page on show is left as it is.
    func turn(to release: (folder: URL, list: Releases.List)?, before: URL? = nil, shares: Bool = false) {
        local?.turn(to: release, before: before, shares: shares)
        tabs.forEach { $0.tab?.tellRoutes() }
    }

    /// Say again which addresses the device draws.
    func tellRoutes(reloading: Bool = false) {
        tabs.compactMap(\.tab).forEach { tab in
            tab.tellRoutes()
            if reloading, tab.web.url?.scheme == LocalPages.scheme { tab.reload() }
        }
    }

    private struct Held { weak var tab: HybridTab? }
    private var tabs: [Held] = []
    func hold(_ tab: HybridTab) { tabs = tabs.filter { $0.tab != nil } + [Held(tab: tab)] }

    /// Whether an address is this app's: the server's, or the device's own.
    func owns(_ url: URL) -> Bool {
        url.scheme == LocalPages.scheme ? local != nil && url.host == "app" : Origin(url) == Origin(server)
    }

    func use(_ routes: [HybridConfig.Place]) { self.routes = routes }

    func place(at url: URL) -> (route: Route, sheet: Bool)? {
        guard owns(url) else { return nil }
        // The first that matches decides, also that it is a page.
        guard let place = routes.first(where: { $0.params(for: url) != nil }) else { return nil }
        return place.route(for: url).map { ($0, place.sheet) }
    }

    func watch(_ who: AnyObject, _ block: @escaping () -> Void) { changed[ObjectIdentifier(who)] = block }
    func unwatch(_ who: ObjectIdentifier) { changed[who] = nil }
}
