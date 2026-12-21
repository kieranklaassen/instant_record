import SwiftUI

#if DEBUG
enum AppliedPresentationBackground: Equatable, Sendable {
    case none
    case system
    case page(Color)
}

struct AppliedPresentationBackgroundKey: PreferenceKey {
    static let defaultValue = AppliedPresentationBackground.none
    static func reduce(value: inout AppliedPresentationBackground, nextValue: () -> AppliedPresentationBackground) {
        let next = nextValue()
        if next != .none { value = next }
    }
}
#endif

private extension View {
    @ViewBuilder func reportAppliedPresentationBackground(_ page: Color?) -> some View {
        #if DEBUG
        preference(key: AppliedPresentationBackgroundKey.self, value: page.map(AppliedPresentationBackground.page) ?? .system)
        #else
        self
        #endif
    }
}

/// Shared modal navigation state for `SheetView`, `CoverRouteHost`, and inline
/// `FullScreenCoverView`. Owns a single `AppHost.guests` entry per presented
/// modal so root replacement, pushed route replacement, nested sheet dismissal,
/// and modal teardown all stay synchronized without stale guest routes.
@MainActor
final class ModalRouteState: ObservableObject {
    @Published var root: Route?
    @Published var path: [Route] = []
    @Published var over: Route?
    private let opensRoot: Bool
    private var openedRoot: Route?
    private var pendingOpen: Route?
    private var isAttached = false
    private struct WeakChild {
        weak var state: ModalRouteState?
    }

    private(set) var overSession: UInt64 = 0
    private weak var host: AppHost?
    private weak var parent: ModalRouteState?
    private var nested: [ObjectIdentifier: WeakChild] = [:]

    init(root: Route? = nil, opensRoot: Bool = false) {
        self.root = root
        self.opensRoot = opensRoot
    }

    var id: ObjectIdentifier { ObjectIdentifier(self) }

    var routes: [Route] {
        (root.map { [$0] } ?? []) + path + (over.map { [$0] } ?? [])
    }

    func attach(to host: AppHost?, parent: ModalRouteState?) {
        if let oldParent = self.parent, oldParent !== parent {
            oldParent.nested.removeValue(forKey: id)
        }
        isAttached = true
        self.host = host
        self.parent = parent
        if let parent {
            parent.nested = parent.nested.filter { $0.value.state != nil }
            parent.nested[id] = WeakChild(state: self)
        }
        let pending = pendingOpen
        pendingOpen = nil
        let openRoute: Route?
        if let pending, routes.contains(pending) {
            if pending == root {
                openedRoot = root
            }
            openRoute = pending
        } else if opensRoot, let root, openedRoot != root {
            openedRoot = root
            openRoute = root
        } else {
            openRoute = nil
        }
        host?.visited(routes, in: id, openingRoute: openRoute)
    }

    func update(on host: AppHost?) {
        guard isAttached else { return }
        self.host = host
        host?.visited(routes, in: id)
    }

    func push(_ target: Route) {
        path.append(target)
        if !isAttached {
            pendingOpen = target
        }
    }

    /// Replaces the top pushed route when `path` is non-empty, or the modal's
    /// root route otherwise (including inline covers whose initial `root` was
    /// `nil`), keeping replacement scoped inside the modal and firing `open`
    /// once for the newly shown route.
    func replace(with target: Route, on host: AppHost?) {
        let activeHost = host ?? self.host
        if !path.isEmpty {
            guard path[path.count - 1] != target else { return }
            path[path.count - 1] = target
        } else {
            guard root != target else { return }
            root = target
            openedRoot = isAttached ? target : nil
        }
        if isAttached {
            self.host = activeHost
            activeHost?.visited(routes, in: id, openingRoute: target)
            Opens.tellReplaced()
        } else {
            pendingOpen = target
        }
    }

    func presentSheet(_ target: Route, on host: AppHost?) {
        guard over != target else { return }
        let replacing = over != nil
        over = target
        if !isAttached {
            pendingOpen = target
        } else if replacing {
            let activeHost = host ?? self.host
            self.host = activeHost
            activeHost?.visited(routes, in: id, openingRoute: target)
        }
    }

    func dismissOver(on host: AppHost?) {
        let activeHost = host ?? self.host
        let dismissed = over
        if over != nil { over = nil }
        if let dismissed, pendingOpen == dismissed {
            pendingOpen = nil
        }
        let hadNested = leaveNested(from: activeHost)
        if !isAttached || dismissed != nil || hadNested {
            overSession &+= 1
        }
        if isAttached {
            self.host = activeHost
            activeHost?.visited(routes, in: id, opening: false)
        }
    }

    func reset(root next: Route?, on host: AppHost?) {
        let activeHost = host ?? self.host
        let hadOver = over != nil
        if hadOver { over = nil }
        let hadNested = leaveNested(from: activeHost)
        if hadOver || hadNested {
            overSession &+= 1
        }
        if !path.isEmpty { path = [] }
        if root != next { root = next }
        pendingOpen = nil
        guard isAttached else {
            openedRoot = nil
            return
        }
        self.host = activeHost
        if opensRoot, let next {
            openedRoot = next
            activeHost?.visited(routes, in: id, openingRoute: next)
        } else {
            openedRoot = nil
            activeHost?.visited(routes, in: id, opening: false)
        }
    }

    func leave(from host: AppHost?) {
        let activeHost = host ?? self.host
        isAttached = false
        pendingOpen = nil
        let hadOver = over != nil
        if hadOver { over = nil }
        let hadNested = leaveNested(from: activeHost)
        if hadOver || hadNested {
            overSession &+= 1
        }
        parent?.nested.removeValue(forKey: id)
        parent = nil
        activeHost?.visited([], in: id, opening: false)
    }

    @discardableResult
    private func leaveNested(from host: AppHost?) -> Bool {
        let children = nested.values.compactMap(\.state)
        nested.removeAll()
        for child in children {
            child.leave(from: host)
        }
        return !children.isEmpty
    }

    func opens(host: AppHost?) -> Opens {
        Opens(
            push: { [weak self] target in self?.push(target) },
            sheet: { [weak self, weak host] target in self?.presentSheet(target, on: host) },
            replace: { [weak self, weak host] target in self?.replace(with: target, on: host) },
            canReplace: { true }
        )
    }
}

private struct ModalParentStateKey: EnvironmentKey {
    static let defaultValue: ModalRouteState? = nil
}

extension EnvironmentValues {
    var modalParentState: ModalRouteState? {
        get { self[ModalParentStateKey.self] }
        set { self[ModalParentStateKey.self] = newValue }
    }
}

/// Shared navigation stack used by `SheetView` and inline `FullScreenCoverView`:
/// backs a `NavigationStack` with `path`, wires `Route` destinations with
/// `ZoomArrival` / `ZoomStack`, and optionally places a `.cancellationAction`
/// cover close button on the root view.
struct ModalNavigationStack<Root: View>: View {
    @Binding var path: [Route]
    let host: AppHost?
    let site: HybridSite?
    let views: Screens
    let close: String?
    let onClose: (@MainActor () -> Void)?
    @ViewBuilder let root: () -> Root

    var body: some View {
        NavigationStack(path: $path) {
            root()
                .modifier(CoverCloseToolbar(label: close, action: onClose))
                .navigationDestination(for: Route.self) {
                    PlaceView(route: $0, host: host, site: site, views: views)
                        .modifier(ZoomArrival(route: $0))
                }
        }
        .modifier(ZoomStack())
    }
}

/// Shared modal presentation host for `SheetView`, `CoverRouteHost`, and inline
/// `FullScreenCoverView`. Owns modal `path`, nested `.sheet` presentation,
/// `\.opens` routing, theme environment, presentation background, and
/// `AppHost.visited` lifecycle registration.
struct ModalPresentation<Content: View>: View {
    let initialRoot: Route?
    let host: AppHost?
    let site: HybridSite?
    let views: Screens
    let theme: Theme
    @Environment(\.modalParentState) private var parentState
    @StateObject private var state: ModalRouteState
    @ViewBuilder let content: (ModalRouteState, Binding<[Route]>) -> Content

    init(
        root: Route? = nil,
        opensRoot: Bool = false,
        host: AppHost?,
        site: HybridSite?,
        views: Screens,
        theme: Theme,
        @ViewBuilder content: @escaping (ModalRouteState, Binding<[Route]>) -> Content
    ) {
        self.initialRoot = root
        self.host = host
        self.site = site
        self.views = views
        self.theme = theme
        _state = StateObject(wrappedValue: ModalRouteState(root: root, opensRoot: opensRoot))
        self.content = content
    }

    var body: some View {
        content(state, $state.path)
            .presentationBackground(theme.page.map(AnyShapeStyle.init) ?? AnyShapeStyle(.background))
            .reportAppliedPresentationBackground(theme.page)
            .tint(theme.tint)
            .environment(\.theme, theme)
            .environment(\.opens, state.opens(host: host))
            .environment(\.modalParentState, nil)
            #if DEBUG
            .developmentTrouble(host)
            #endif
            .sheet(isPresented: Binding(get: { state.over != nil }, set: { if !$0 { state.dismissOver(on: host) } })) {
                // Erased, because the view is inside itself.
                if let over = state.over {
                    AnyView(
                        SheetView(route: over, host: host, site: site, views: views, theme: theme)
                            .id(state.overSession)
                            .environment(\.modalParentState, state)
                    )
                }
            }
            .onAppear { state.attach(to: host, parent: parentState) }
            .onChange(of: initialRoot) { _, next in state.reset(root: next, on: host) }
            .onChange(of: state.routes) { _, _ in state.update(on: host) }
            .onDisappear { state.leave(from: host) }
    }
}
