import SwiftUI

// A button: a label and an action for this screen, or the screen it opens. One
// that holds items opens them as a menu.
struct ButtonNodeView: View {
    let node: Node
    let context: RenderContext
    private var theme: Theme { context.theme }
    @Environment(\.opens) private var opens

    @Environment(\.listRow) private var listRow
    private var role: ButtonRole? { node.prop("role") == "destructive" ? .destructive : nil }

    @ViewBuilder var body: some View {
        let items = node.children.isEmpty ? [] : node.keyed.filter { $0.node.kind == "item" }
        if items.isEmpty {
            Button(role: role) {
                if !ItemNodeView.open(node, opens: opens, host: context.host) {
                    context.host.perform(node.action, args: node.args, on: context.route)
                }
            } label: { label(image: node.prop("image")) }
                .disabled(context.idle && !ItemNodeView.opensScreen(node))
        } else {
            let menuContext = context.plain
            Menu {
                ForEach(items) { NodeBodyView(node: $0.node, context: menuContext) }
            } label: { menuLabel }
        }
    }

    // A menu is as wide as its label. One that is a list's row opens from
    // anywhere on the row, as a button that is one does, where a tap and
    // VoiceOver land; in a bar or a stack it keeps its own size.
    @ViewBuilder private var menuLabel: some View {
        #if os(iOS)
        if listRow {
            label(image: node.prop("image")).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        } else {
            label(image: node.prop("image"))
        }
        #else
        label(image: node.prop("image"))
        #endif
    }

    private func label(image: String) -> some View {
        Group {
            if image.isEmpty {
                Text(verbatim: node.text)
            } else {
                Label(node.text, systemImage: Icons.symbol(image))
            }
        }
        .fontDesign(theme.ui)
    }
}

private struct ListRowKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True for a button a list draws as a row of its own.
    var listRow: Bool {
        get { self[ListRowKey.self] }
        set { self[ListRowKey.self] = newValue }
    }
}

// One line of a menu, ticked when it is the selected one. With `replace`
// it puts that screen in the first one's place, with `sheet` it brings
// it up as a sheet, with `link` it opens it over this one, and
// otherwise it is an action.
struct ItemNodeView: View {
    let node: Node
    let context: RenderContext
    private var route: Route { context.route }
    private var host: AppHost { context.host }
    private var theme: Theme { context.theme }
    @Environment(\.opens) private var opens

    private var role: ButtonRole? { node.prop("role") == "destructive" ? .destructive : nil }

    @MainActor
    static func replace(_ target: Route, opens: Opens, host: AppHost) {
        if let replace = opens.replace, opens.canReplace?() ?? true {
            host.ready(target) { replace(target) }
        } else {
            host.replace(with: target)
        }
    }

    static func opensScreen(_ node: Node) -> Bool {
        ["replace", "sheet", "link"].contains { !node.prop($0).isEmpty }
    }

    /// Opens the screen a button or an item names, the way it names it.
    /// False when it names none, and is an action.
    @MainActor
    static func open(_ node: Node, opens: Opens, host: AppHost) -> Bool {
        if !node.prop("replace").isEmpty {
            replace(Route(node.prop("replace"), node.params), opens: opens, host: host)
        } else if !node.prop("sheet").isEmpty {
            let target = Route(node.prop("sheet"), node.params)
            if let sheet = opens.sheet { sheet(target) } else { host.sheet = target }
        } else if !node.prop("link").isEmpty {
            let target = Route(node.prop("link"), node.params)
            if let push = opens.push { push(target) } else { host.path.append(target) }
        } else {
            return false
        }
        return true
    }

    var body: some View {
        Button(role: role) {
            if !Self.open(node, opens: opens, host: host) {
                host.perform(node.action, args: node.args, on: route)
            }
        } label: {
            let image = node.prop("selected") == "true" ? "checkmark" : node.prop("image")
            Group {
                if image.isEmpty {
                    Text(verbatim: node.text)
                } else {
                    Label(node.text, systemImage: Icons.symbol(image))
                }
            }
            .fontDesign(theme.ui)
        }
    }
}

// A box to type in. What is typed is the host's to keep, by screen, so
// it is still there after a redraw or a trip back and forth.
struct FieldNodeView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    let renderTheme: RenderTheme
    private var theme: Theme { renderTheme.theme }

    var body: some View {
        let name = node.prop("name")
        let text = Binding(get: { host.typed[route]?[name] ?? node.text }, set: { host.typed[route, default: [:]][name] = $0 })
        let box = Group {
            if node.prop("multiline") == "true" {
                TextField(node.prop("label"), text: text, axis: .vertical).lineLimit(1...5)
            } else {
                TextField(node.prop("label"), text: text)
            }
        }
        .accessibilityIdentifier(name)
        Group {
            if let fill = theme.fill {
                // Flat, with a hairline: the theme's own box.
                box.textFieldStyle(.plain)
                    .fontDesign(theme.reading)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(fill, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline ?? .clear))
            } else {
                box.textFieldStyle(.roundedBorder)
            }
        }
    }
}

// The list goes on at the server. Coming into view fetches the next page.
struct MoreNodeView: View {
    struct PageTarget: Equatable, Sendable {
        let key: String
        let query: String

        nonisolated init(key: String, query: String) {
            self.key = key
            self.query = query
        }
    }

    struct Trigger: Equatable, Sendable {
        var visible = false
        var lastRequested: PageTarget?

        nonisolated init(visible: Bool = false, lastRequested: PageTarget? = nil) {
            self.visible = visible
            self.lastRequested = lastRequested
        }

        nonisolated mutating func appear(_ target: PageTarget, state: AppHost.Paging?) -> Bool {
            let wasVisible = visible
            visible = true
            switch state {
            case nil:
                guard !wasVisible || target != lastRequested else { return false }
                lastRequested = target
                return true
            case .loading:
                lastRequested = target
                return false
            case .failed:
                return false
            }
        }

        nonisolated mutating func disappear() {
            visible = false
            lastRequested = nil
        }

        nonisolated mutating func update(_ target: PageTarget, state: AppHost.Paging?) -> Bool {
            guard visible, state == nil, target != lastRequested else { return false }
            lastRequested = target
            return true
        }
    }

    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    let renderTheme: RenderTheme
    @State private var trigger = Trigger()
    private var theme: Theme { renderTheme.theme }

    private var target: PageTarget { PageTarget(key: node.id, query: node.prop("query")) }

    @ViewBuilder var body: some View {
        let currentTarget = target
        let currentState = host.paging[currentTarget.key]
        if currentState == .failed {
            Button("Could not load more. Tap to retry") { host.loadMore(currentTarget.key, query: currentTarget.query) }
                .font(.footnote)
                .fontDesign(theme.ui)
                .accessibilityIdentifier("more-failed")
        } else {
            HStack {
                Spacer()
                ProgressView().tint(theme.muted)
                Spacer()
            }
            .accessibilityIdentifier("more")
            .onAppear {
                if trigger.appear(currentTarget, state: host.paging[currentTarget.key]) {
                    host.loadMore(currentTarget.key, query: currentTarget.query)
                }
            }
            .onDisappear {
                trigger.disappear()
            }
            // A page that added nothing visible leaves the spinner in view with a
            // new query; ask for the next page in place instead of recreating the view.
            .onChange(of: currentTarget) { _, nextTarget in
                if trigger.update(nextTarget, state: host.paging[nextTarget.key]) {
                    host.loadMore(nextTarget.key, query: nextTarget.query)
                }
            }
            .onChange(of: currentState) { _, _ in
                if trigger.update(currentTarget, state: host.paging[currentTarget.key]) {
                    host.loadMore(currentTarget.key, query: currentTarget.query)
                }
            }
        }
    }
}
