import CoreImage.CIFilterBuiltins
import PhotosUI
import SwiftUI

/// Elements that bring a presentation, a gesture or a picker with them.
struct MoreElementView: View {
    static let kinds: Set<String> = ["secure", "editor", "search", "context", "confirm", "alert", "popover", "full-screen", "inspector", "inspector-content", "empty", "group", "labeled", "web-link", "layers",
                                     "shape", "gradient", "mesh", "canvas", "path", "clock", "table", "days", "paste", "reorder", "split", "split-navigation", "split-sidebar", "split-content", "split-detail", "fit", "controls", "form",
                                     "photo", "code", "audio", "rating", "avatar", "chip", "banner", "skeleton", "countdown", "signature", "copy", "glass", "edit", "rename", "outline", "outline-branch",
                                     "section-actions", "content-toolbar", "toolbar-overflow-menu", "safe-area-bar", "tab-sidebar-header", "tab-sidebar-footer", "tab-sidebar-bottom-bar", "tab-bottom-accessory",
                                     "phase-animator", "keyframe-animator", "accessibility-children", "accessibility-representation", "accessibility-content"]
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @Environment(\.theme) private var theme
    @Environment(\.openURL) private var openURL

    private var value: String { host.held(node, on: route, usual: node.prop("value")) }
    private var text: Binding<String> { Binding(get: { host.typed[route]?[node.prop("name")] ?? node.prop("value") }, set: { host.typed[route, default: [:]][node.prop("name")] = $0 }) }
    private func put(_ value: String) {
        host.hold(value, node, on: route)
        if !node.action.isEmpty { act() }
    }
    private func act() { if !node.action.isEmpty { host.perform(node.action, args: node.args, on: route) } }
    private func amount(_ name: String) -> Double { Double(node.prop(name)).flatMap { $0.isFinite ? $0 : nil } ?? 0 }
    private var children: some View { ForEach(node.keyed) { NodeView(node: $0.node, route: route, host: host) } }
    private func named(_ kind: String) -> [Node.Keyed] { Node.keyed(node.children(of: kind).flatMap(\.children)) }
    private func part(_ kind: String) -> some View { ForEach(named(kind)) { NodeView(node: $0.node, route: route, host: host) } }
    private func color(_ text: String) -> Color { Modified.color(text, theme: theme) ?? theme.tint }

    var body: some View {
        switch node.kind {
        case "secure": SecureField(node.text, text: text).textFieldStyle(.roundedBorder).accessibilityIdentifier(node.prop("name"))
        case "editor": TextEditor(text: text).frame(minHeight: max(60, amount("height"))).accessibilityIdentifier(node.prop("name")).accessibilityLabel(node.text)
        case "search":
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(theme.muted).accessibilityHidden(true)
                TextField(node.text, text: text).onSubmit(act).submitLabel(.search).accessibilityIdentifier(node.prop("name"))
                if !text.wrappedValue.isEmpty { Button { text.wrappedValue = ""; act() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(theme.muted).accessibilityLabel("Clear") }
            }
            .padding(10)
            .background(theme.fill ?? .gray.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case "context": part("content").contextMenu { part("menu") }
        case "confirm": Confirm(node: node, route: route, host: host, act: act)
        case "alert": AlertButton(node: node, route: route, host: host, act: act)
        case "popover": Popover(label: node.text, image: node.prop("image")) { children }
        case "full-screen": FullScreenCoverView(node: node, route: route, host: host)
        case "inspector": InspectorView(node: node, route: route, host: host)
        case "inspector-content": inspectorPanel
        case "split-sidebar", "split-content", "split-detail": splitColumn
        case "empty":
            ContentUnavailableView { Label(node.text, systemImage: Icons.symbol(node.prop("image"))) } description: { Text(node.prop("note")) } actions: { children }
        case "group": GroupBox(node.text) { VStack(alignment: .leading, spacing: 8) { children }.frame(maxWidth: .infinity, alignment: .leading) }
        // In the theme's ink and muted ink, as the words of every other row.
        case "labeled": LabeledContent { if node.children.isEmpty { Text(node.prop("value")).foregroundStyle(theme.muted) } else { children } } label: { Text(node.text).foregroundStyle(theme.ink) }
        case "web-link": if let url = URL.web(node.prop("url")) { Link(node.text, destination: url) }
        case "layers": ZStack(alignment: Modified.alignment(node.prop("align"))) { children }
        case "shape": shape.frame(width: side("width"), height: side("height"))
        case "gradient": gradient.frame(height: side("height"))
        case "mesh": mesh.frame(height: side("height"))
        case "canvas": DrawingCanvas(node: node, theme: theme).frame(width: side("width"), height: side("height"))
        case "path": PathShapeView(node: node, theme: theme).frame(width: side("width"), height: side("height"))
        case "clock":
            TimelineView(.periodic(from: .now, by: 1)) { Text($0.date, style: .time).monospacedDigit() }
        case "countdown":
            if let end = Moment.date(node.prop("value")) {
                let now = Date.now
                Text(timerInterval: now...max(end, now), countsDown: true).monospacedDigit()
            }
        case "table": table
        case "days": Days(name: node.text, value: value, put: put)
        case "paste": PasteButton(payloadType: String.self) { words in DispatchQueue.main.async { put(words.joined(separator: "\n")) } }
        case "reorder": Reorder(node: node, route: route, host: host)
        case "split": Split { part("primary") } secondary: { part("secondary") }
        case "split-navigation": SplitNavigation(node: node, route: route, host: host)
        case "fit": ViewThatFits { children }
        case "controls": ControlGroup { children }
        case "form": Form { children }.formStyle(.grouped)
        case "photo": Photo(label: node.text, put: put)
        case "code": Code(text: node.text).frame(width: side("width") ?? 160, height: side("width") ?? 160).accessibilityLabel("Code")
        case "audio": AudioBar(node: node, host: host)
        case "rating":
            let stars = Self.clampedRating(value)
            HStack(spacing: 4) {
                ForEach(1..<6) { star in
                    Button { put(String(star)) } label: { Image(systemName: star <= stars ? "star.fill" : "star") }.buttonStyle(.plain)
                }
            }
            .foregroundStyle(.yellow)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(node.text.isEmpty ? "Rating" : node.text)
            .accessibilityValue("\(stars) of 5")
            .accessibilityAdjustableAction { way in put(String(Self.adjustedRating(value, increment: way == .increment))) }
        case "avatar": avatar
        case "chip":
            Button(action: act) { Text(node.text).font(.subheadline).padding(.horizontal, 12).padding(.vertical, 6) }
                .buttonStyle(.plain)
                .background(node.prop("selected") == "true" ? theme.tint : theme.fill ?? .gray.opacity(0.15), in: Capsule())
                .foregroundStyle(node.prop("selected") == "true" ? Color.white : theme.ink)
                .accessibilityAddTraits(node.prop("selected") == "true" ? .isSelected : [])
        case "banner":
            Label(node.text, systemImage: Icons.symbol(node.prop("image")))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(color(node.prop("color")).opacity(0.15), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        case "skeleton": VStack(alignment: .leading) { ForEach(0..<Self.skeletonLines(node.prop("lines")), id: \.self) { _ in Text("Loading this line of text") } }.redacted(reason: .placeholder)
        case "signature": Signature(put: put).frame(height: side("height") ?? 160)
        case "copy":
            Button { Task { _ = try? await host.capabilities?.call("clipboard.write", ["text": node.prop("value")]) } } label: { Label(node.text, systemImage: "doc.on.doc") }
        case "glass": glass
        case "edit":
            #if os(iOS)
            EditButton()
            #else
            EmptyView()
            #endif
        case "rename": RenameButton()
        case "outline":
            OutlineGroup(OutlineEntry.build(node.children), children: \.children) { entry in
                NodeView(node: entry.node, route: route, host: host)
            }
        case "outline-branch":
            if node.prop("image").isEmpty {
                Text(node.text)
            } else {
                Label(node.text, systemImage: Icons.symbol(node.prop("image")))
            }
        case "section-actions", "content-toolbar", "toolbar-overflow-menu", "accessibility-content": children
        case "phase-animator": PhaseAnimatorNodeView(node: node, route: route, host: host)
        case "keyframe-animator": KeyframeAnimatorNodeView(node: node, route: route, host: host)
        case "accessibility-children": AccessibilityChildrenView(node: node, route: route, host: host)
        case "accessibility-representation": AccessibilityRepresentationView(node: node, route: route, host: host)
        case "safe-area-bar": safeAreaBarContent
        case "tab-sidebar-header", "tab-sidebar-footer": verticalChromeContent
        case "tab-sidebar-bottom-bar", "tab-bottom-accessory": horizontalChromeContent
        default: EmptyView()
        }
    }

    // Glass that stands together is drawn together.
    @ViewBuilder private var glass: some View {
        if #available(iOS 26, macOS 26, *) { GlassEffectContainer { HStack(spacing: 12) { children } } } else { HStack(spacing: 12) { children } }
    }

    @ViewBuilder private var splitColumn: some View {
        if node.children.isEmpty {
            EmptyView()
        } else if SplitNavigation.shouldUnwrapColumnChildren(node.children), let only = node.children.first {
            NodeView(node: only, route: route, host: host)
        } else {
            VStack(alignment: .leading, spacing: 8) { children }
        }
    }

    @ViewBuilder private var inspectorPanel: some View {
        if node.children.isEmpty {
            EmptyView()
        } else if InspectorView.shouldUnwrapChildren(node.children), let only = node.children.first {
            NodeView(node: only, route: route, host: host)
        } else {
            VStack(alignment: .leading, spacing: 8) { children }
        }
    }

    @ViewBuilder private var safeAreaBarContent: some View {
        if node.children.isEmpty {
            EmptyView()
        } else if node.children.count == 1, let only = node.children.first {
            NodeView(node: only, route: route, host: host)
        } else if SafeAreaBarSpec.isHorizontalEdge(node.prop("edge")) {
            VStack(alignment: .center, spacing: 10) { children }
        } else {
            HStack(alignment: .center, spacing: 10) { children }
        }
    }

    @ViewBuilder private var verticalChromeContent: some View {
        if node.children.isEmpty {
            EmptyView()
        } else if node.children.count == 1, let only = node.children.first {
            NodeView(node: only, route: route, host: host)
        } else {
            VStack(alignment: .leading, spacing: 8) { children }
        }
    }

    @ViewBuilder private var horizontalChromeContent: some View {
        if node.children.isEmpty {
            EmptyView()
        } else if node.children.count == 1, let only = node.children.first {
            NodeView(node: only, route: route, host: host)
        } else {
            HStack(alignment: .center, spacing: 10) { children }
        }
    }

    private func side(_ name: String) -> CGFloat? { amount(name) > 0 ? amount(name) : nil }

    @ViewBuilder private var shape: some View {
        let fill = color(node.prop("color"))
        switch node.prop("style") {
        case "circle": Circle().fill(fill)
        case "capsule": Capsule().fill(fill)
        case "ellipse": Ellipse().fill(fill)
        case "rounded": RoundedRectangle(cornerRadius: 16, style: .continuous).fill(fill)
        case "container": ContainerRelativeShape().fill(fill)
        case "concentric":
            if #available(iOS 26, macOS 26, *) {
                ConcentricRectangle().fill(fill)
            } else {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(fill)
            }
        default: Rectangle().fill(fill)
        }
    }

    @ViewBuilder private var gradient: some View {
        let colors = Self.gradientColors(node.prop("colors"), theme: theme)
        switch node.prop("style") {
        case "radial": RadialGradient(colors: colors, center: .center, startRadius: 0, endRadius: 200)
        case "elliptical": EllipticalGradient(colors: colors)
        case "angular": AngularGradient(colors: colors, center: .center)
        default: LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    @ViewBuilder private var mesh: some View {
        let palette = Self.gradientColors(node.prop("colors"), theme: theme)
        if #available(iOS 18, macOS 15, *),
           let spec = MeshSpec.parse(
               columns: node.prop("columns"),
               rows: node.prop("rows"),
               palette: palette,
               smooth: node.prop("smooth"),
               fallback: theme.tint
           ) {
            MeshGradient(width: spec.columns, height: spec.rows, points: spec.points, colors: spec.colors, smoothsColors: spec.smooth)
        } else {
            LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var table: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
            ForEach(Array(node.children(of: "line").enumerated()), id: \.offset) { n, line in
                GridRow {
                    ForEach(Node.keyed(line.children)) { NodeView(node: $0.node, route: route, host: host).fontWeight(n == 0 && node.prop("head") == "true" ? .semibold : nil) }
                }
                if n == 0, node.prop("head") == "true" { Divider() }
            }
        }
    }

    private var avatar: some View {
        let size = side("width") ?? 40
        let initials = Self.initials(node.text)
        return AsyncImage(url: URL.web(node.prop("url"), relativeTo: host.site?.server)) { $0.resizable().scaledToFill() } placeholder: {
            // In the tint, as on its fill: not black here and blue in a link.
            Text(initials).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(theme.tint).frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.tint.opacity(0.18))
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        // A list starts a row's separator under its first words, here the
        // initials, whose width differs from row to row.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityLabel(node.text)
    }

    nonisolated static func initials(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first).map(String.init).joined()
    }

    nonisolated static func clampedRating(_ raw: String) -> Int {
        min(5, max(0, Int(raw) ?? 0))
    }

    nonisolated static func adjustedRating(_ raw: String, increment: Bool) -> Int {
        min(5, max(1, clampedRating(raw) + (increment ? 1 : -1)))
    }

    nonisolated static func skeletonLines(_ raw: String) -> Int {
        let parsed = Double(raw).flatMap { $0.isFinite ? $0 : nil } ?? 0
        return Int(min(20, max(1, parsed)))
    }

    static func gradientColors(_ raw: String, theme: Theme) -> [Color] {
        let parsed = raw.split(whereSeparator: \.isWhitespace).map { Modified.color(String($0), theme: theme) ?? theme.tint }
        return parsed.isEmpty ? [theme.tint] : parsed
    }
}

struct OutlineEntry: Identifiable, Equatable, Sendable {
    struct PathID: Hashable, Sendable {
        enum Key: Hashable, Sendable {
            case id(String)
            case position(Int)
        }

        struct Step: Hashable, Sendable {
            let key: Key
            let occurrence: Int
        }

        let steps: [Step]
    }

    let id: PathID
    let node: Node
    let children: [OutlineEntry]?

    nonisolated static func build(_ nodes: [Node], prefix: [PathID.Step] = []) -> [OutlineEntry] {
        var seen: [PathID.Key: Int] = [:]
        return nodes.enumerated().map { index, child in
            let key: PathID.Key = child.id.isEmpty ? .position(index) : .id(child.id)
            let occurrence = seen[key, default: 0]
            seen[key] = occurrence + 1
            let path = prefix + [PathID.Step(key: key, occurrence: occurrence)]
            let nested: [OutlineEntry]? = if child.kind == "outline-branch", !child.children.isEmpty {
                build(child.children, prefix: path)
            } else {
                nil
            }
            return OutlineEntry(id: PathID(steps: path), node: child, children: nested)
        }
    }
}

struct DialogSuppression: ViewModifier {
    let key: String
    let label: String
    let route: Route
    @ObservedObject var host: AppHost

    nonisolated static func key(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func label(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @MainActor
    static func isSuppressed(_ node: Node, on route: Route, host: AppHost) -> Bool {
        guard let key = Self.key(node.prop("suppress")) else { return false }
        return host.local(key, on: route) == "true"
    }

    @ViewBuilder func body(content: Content) -> some View {
        if let key = Self.key(key) {
            let suppressed = Binding<Bool>(
                get: { host.local(key, on: route) == "true" },
                set: { host.write($0 ? "true" : "false", to: key, on: route) }
            )
            if let custom = Self.label(label) {
                content.dialogSuppressionToggle(custom, isSuppressed: suppressed)
            } else {
                content.dialogSuppressionToggle(isSuppressed: suppressed)
            }
        } else {
            content
        }
    }
}

private struct Confirm: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    let act: () -> Void
    @State private var asking = false
    var body: some View {
        let role: ButtonRole? = node.prop("role") == "destructive" ? .destructive : nil
        Button(role: role) {
            if DialogSuppression.isSuppressed(node, on: route, host: host) {
                act()
            } else {
                asking = true
            }
        } label: { Text(node.text) }
            .confirmationDialog(node.prop("title"), isPresented: $asking, titleVisibility: .visible) {
                Button(node.prop("yes"), role: role, action: act)
            } message: { if !node.prop("note").isEmpty { Text(node.prop("note")) } }
            .modifier(DialogSuppression(key: node.prop("suppress"), label: node.prop("suppress_label"), route: route, host: host))
    }
}

struct AlertButton: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    let act: () -> Void
    @State private var asking = false

    nonisolated static func cancelLabel(_ raw: String) -> String {
        raw.isEmpty ? "Cancel" : raw
    }

    nonisolated static func role(_ raw: String) -> ButtonRole? {
        raw == "destructive" ? .destructive : nil
    }

    var body: some View {
        let buttonRole = Self.role(node.prop("role"))
        Button(role: buttonRole) {
            if DialogSuppression.isSuppressed(node, on: route, host: host) {
                act()
            } else {
                asking = true
            }
        } label: { Text(node.text) }
            .alert(node.prop("title"), isPresented: $asking) {
                Button(node.prop("yes"), role: buttonRole, action: act)
                Button(Self.cancelLabel(node.prop("cancel")), role: .cancel) {}
            } message: {
                if !node.prop("note").isEmpty { Text(node.prop("note")) }
            }
            .modifier(DialogSuppression(key: node.prop("suppress"), label: node.prop("suppress_label"), route: route, host: host))
    }
}

private struct SplitNavigationConsumesHostPathKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var splitNavigationConsumesHostPath: Bool {
        get { self[SplitNavigationConsumesHostPathKey.self] }
        set { self[SplitNavigationConsumesHostPathKey.self] = newValue }
    }
}

/// Tracks routes pushed inside a `SplitNavigation`'s detail stack and any
/// navigable sidebar/content destinations so `AppHost` opens, draws, and
/// cleans them up.
@MainActor
final class SplitTokens: ObservableObject {
    final class StackEntry {
        private(set) var routes: [Route] = []
        var id: ObjectIdentifier { ObjectIdentifier(self) }

        func record(_ routes: [Route], on host: AppHost, opening: Bool = true) {
            let previous = self.routes
            self.routes = routes
            guard opening else {
                host.visited(routes, in: id, opening: false)
                return
            }
            if routes.count == previous.count + 1, Array(routes.dropLast()) == previous, let pushed = routes.last {
                host.visited(routes, in: id, openingRoute: pushed.isScreen ? pushed : nil)
            } else if !routes.isEmpty,
                      routes.count == previous.count,
                      Array(routes.dropLast()) == Array(previous.dropLast()),
                      let replaced = routes.last,
                      replaced != previous.last {
                host.visited(routes, in: id, openingRoute: replaced.isScreen ? replaced : nil)
            } else {
                host.visited(routes, in: id, opening: false)
            }
        }

        func record(_ routes: [Route], on host: AppHost, openingRoute: Route?) {
            self.routes = routes
            host.visited(routes, in: id, openingRoute: openingRoute)
        }

        func clear(from host: AppHost) {
            host.visited([], in: id)
        }

        func restore(to host: AppHost) {
            if !routes.isEmpty {
                host.visited(routes, in: id, opening: false)
            }
        }
    }

    final class DestinationTracker {
        private var active: [(id: UUID, route: Route)] = []
        var id: ObjectIdentifier { ObjectIdentifier(self) }
        var routes: [Route] { active.map(\.route) }

        func enter(_ token: UUID, route: Route, on host: AppHost, opening: Bool = true) {
            if let existing = active.first(where: { $0.id == token }) {
                if existing.route != route { replace(token, with: route, on: host) }
                return
            }
            active.append((token, route))
            host.visited(routes, in: id, opening: opening)
        }

        func replace(_ token: UUID, with route: Route, on host: AppHost) {
            guard let index = active.firstIndex(where: { $0.id == token }) else {
                enter(token, route: route, on: host)
                return
            }
            guard active[index].route != route else { return }
            active.remove(at: index)
            host.visited(routes, in: id, opening: false)
            active.append((token, route))
            host.visited(routes, in: id)
        }

        func leave(_ token: UUID, on host: AppHost) {
            let before = active.count
            active.removeAll { $0.id == token }
            guard active.count != before else { return }
            host.visited(routes, in: id)
        }

        func clear(from host: AppHost) {
            host.visited([], in: id)
        }

        func reset(from host: AppHost) {
            active.removeAll()
            host.visited([], in: id)
        }

        func restore(to host: AppHost) {
            if !active.isEmpty {
                host.visited(routes, in: id, opening: false)
            }
        }
    }

    let detail = StackEntry()
    private var columns: [String: DestinationTracker] = [:]

    func tracker(for column: String) -> DestinationTracker {
        if let existing = columns[column] { return existing }
        let created = DestinationTracker()
        columns[column] = created
        return created
    }

    func clearColumn(_ column: String, from host: AppHost) {
        if let removed = columns.removeValue(forKey: column) {
            removed.reset(from: host)
        }
    }

    func clear(from host: AppHost) {
        detail.clear(from: host)
        for tracker in columns.values {
            tracker.clear(from: host)
        }
    }

    func restore(to host: AppHost) {
        detail.restore(to: host)
        for tracker in columns.values {
            tracker.restore(to: host)
        }
    }
}

struct SplitColumnDestination: View {
    let route: Route
    let host: AppHost
    let tracker: SplitTokens.DestinationTracker
    @State private var token = UUID()
    @State private var openedRoute: Route?

    var body: some View {
        PlaceView(route: route, host: host, site: host.site, views: host.views)
            .modifier(ZoomArrival(route: route))
            .onAppear {
                tracker.enter(token, route: route, on: host, opening: openedRoute != route)
                openedRoute = route
            }
            .onChange(of: route) { _, next in
                openedRoute = next
                tracker.replace(token, with: next, on: host)
            }
            .onDisappear { tracker.leave(token, on: host) }
    }
}

struct SplitNavigation: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var visibility: NavigationSplitViewVisibility
    @State private var compactColumn: NavigationSplitViewColumn
    @State private var detailPath: [Route] = []
    @StateObject private var tokens = SplitTokens()
    @Environment(\.opens) private var outerOpens
    @Environment(\.splitNavigationConsumesHostPath) private var consumesHostPath

    init(node: Node, route: Route, host: AppHost) {
        self.node = node
        self.route = route
        self.host = host
        let initial = Self.visibility(node.prop("visibility"))
        _visibility = State(initialValue: initial)
        _compactColumn = State(initialValue: initial == .detailOnly ? .detail : .sidebar)
    }

    nonisolated static func visibility(_ raw: String) -> NavigationSplitViewVisibility {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "all": .all
        case "double", "doubleColumn": .doubleColumn
        case "detail", "detailOnly": .detailOnly
        default: .automatic
        }
    }

    nonisolated static func hasContentColumn(_ node: Node) -> Bool {
        !node.children(of: "split-content").isEmpty
    }

    nonisolated static func isRoot(_ screen: Node?) -> Bool {
        guard let screen else { return false }
        let content = screen.children.filter { !PageNodeView.chromeKinds.contains($0.kind) }
        guard content.count == 1 else { return false }
        let first = content[0]
        if first.kind == "split-navigation" { return true }
        if first.kind == "navigation" {
            let inner = first.children.filter { !PageNodeView.chromeKinds.contains($0.kind) }
            return inner.count == 1 && inner[0].kind == "split-navigation"
        }
        return false
    }

    nonisolated static func shouldUnwrapColumnChildren(_ children: [Node]) -> Bool {
        children.count == 1 && PageNodeView.isFullBleed(children[0])
    }

    private var columnOpens: Opens {
        Opens(
            push: { target in
                compactColumn = .detail
                detailPath.append(target)
            },
            sheet: outerOpens.sheet ?? { host.sheet = $0 },
            replace: { target in
                if !detailPath.isEmpty {
                    guard detailPath[detailPath.count - 1] != target else { return }
                    compactColumn = .detail
                    detailPath[detailPath.count - 1] = target
                    tokens.detail.record(detailPath, on: host, openingRoute: target.isScreen ? target : nil)
                } else if let replace = outerOpens.replace, outerOpens.canReplace?() ?? true {
                    replace(target)
                }
            },
            canReplace: {
                !detailPath.isEmpty || (outerOpens.replace != nil && (outerOpens.canReplace?() ?? true))
            }
        )
    }

    var body: some View {
        let hasContent = Self.hasContentColumn(node)
        Group {
            if hasContent {
                NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
                    column("split-sidebar")
                } content: {
                    column("split-content")
                } detail: {
                    detailColumn
                }
            } else {
                NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
                    column("split-sidebar")
                } detail: {
                    detailColumn
                }
            }
        }
        .environment(\.opens, columnOpens)
        .onAppear { tokens.restore(to: host) }
        .onDisappear { tokens.clear(from: host) }
        .onChange(of: hasContent) { _, present in
            if !present { tokens.clearColumn("split-content", from: host) }
        }
        .onChange(of: detailPath) { _, now in
            tokens.detail.record(now, on: host)
        }
        .onChange(of: host.path, initial: true) { _, now in
            guard consumesHostPath, !now.isEmpty else { return }
            compactColumn = .detail
            detailPath = now
            tokens.detail.record(now, on: host, opening: false)
            host.path = []
        }
        .onChange(of: node.prop("visibility")) { _, next in
            let resolved = Self.visibility(next)
            visibility = resolved
            if resolved == .detailOnly { compactColumn = .detail }
        }
    }

    @ViewBuilder private func columnContent(_ kind: String) -> some View {
        let parts = node.children(of: kind)
        if parts.isEmpty {
            EmptyView()
        } else if parts.count == 1 {
            NodeView(node: parts[0], route: route, host: host)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Node.keyed(parts)) { NodeView(node: $0.node, route: route, host: host) }
            }
        }
    }

    private func column(_ kind: String) -> some View {
        columnContent(kind)
            .environment(\.splitNavigationConsumesHostPath, false)
            .navigationDestination(for: Route.self) {
                SplitColumnDestination(route: $0, host: host, tracker: tokens.tracker(for: kind))
            }
    }

    private var detailColumn: some View {
        NavigationStack(path: $detailPath) {
            columnContent("split-detail")
                .environment(\.splitNavigationConsumesHostPath, false)
                .navigationDestination(for: Route.self) {
                    PlaceView(route: $0, host: host, site: host.site, views: host.views)
                        .modifier(ZoomArrival(route: $0))
                }
        }
        .modifier(ZoomStack())
    }
}

struct MeshSpec: Equatable, Sendable {
    let columns: Int
    let rows: Int
    let points: [SIMD2<Float>]
    let colors: [Color]
    let smooth: Bool

    static let maxDimension = 16

    nonisolated static func parse(
        columns rawColumns: String,
        rows rawRows: String,
        palette base: [Color],
        smooth rawSmooth: String,
        fallback: Color = .accentColor
    ) -> MeshSpec? {
        guard let parsedColumns = Int(rawColumns.trimmingCharacters(in: .whitespacesAndNewlines)),
              let parsedRows = Int(rawRows.trimmingCharacters(in: .whitespacesAndNewlines)),
              parsedColumns >= 2, parsedRows >= 2 else {
            return nil
        }
        let cols = min(parsedColumns, maxDimension)
        let rows = min(parsedRows, maxDimension)
        let palette = base.isEmpty ? [fallback] : base
        let count = cols * rows
        let gridColors = (0..<count).map { palette[$0 % palette.count] }
        var points: [SIMD2<Float>] = []
        points.reserveCapacity(count)
        for row in 0..<rows {
            let y = Float(row) / Float(rows - 1)
            for col in 0..<cols {
                let x = Float(col) / Float(cols - 1)
                points.append(SIMD2<Float>(x, y))
            }
        }
        return MeshSpec(columns: cols, rows: rows, points: points, colors: gridColors, smooth: rawSmooth != "false")
    }
}

private struct Popover<Inside: View>: View {
    let label: String
    let image: String
    @ViewBuilder let inside: () -> Inside
    @State private var open = false
    var body: some View {
        Button { open = true } label: { if image.isEmpty { Text(label) } else { Label(label, systemImage: Icons.symbol(image)) } }
            .popover(isPresented: $open) { VStack(alignment: .leading, spacing: 10) { inside() }.padding().presentationCompactAdaptation(.popover) }
    }
}

/// Two panes where there is room for two: an iPad, a Mac, an open iPhone
/// Duo, whose fold they keep clear of. One over the other on a phone.
struct Split<Primary: View, Secondary: View>: View {
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        if #available(iOS 27.1, macOS 27.1, *) {
            ArrangementView { pane(primary) } secondary: { pane(secondary) }
        } else if width == .regular {
            HStack(spacing: 0) {
                pane(primary)
                Divider()
                pane(secondary)
            }
        } else {
            VStack(spacing: 0) {
                pane(primary)
                pane(secondary)
            }
        }
    }

    private func pane<Inside: View>(_ inside: () -> Inside) -> some View {
        VStack(alignment: .leading, spacing: 8) { inside() }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct Days: View {
    let name: String
    let value: String
    let put: (String) -> Void
    var body: some View {
        #if os(iOS)
        MultiDatePicker(name, selection: Binding(
            get: { Set(value.split(separator: ",").compactMap { Day.date(String($0)) }.map { Calendar.current.dateComponents([.calendar, .era, .year, .month, .day], from: $0) }) },
            set: { put($0.compactMap { Calendar.current.date(from: $0) }.sorted().map { Day.written($0) }.joined(separator: ",")) }))
        #else
        Text(value)
        #endif
    }
}

/// Rows that a finger puts in another order. Ruby hears the ids as they are.
struct Reorder: View {
    struct Pending: Equatable {
        var order: [String] = []
        var generation = 0

        func displayed(given: [String]) -> [String] {
            guard !order.isEmpty, order.count == given.count, order.sorted() == given.sorted() else { return given }
            return order
        }

        mutating func move(given: [String], from: IndexSet, to: Int) -> (order: [String], generation: Int) {
            var now = displayed(given: given)
            now.move(fromOffsets: from, toOffset: to)
            order = now
            generation += 1
            return (now, generation)
        }

        mutating func expire(_ mine: Int) {
            if mine == generation { order = [] }
        }

        mutating func sync() {
            generation += 1
            order = []
        }
    }

    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var pending = Pending()

    var body: some View {
        let rows = Dictionary(node.children.map { ($0.id, $0) }) { first, _ in first }
        let given = node.children.map(\.id)
        ForEach(pending.displayed(given: given), id: \.self) { id in
            if let row = rows[id] { NodeView(node: row, route: route, host: host) }
        }
        .onMove { from, to in
            let moved = pending.move(given: given, from: from, to: to)
            host.perform(node.action, args: node.args.merging(["order": moved.order.joined(separator: ",")]) { _, new in new }, on: route)
            // Ruby's order is the one that counts, also when it said no.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                pending.expire(moved.generation)
            }
        }
        .onChange(of: given) { pending.sync() }
    }
}

/// One photo, as a small JPEG in base64, which is what a value can hold. A
/// large file is sync_file's.
private struct Photo: View {
    let label: String
    let put: (String) -> Void
    @State private var chosen: PhotosPickerItem?
    var body: some View {
        PhotosPicker(selection: $chosen, matching: .images) { Label(label, systemImage: "photo.on.rectangle") }
            .onChange(of: chosen) { _, item in
                Task {
                    guard let data = try? await item?.loadTransferable(type: Data.self), let small = Picture.small(data) else { return }
                    put(small.base64EncodedString())
                }
            }
    }
}

enum Picture {
    /// At most `side` points a side.
    static func small(_ data: Data, side: CGFloat = 1024) -> Data? {
        guard side.isFinite, side > 0 else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(file) ? out as Data : nil
    }
}

struct Code: View {
    @MainActor private static let context = CIContext()
    let text: String
    var body: some View {
        if let image = Self.image(text) { Image(decorative: image, scale: 1).interpolation(.none).resizable().scaledToFit() }
    }

    @MainActor
    static func image(_ text: String) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        return filter.outputImage.flatMap { context.createCGImage($0, from: $0.extent) }
    }
}

struct AudioBar: View {
    struct Playback {
        enum Command: Sendable {
            case play(Capabilities, URL)
            case stop(Capabilities)
        }

        private(set) var playing = false
        private(set) var generation = 0

        @MainActor
        mutating func tap(url raw: String, server: URL?, capabilities: Capabilities?) -> (command: Command, generation: Int)? {
            generation += 1
            guard let capabilities else {
                playing = false
                return nil
            }
            if playing {
                playing = false
                return (.stop(capabilities), generation)
            }
            guard let url = URL.web(raw, relativeTo: server) else {
                playing = false
                return nil
            }
            playing = true
            return (.play(capabilities, url), generation)
        }

        mutating func finish(_ mine: Int, playing next: Bool) {
            if mine == generation { playing = next }
        }

        @MainActor
        static func run(_ command: Command) async -> Bool {
            switch command {
            case let .play(capabilities, url):
                do {
                    _ = try await capabilities.call("audio.play", ["url": url.absoluteString])
                    return true
                } catch {
                    return false
                }
            case let .stop(capabilities):
                _ = try? await capabilities.call("audio.stop", [:])
                return false
            }
        }
    }

    let node: Node
    let host: AppHost
    @State private var playback = Playback()

    var body: some View {
        Button {
            guard let step = playback.tap(url: node.prop("url"), server: host.site?.server, capabilities: host.capabilities) else { return }
            Task {
                let next = await Playback.run(step.command)
                playback.finish(step.generation, playing: next)
            }
        } label: { Label(node.text, systemImage: playback.playing ? "stop.circle.fill" : "play.circle.fill").font(.title3) }
    }
}

/// What a finger draws, as an SVG path.
struct Signature: View {
    struct Strokes: Equatable {
        var lines: [[CGPoint]] = []
        var drawing = false

        mutating func add(_ point: CGPoint) {
            guard point.x.isFinite, point.y.isFinite else { return }
            if !drawing || lines.isEmpty {
                lines.append([point])
                drawing = true
            } else {
                lines[lines.count - 1].append(point)
            }
        }

        mutating func end() {
            drawing = false
        }
    }

    let put: (String) -> Void
    @State private var strokes = Strokes()
    @GestureState private var activeDrag = false
    var body: some View {
        Canvas { context, _ in
            for line in strokes.lines {
                var path = Path()
                path.addLines(line)
                context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
        }
        .background(.gray.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .gesture(DragGesture(minimumDistance: 0)
            .updating($activeDrag) { _, state, _ in
                state = true
            }
            .onChanged { touch in
                strokes.add(touch.location)
            }
            .onEnded { _ in
                strokes.end()
                put(Self.svg(strokes.lines))
            })
        .onChange(of: activeDrag) { _, active in
            if !active { strokes.end() }
        }
        .accessibilityLabel("Signature")
    }

    nonisolated static func svg(_ lines: [[CGPoint]]) -> String {
        lines.compactMap { line in
            let finite = line.filter { $0.x.isFinite && $0.y.isFinite && abs($0.x) < 1e15 && abs($0.y) < 1e15 }
            guard !finite.isEmpty else { return nil }
            return finite.enumerated().map { "\($0 == 0 ? "M" : "L")\(Int($1.x)) \(Int($1.y))" }.joined(separator: " ")
        }.joined(separator: " ")
    }
}
