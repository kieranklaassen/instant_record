import SwiftUI

/// Elements that bring a presentation, a gesture or a picker with them.
struct MoreElementView: View {
    static let kinds: Set<String> = ["secure", "editor", "search", "context", "confirm", "alert", "popover", "full-screen", "inspector", "inspector-content", "empty", "group", "labeled", "web-link", "layers",
                                     "shape", "gradient", "mesh", "canvas", "path", "clock", "table", "days", "paste", "reorder", "split", "split-navigation", "split-sidebar", "split-content", "split-detail", "fit", "controls", "form",
                                     "photo", "code", "audio", "rating", "avatar", "chip", "banner", "skeleton", "countdown", "signature", "copy", "glass", "edit", "rename", "outline", "outline-branch",
                                     "section-actions", "content-toolbar", "toolbar-overflow-menu", "safe-area-bar", "tab-sidebar-header", "tab-sidebar-footer", "tab-sidebar-bottom-bar", "tab-bottom-accessory", "tab-bar",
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
    private func amount(_ name: String) -> Double { Self.amount(node.prop(name)) }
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
        case "table": TableNodeView(node: node, route: route, host: host)
        case "days": Days(name: node.text, value: value, put: put)
        case "paste": PasteButton(payloadType: String.self) { words in DispatchQueue.main.async { put(words.joined(separator: "\n")) } }
        case "reorder": Reorder(node: node, route: route, host: host)
        case "split": Split { part("primary") } secondary: { part("secondary") }
        case "split-navigation": SplitNavigation(node: node, route: route, host: host)
        case "fit": ViewThatFits(in: Fit.axes(node.prop("axis"))) { children }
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
            Button { host.performClipboardWrite(node.prop("value")) } label: { Label(node.text, systemImage: "doc.on.doc") }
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
        case "section-actions", "content-toolbar", "toolbar-overflow-menu", "accessibility-content", "tab-bar": children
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

    nonisolated static func amount(_ raw: String) -> Double {
        guard !raw.isEmpty else { return 0 }
        return Motion.number(raw) ?? Motion.number(raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    nonisolated static func clampedRating(_ raw: String) -> Int {
        guard !raw.isEmpty else { return 0 }
        let parsed = Int(raw) ?? Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return min(5, max(0, parsed))
    }

    nonisolated static func adjustedRating(_ raw: String, increment: Bool) -> Int {
        min(5, max(1, clampedRating(raw) + (increment ? 1 : -1)))
    }

    nonisolated static func skeletonLines(_ raw: String) -> Int {
        Int(min(20, max(1, amount(raw))))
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

/// What `fit` holds its children against: the width, the height, or both.
enum Fit {
    static func axes(_ name: String) -> Axis.Set {
        switch name {
        case "horizontal": .horizontal
        case "vertical": .vertical
        default: [.horizontal, .vertical]
        }
    }
}
