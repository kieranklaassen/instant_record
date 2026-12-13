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
#endif

private extension View {
    @ViewBuilder func reportAppliedCoverClose(_ placement: CoverClosePlacement, action: @escaping @MainActor () -> Void) -> some View {
        #if DEBUG
        preference(key: AppliedCoverCloseKey.self, value: AppliedCoverClose(placement: placement, hook: CoverCloseHook(action)))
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

/// Shared modal navigation state for `SheetView` and inline `FullScreenCoverView`.
@MainActor
final class ModalRouteState: ObservableObject {
    @Published var root: Route?
    @Published var path: [Route] = []
    @Published var over: Route?
    private weak var host: AppHost?
    private weak var nested: ModalRouteState?

    init(root: Route? = nil) {
        self.root = root
    }

    var id: ObjectIdentifier { ObjectIdentifier(self) }

    var routes: [Route] {
        (root.map { [$0] } ?? []) + path + (over.map { [$0] } ?? [])
    }

    func attach(to host: AppHost?, parent: ModalRouteState?) {
        self.host = host
        parent?.nested = self
        host?.visited(routes, in: id, opening: false)
    }

    func update(on host: AppHost?) {
        self.host = host
        host?.visited(routes, in: id)
    }

    func leave(from host: AppHost?) {
        over = nil
        nested?.leave(from: host ?? self.host)
        nested = nil
        (host ?? self.host)?.visited([], in: id)
    }

    func opens(host: AppHost?) -> Opens {
        Opens(
            push: { [weak self] target in self?.path.append(target) },
            sheet: { [weak self] target in self?.over = target },
            replace: { [weak self] target in
                guard let self else { return }
                if !self.path.isEmpty {
                    self.path[self.path.count - 1] = target
                } else if self.root != nil {
                    self.root = target
                } else {
                    host?.replace(with: target)
                }
            }
        )
    }
}

private struct ModalParentStateKey: EnvironmentKey {
    static let defaultValue: ModalRouteState? = nil
}

private extension EnvironmentValues {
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

/// Shared modal presentation host for `SheetView` and inline `FullScreenCoverView`.
/// Owns modal `path`, nested `.sheet` presentation, `\.opens` routing, theme
/// environment, and `AppHost.visited` lifecycle registration.
struct ModalPresentation<Content: View>: View {
    let host: AppHost?
    let site: HybridSite?
    let views: Screens
    let theme: Theme
    @Environment(\.modalParentState) private var parentState
    @StateObject private var state: ModalRouteState
    @ViewBuilder let content: (ModalRouteState, Binding<[Route]>) -> Content

    init(
        root: Route? = nil,
        host: AppHost?,
        site: HybridSite?,
        views: Screens,
        theme: Theme,
        @ViewBuilder content: @escaping (ModalRouteState, Binding<[Route]>) -> Content
    ) {
        self.host = host
        self.site = site
        self.views = views
        self.theme = theme
        _state = StateObject(wrappedValue: ModalRouteState(root: root))
        self.content = content
    }

    var body: some View {
        content(state, $state.path)
            .tint(theme.tint)
            .environment(\.theme, theme)
            .environment(\.opens, state.opens(host: host))
            .environment(\.modalParentState, state)
            #if DEBUG
            .developmentTrouble(host)
            #endif
            .sheet(isPresented: Binding(get: { state.over != nil }, set: { if !$0 { state.over = nil } })) {
                // Erased, because the view is inside itself.
                if let over = state.over {
                    AnyView(
                        SheetView(route: over, host: host, site: site, views: views, theme: theme)
                            .environment(\.modalParentState, state)
                    )
                }
            }
            .onAppear { state.attach(to: host, parent: parentState) }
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

@MainActor
final class CoverRouteTracker: ObservableObject {
    private(set) var route: Route?
    private var openedRoute: Route?
    var id: ObjectIdentifier { ObjectIdentifier(self) }

    func appear(route target: Route, on host: AppHost) {
        let shouldOpen = openedRoute != target
        route = target
        openedRoute = target
        host.visited([target], in: id, opening: shouldOpen)
    }

    func change(to target: Route, on host: AppHost) {
        guard route != target else { return }
        route = nil
        host.visited([], in: id, opening: false)
        route = target
        openedRoute = target
        host.visited([target], in: id, opening: true)
    }

    func disappear(from host: AppHost) {
        guard route != nil else { return }
        route = nil
        host.visited([], in: id)
    }
}

struct CoverRouteHost: View {
    let route: Route
    @ObservedObject var host: AppHost
    let theme: Theme
    var close: String? = nil
    var onClose: (@MainActor () -> Void)? = nil
    @StateObject private var tracker = CoverRouteTracker()

    var body: some View {
        SheetView(route: route, host: host, site: host.site, views: host.views, theme: theme, close: close, onClose: onClose)
            .id(route)
            .onAppear { tracker.appear(route: route, on: host) }
            .onChange(of: route) { _, next in tracker.change(to: next, on: host) }
            .onDisappear { tracker.disappear(from: host) }
    }
}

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
        ModalPresentation(host: host, site: host.site, views: host.views, theme: theme) { _, path in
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
