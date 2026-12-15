import SwiftUI

// The screen itself, or its navigation: content, with a title and bar
// buttons when it names them, and a bar pinned under it when it has one.
struct PageNodeView: View {
    let node: Node
    let context: RenderContext
    private var theme: Theme { context.theme }

    #if os(iOS)
    private static let leadingEdge = ToolbarItemPlacement.topBarLeading
    #else
    private static let leadingEdge = ToolbarItemPlacement.navigation
    #endif

    nonisolated static let chromeKinds: Set<String> = [
        "toolbar", "bottom", "search-bar", "safe-area-bar", "content-toolbar", "toolbar-overflow-menu",
    ]

    @ViewBuilder var body: some View {
        let content = node.keyed.filter { !Self.chromeKinds.contains($0.node.kind) }
        let controls = node.children(of: "toolbar").flatMap(\.children)
        let leading = Node.keyed(controls.filter { $0.prop("position") == "leading" })
        let trailing = Node.keyed(controls.filter { $0.prop("position") != "leading" })
        let contentToolbarItems = Node.keyed(node.children(of: "content-toolbar").flatMap(\.children))
        let overflowMenuItems = Node.keyed(node.children(of: "toolbar-overflow-menu").flatMap(\.children))
        let under = node.children(of: "bottom").flatMap(\.children)
        let safeAreaBars = node.children(of: "safe-area-bar").filter { !$0.children.isEmpty }
        let searchBar = node.children(of: "search-bar").last
        let page = Group {
            if content.allSatisfy({ Self.isFullBleed($0.node) }) {
                // A pushed screen is drawn on the system's background, black in
                // the dark. A list paints the page itself; a scroll does not.
                each(content).background { theme.page?.ignoresSafeArea() }
            } else {
                VStack(alignment: .leading, spacing: 8) { each(content) }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background { theme.page?.ignoresSafeArea() }
            }
        }
        .modifier(Titled(title: node.kind == "navigation" ? node.prop("title") : nil, large: context.first))
        .toolbar {
            ToolbarItemGroup(placement: Self.leadingEdge) { each(leading) }
            ToolbarItemGroup(placement: .primaryAction) { each(trailing) }
        }
        .modifier(ContentToolbarModifier(items: contentToolbarItems, context: context))
        .modifier(ToolbarOverflowMenuModifier(items: overflowMenuItems, context: context))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !under.isEmpty {
                BottomBarView(under: under, host: context.host, context: context)
            }
        }
        .modifier(SafeAreaBarsModifier(bars: safeAreaBars, context: context))
        // `.searchable` has no off switch in SwiftUI, so attach it only when the
        // page carries a `search-bar` node (page-level `with` modifiers belong on
        // the surrounding `navigation` node, not on `search-bar`).
        if let searchBar {
            page.modifier(SearchableBar(node: searchBar, route: context.route, host: context.host))
        } else {
            page
        }
    }

    private func each(_ items: [Node.Keyed]) -> some View {
        ForEach(items) { NodeBodyView(node: $0.node, context: context) }
    }

    nonisolated static func fullBleed(_ kind: String) -> Bool {
        switch kind {
        case "list", "navigation", "swift", "web", "scroll", "split", "split-navigation", "form", "empty": true
        default: false
        }
    }

    nonisolated static func isFullBleed(_ node: Node) -> Bool {
        if node.kind == "inspector" {
            return InspectorView.shouldUnwrapChildren(InspectorView.mainChildren(of: node))
        }
        return fullBleed(node.kind)
    }
}

private struct BottomBarView: View {
    let under: [Node]
    @ObservedObject var host: AppHost
    let context: RenderContext
    private var theme: Theme { context.theme }

    var body: some View {
        let fields = under.filter { $0.kind == "field" }
        let blank = !fields.isEmpty && fields.allSatisfy {
            (host.typed[context.route]?[$0.prop("name")] ?? $0.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let childContext = context.withIdle(blank)
        // A field that grows tells no baseline, so the bar lines up bottoms. A
        // button as far in from the bottom as the field's words sits on their
        // last line, and not under them. A button is given its room first and
        // the field takes what is left: at the largest text the field took it
        // all, and "Send" was broken into "Sen" and "d".
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(KeyedIndices(nodes: under)) {
                let one = under[$0.index]
                NodeBodyView(node: one, context: childContext)
                    .padding(.vertical, fields.isEmpty || one.kind == "field" ? 0 : 8)
                    .layoutPriority(one.kind == "button" ? 1 : 0)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(theme.page.map(AnyShapeStyle.init) ?? AnyShapeStyle(.bar))
        .overlay(alignment: .top) { theme.hairline.frame(height: 1) }
    }
}

/// A navigation title: large on the first screen, inline on pushed ones. A
/// screen with no navigation of its own keeps whatever its Swift view sets.
private struct Titled: ViewModifier {
    let title: String?
    let large: Bool

    func body(content: Content) -> some View {
        if let title {
            content
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(large ? .large : .inline)
                #endif
        } else {
            content
        }
    }
}

/// A search field in the navigation bar. Typing updates `host.typed` live,
/// submitting performs `node.action`, and clearing an active query performs
/// `node.action` with an empty value.
struct SearchableBar: ViewModifier {
    struct Submission: Equatable, Sendable {
        var submitted = false
        var route: Route?

        nonisolated init(submitted: Bool = false, route: Route? = nil) {
            self.submitted = submitted
            self.route = route
        }

        nonisolated mutating func sync(route current: Route) {
            if route != current {
                route = current
                submitted = false
            }
        }

        nonisolated mutating func sync(text currentText: String, on current: Route) {
            sync(route: current)
            if currentText.isEmpty { submitted = false }
        }

        nonisolated mutating func submit(text: String, action: String, on current: Route) -> Bool {
            sync(route: current)
            guard !action.isEmpty else { return false }
            submitted = !text.isEmpty
            return true
        }

        nonisolated mutating func change(
            from previous: String,
            to next: String,
            committed: String,
            action: String,
            on current: Route
        ) -> Bool {
            sync(route: current)
            let perform = SearchableBar.shouldPerformOnClear(
                from: previous,
                to: next,
                committed: committed,
                submitted: submitted,
                action: action
            )
            if next.isEmpty { submitted = false }
            return perform
        }
    }

    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var submission = Submission()

    nonisolated static func prompt(_ raw: String) -> String {
        raw.isEmpty ? "Search" : raw
    }

    nonisolated static func shouldPerformOnClear(
        from previous: String,
        to next: String,
        committed: String,
        submitted: Bool = false,
        action: String
    ) -> Bool {
        next.isEmpty && !previous.isEmpty && !action.isEmpty && (submitted || !committed.isEmpty)
    }

    private var name: String { node.prop("name") }
    private var currentText: String { host.typed[route]?[name] ?? node.prop("value") }

    private var text: Binding<String> {
        Binding(
            get: { currentText },
            set: { next in
                let previous = currentText
                host.typed[route, default: [:]][name] = next
                if submission.change(from: previous, to: next, committed: node.prop("value"), action: node.action, on: route) {
                    host.perform(node.action, args: node.args, values: name.isEmpty ? [:] : [name: ""], on: route)
                }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .searchable(text: text, prompt: Text(Self.prompt(node.text)))
            .onSubmit(of: .search) {
                if submission.submit(text: currentText, action: node.action, on: route) {
                    host.perform(node.action, args: node.args, values: name.isEmpty ? [:] : [name: currentText], on: route)
                }
            }
            .onChange(of: route) { _, nextRoute in
                submission.sync(route: nextRoute)
            }
            .onChange(of: currentText) { _, nextText in
                submission.sync(text: nextText, on: route)
            }
    }
}
