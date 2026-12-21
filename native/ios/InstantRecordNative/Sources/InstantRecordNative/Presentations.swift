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
    @State private var coverSession: UInt64 = 0
    @StateObject private var coverHolder = ModalRouteState()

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
        let presentedBinding = Binding(
            get: { presented },
            set: { setPresented($0) }
        )
        Group {
            #if os(iOS)
            trigger.fullScreenCover(isPresented: presentedBinding) { presentedCover }
            #else
            trigger.sheet(isPresented: presentedBinding) { presentedCover }
            #endif
        }
        .onChange(of: desired, initial: true) { _, next in
            if let next, presented != next { setPresented(next) }
        }
        .onChange(of: presented) { _, now in
            if !now { coverHolder.dismissOver(on: host) }
            if let key { host.write(now ? "true" : "false", to: key, on: route, moving: false) }
        }
    }

    private func setPresented(_ now: Bool) {
        if now {
            if !presented { coverSession &+= 1 }
        } else {
            coverHolder.dismissOver(on: host)
        }
        if presented != now {
            presented = now
        }
    }

    private var presentedCover: some View {
        coverContent
            .id(coverSession)
            .environment(\.modalParentState, coverHolder)
    }

    @ViewBuilder private var trigger: some View {
        let label = node.text
        let image = node.prop("image")
        if !label.isEmpty || !image.isEmpty {
            Button {
                setPresented(true)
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
        return { setPresented(false) }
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
