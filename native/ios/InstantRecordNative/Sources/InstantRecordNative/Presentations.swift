import SwiftUI

enum CoverClosePlacement: Equatable, Sendable {
    case none
    case toolbar(String)
    case overlay(String)
}

#if DEBUG
final class CoverCloseHook: @unchecked Sendable {
    let perform: @MainActor () -> Void
    init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
}

struct AppliedCoverClose: Equatable, Sendable {
    let placement: CoverClosePlacement
    let hook: CoverCloseHook?

    static func == (lhs: AppliedCoverClose, rhs: AppliedCoverClose) -> Bool {
        lhs.placement == rhs.placement && (lhs.hook != nil) == (rhs.hook != nil)
    }
}

struct AppliedCoverCloseKey: PreferenceKey {
    static let defaultValue = AppliedCoverClose(placement: .none, hook: nil)
    static func reduce(value: inout AppliedCoverClose, nextValue: () -> AppliedCoverClose) {
        let next = nextValue()
        if next.placement != .none { value = next }
    }
}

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
    @ViewBuilder func reportAppliedCoverClose(_ placement: CoverClosePlacement, action: @escaping @MainActor () -> Void) -> some View {
        #if DEBUG
        preference(key: AppliedCoverCloseKey.self, value: AppliedCoverClose(placement: placement, hook: CoverCloseHook(action)))
        #else
        self
        #endif
    }

    @ViewBuilder func reportAppliedPresentationBackground(_ page: Color?) -> some View {
        #if DEBUG
        preference(key: AppliedPresentationBackgroundKey.self, value: page.map(AppliedPresentationBackground.page) ?? .system)
        #else
        self
        #endif
    }
}

/// Adds a `.cancellationAction` toolbar dismiss button to a cover root that sits
/// inside a `NavigationStack`.
struct CoverCloseToolbar: ViewModifier {
    let label: String?
    let action: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        if let label, let action {
            content
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(label, action: action)
                            .accessibilityIdentifier("cover-close")
                    }
                }
                .reportAppliedCoverClose(.toolbar(label), action: action)
        } else {
            content
        }
    }
}

/// Adds an accessible dismiss button overlay for covers whose root renders
/// without a `NavigationStack` bar (such as `split-navigation`, bare `swift`
/// views, or a loading root).
struct CoverCloseOverlay: ViewModifier {
    let label: String?
    let action: (@MainActor () -> Void)?

    func body(content: Content) -> some View {
        if let label, let action {
            content
                .overlay(alignment: .topTrailing) {
                    Button(label, action: action)
                        .buttonStyle(.bordered)
                        .padding()
                        .accessibilityIdentifier("cover-close")
                }
                .reportAppliedCoverClose(.overlay(label), action: action)
        } else {
            content
        }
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
    private weak var host: AppHost?
    private weak var parent: ModalRouteState?
    private weak var nested: ModalRouteState?

    init(root: Route? = nil, opensRoot: Bool = false) {
        self.root = root
        self.opensRoot = opensRoot
    }

    var id: ObjectIdentifier { ObjectIdentifier(self) }

    var routes: [Route] {
        (root.map { [$0] } ?? []) + path + (over.map { [$0] } ?? [])
    }

    func attach(to host: AppHost?, parent: ModalRouteState?) {
        isAttached = true
        self.host = host
        self.parent = parent
        parent?.nested = self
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
        over = nil
        if let dismissed, pendingOpen == dismissed {
            pendingOpen = nil
        }
        nested?.leave(from: activeHost)
        nested = nil
        if isAttached {
            self.host = activeHost
            activeHost?.visited(routes, in: id, opening: false)
        }
    }

    func reset(root next: Route?, on host: AppHost?) {
        let activeHost = host ?? self.host
        over = nil
        nested?.leave(from: activeHost)
        nested = nil
        path = []
        root = next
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
        over = nil
        nested?.leave(from: activeHost)
        nested = nil
        if parent?.nested === self { parent?.nested = nil }
        parent = nil
        activeHost?.visited([], in: id, opening: false)
    }

    func opens(host: AppHost?) -> Opens {
        Opens(
            push: { [weak self] target in self?.push(target) },
            sheet: { [weak self] target in self?.presentSheet(target, on: host) },
            replace: { [weak self] target in self?.replace(with: target, on: host) },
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

struct InspectorView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var presented = false

    nonisolated static func presentedKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func mainChildren(of node: Node) -> [Node] {
        node.children.filter { $0.kind != "inspector-content" }
    }

    nonisolated static func panelChildren(of node: Node) -> [Node] {
        node.children(of: "inspector-content")
    }

    nonisolated static func shouldUnwrapChildren(_ children: [Node]) -> Bool {
        children.count == 1 && PageNodeView.isFullBleed(children[0])
    }

    var body: some View {
        let key = Self.presentedKey(node.prop("presented"))
        let desired = key.map { host.local($0, on: route) == "true" }
        mainContent
            .inspector(isPresented: $presented) {
                panelContent
            }
            .onChange(of: desired, initial: true) { _, next in
                if let next, presented != next { presented = next }
            }
            .onChange(of: presented) { _, now in
                if let key { host.write(now ? "true" : "false", to: key, on: route, moving: false) }
            }
    }

    @ViewBuilder private var mainContent: some View {
        let items = Self.mainChildren(of: node)
        if items.isEmpty {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        } else if Self.shouldUnwrapChildren(items) {
            NodeView(node: items[0], route: route, host: host)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Node.keyed(items)) { NodeView(node: $0.node, route: route, host: host) }
            }
        }
    }

    @ViewBuilder private var panelContent: some View {
        let panels = Self.panelChildren(of: node)
        if panels.isEmpty {
            EmptyView()
        } else if panels.count == 1 {
            NodeView(node: panels[0], route: route, host: host)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Node.keyed(panels)) { NodeView(node: $0.node, route: route, host: host) }
            }
        }
    }
}

struct CoverRouteHost: View {
    let route: Route
    @ObservedObject var host: AppHost
    let theme: Theme
    var close: String? = nil
    var onClose: (@MainActor () -> Void)? = nil

    var body: some View {
        SheetView(
            route: route,
            host: host,
            site: host.site,
            views: host.views,
            theme: theme,
            close: close,
            onClose: onClose,
            opensRoot: true
        )
        .id(route)
    }
}

/// Hosts an inline `full-screen` cover inside `ModalPresentation`.
///
/// Initially renders `node.children` (wrapped in `ModalNavigationStack` unless
/// the sole child is `split-navigation` or `swift`). When a child triggers
/// `Opens.replace(target)` with an empty `path` — from either a wrapped or
/// unwrapped inline cover — `ModalRouteState` sets `state.root = target` rather
/// than mutating `host.root` behind the still-open cover, and this host swaps
/// its cover root to `ModalRootContent` while preserving the cover's close
/// control and modal lifecycle cleanup.
struct InlineCoverHost: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    let theme: Theme
    var close: String? = nil
    var onClose: (@MainActor () -> Void)? = nil

    private var resolvedClose: String? {
        onClose == nil ? nil : FullScreenCoverView.closeLabel(close)
    }

    var body: some View {
        ModalPresentation(host: host, site: host.site, views: host.views, theme: theme) { state, path in
            if let replaced = state.root {
                ModalRootContent(
                    route: replaced,
                    path: path,
                    host: host,
                    site: host.site,
                    views: host.views,
                    close: resolvedClose,
                    onClose: onClose
                )
            } else {
                inlineContent(path: path)
            }
        }
    }

    @ViewBuilder private func inlineContent(path: Binding<[Route]>) -> some View {
        let bodyContent = Group {
            if node.children.isEmpty {
                EmptyView()
            } else if FullScreenCoverView.shouldUnwrapChildren(node.children) {
                NodeView(node: node.children[0], route: route, host: host)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(node.keyed) { NodeView(node: $0.node, route: route, host: host) }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        if FullScreenCoverView.wrapsInlineInNavigationStack(node.children) {
            ModalNavigationStack(
                path: path,
                host: host,
                site: host.site,
                views: host.views,
                close: resolvedClose,
                onClose: onClose
            ) {
                bodyContent
            }
        } else {
            bodyContent
                .modifier(CoverCloseOverlay(label: resolvedClose, action: onClose))
        }
    }
}

struct FullScreenCoverView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @Environment(\.theme) private var theme
    @State private var presented = false

    nonisolated static func presentedKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func linkedRoute(of node: Node) -> Route? {
        let link = node.prop("link").trimmingCharacters(in: .whitespacesAndNewlines)
        return link.isEmpty ? nil : Route(link, node.params)
    }

    nonisolated static func closeLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func shouldUnwrapChildren(_ children: [Node]) -> Bool {
        children.count == 1 && PageNodeView.isFullBleed(children[0])
    }

    nonisolated static func wrapsInlineInNavigationStack(_ children: [Node]) -> Bool {
        guard children.count == 1 else { return true }
        return children[0].kind != "split-navigation" && children[0].kind != "swift"
    }

    nonisolated static func inlineClosePlacement(children: [Node], close: String?) -> CoverClosePlacement {
        guard let label = closeLabel(close) else { return .none }
        return wrapsInlineInNavigationStack(children) ? .toolbar(label) : .overlay(label)
    }

    var body: some View {
        let key = Self.presentedKey(node.prop("presented"))
        let desired = key.map { host.local($0, on: route) == "true" }
        Group {
            #if os(iOS)
            trigger.fullScreenCover(isPresented: $presented) { coverContent }
            #else
            trigger.sheet(isPresented: $presented) { coverContent }
            #endif
        }
        .onChange(of: desired, initial: true) { _, next in
            if let next, presented != next { presented = next }
        }
        .onChange(of: presented) { _, now in
            if let key { host.write(now ? "true" : "false", to: key, on: route, moving: false) }
        }
    }

    @ViewBuilder private var trigger: some View {
        let label = node.text
        let image = node.prop("image")
        if !label.isEmpty || !image.isEmpty {
            Button {
                presented = true
            } label: {
                if image.isEmpty {
                    Text(label)
                } else {
                    Label(label, systemImage: Icons.symbol(image))
                }
            }
        } else {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    private func closeAction(for label: String?) -> (@MainActor () -> Void)? {
        guard label != nil else { return nil }
        return { presented = false }
    }

    @ViewBuilder private var coverContent: some View {
        let close = Self.closeLabel(node.prop("close"))
        let dismiss = closeAction(for: close)
        if let target = Self.linkedRoute(of: node) {
            CoverRouteHost(route: target, host: host, theme: theme, close: close, onClose: dismiss)
        } else {
            InlineCoverHost(node: node, route: route, host: host, theme: theme, close: close, onClose: dismiss)
        }
    }
}
