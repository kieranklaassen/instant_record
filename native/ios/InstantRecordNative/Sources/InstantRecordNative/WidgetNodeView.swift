import Charts
import SwiftUI
import WidgetKit

/// Draws a widget from its snapshot, with the elements WidgetKit allows. One
/// that needs a finger, a file from the web or the app's own Swift draws
/// nothing.
struct WidgetNodeView: View {
    let node: Node
    var size = WidgetSize.small
    /// The app's URL scheme, for a row's link.
    var scheme = ""
    @Environment(\.theme) private var theme

    /// The modifiers a widget can have. Those for gestures, controls, lists
    /// and motion mean nothing here, and glass is not drawn.
    static let modifiers: Set<String> = [
        "font", "weight", "design", "bold", "italic", "underline", "strike", "lines", "align", "tracking", "case", "monospaced", "line-height", "scale", "truncate",
        "padding", "padding-x", "padding-y", "padding-top", "padding-bottom", "width", "height", "max-width", "fill", "fill-width", "fill-height", "fixed", "ratio", "offset-x", "offset-y", "priority", "z", "alignment-guide",
        "color", "background", "tint", "corner", "border", "shadow", "opacity", "clip", "container-shape", "saturation", "contrast", "brightness", "grayscale", "hue", "invert", "blend", "gradient",
        "rotate", "zoom", "transform", "projection", "hidden", "label", "value", "input-labels", "custom-content", "heading", "decorative", "redacted", "private", "rendering", "number", "scheme",
    ]

    var body: some View {
        let with = Modified.parse(node.prop("with")).filter { Self.modifiers.contains($0.name) }
        if with.isEmpty { drawn } else { drawn.modifier(Modified(list: with) { _ in }) }
    }

    @ViewBuilder private var drawn: some View {
        switch node.kind {
        // One line or a whole widget: what it holds decides.
        case "screen", "navigation", "section", "list":
            if size == .accessoryInline { children } else { VStack(alignment: .leading, spacing: 4) { children } }
        case "row": row
        case "stack":
            if node.prop("axis") == "horizontal" { HStack(alignment: .center, spacing: 6) { children } } else { VStack(alignment: .leading, spacing: 3) { children } }
        case "spacer": Spacer(minLength: 0)
        case "text": Lines(words: Text(node.text).modifier(Said(node: node)), lines: Int(node.prop("lines")))
        case "date": date
        case "image": Image(systemName: Icons.symbol(node.text)).modifier(Said(node: node)).accessibilityHidden(Icons.spoken(node.text).isEmpty).accessibilityLabel(Icons.spoken(node.text))
        case "label": Label(node.text, systemImage: Icons.symbol(node.prop("image")))
        case "labeled": LabeledContent(node.text) { Text(node.prop("value")) }
        case "gauge": gauge
        case "progress": progress
        case "divider": Divider()
        case "grid":
            let item = GridItem(.adaptive(minimum: Self.gridMinimumWidth(node.prop("width"))), spacing: 6)
            if node.prop("axis") == "horizontal" {
                LazyHGrid(rows: [item], spacing: 6) { children }
            } else {
                LazyVGrid(columns: [item], spacing: 6) { children }
            }
        case "layers": ZStack(alignment: node.prop("align") == "bottom" ? .bottom : node.prop("align") == "top" ? .top : .center) { children }
        case "fit": ViewThatFits(in: Fit.axes(node.prop("axis"))) { children }
        case "card", "group": VStack(alignment: .leading, spacing: 4) { children }.padding(8).background(.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        case "shape": shape.frame(width: side("width"), height: side("height"))
        case "gradient": WidgetColors(colors: node.prop("colors"), style: node.prop("style"), theme: theme).frame(height: side("height"))
        case "mesh": mesh.frame(height: side("height"))
        case "chart": chart
        case "countdown": countdown
        case "countup": if let from = Moment.date(node.prop("value")) { Text(min(from, .now), style: .timer).monospacedDigit() }
        case "table": table
        case "avatar": avatar
        default: EmptyView()
        }
    }

    private var children: some View {
        ForEach(node.keyed) { WidgetNodeView(node: $0.node, size: size, scheme: scheme) }
    }

    // iOS lets a link inside a widget be tapped in the larger sizes only.
    @ViewBuilder private var row: some View {
        let content = VStack(alignment: .leading, spacing: 2) { ForEach(node.keyed.filter { $0.node.kind != "swipe" }) { WidgetNodeView(node: $0.node, size: size, scheme: scheme) } }
        if [.medium, .large, .extraLarge].contains(size), let url = DeepLink.url(Route(node.prop("link"), node.params), scheme: scheme) {
            Link(destination: url) { content }
        } else {
            content
        }
    }

    // As of when it is drawn, so the day is always said with the time.
    @ViewBuilder private var date: some View {
        if let date = Moment.date(node.text) {
            Text(date, format: size == .accessoryCircular ? .dateTime.hour().minute() : .dateTime.month(.abbreviated).day().hour().minute())
                .modifier(Said(node: node)).lineLimit(1).minimumScaleFactor(0.6)
        } else {
            Text(node.text).modifier(Said(node: node))
        }
    }

    @ViewBuilder private var countdown: some View {
        if let end = Moment.date(node.prop("value")) {
            // A clock of hundreds of hours says nothing.
            if end.timeIntervalSinceNow > 24 * 3600 {
                Text(end, style: .relative)
            } else {
                Text(timerInterval: Date.now...max(end, .now), countsDown: true).monospacedDigit()
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !node.text.isEmpty { Text(node.text).lineLimit(1) }
            GeometryReader { room in
                Capsule().fill(.tint.opacity(0.2)).overlay(alignment: .leading) {
                    Capsule().fill(.tint).frame(width: Self.progressFillWidth(containerWidth: room.size.width, portion: portion))
                }
            }
            .frame(height: 6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.text)
        .accessibilityValue(Text(portion, format: .percent.precision(.fractionLength(0))))
    }

    @ViewBuilder private var gauge: some View {
        if [.accessoryCircular, .accessoryRectangular, .accessoryInline].contains(size) {
            Gauge(value: portion) { Text(node.text) } currentValueLabel: { Text(node.prop("value")) }
                .gaugeStyle(.accessoryCircularCapacity)
        } else {
            ZStack {
                Circle().stroke(.tint.opacity(0.2), lineWidth: 10)
                Circle().trim(from: 0, to: portion).stroke(.tint, style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(-90))
                Text(node.text).font(.headline).lineLimit(1).minimumScaleFactor(0.5).padding(16)
            }
            .padding(6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(node.text)
        }
    }

    private var chart: some View {
        let points = ChartPoint.points(from: node, limit: 200)
        let descriptor = ChartAccessibilityDescriptor(node: node, points: points)
        let style = node.prop("style")
        let pie = style == "pie"
        let series = points.contains { !$0.series.isEmpty }
        let chart = Chart(points) { point in
            let x = PlottableValue.value("", point.label), y = PlottableValue.value("", point.value)
            switch style {
            case "line": LineMark(x: x, y: y, series: .value("", point.series))
            case "area": AreaMark(x: x, y: y, series: .value("", point.series)).opacity(0.6)
            case "point": PointMark(x: x, y: y)
            case "pie": SectorMark(angle: .value("", max(0, point.value)), innerRadius: .ratio(0.5)).foregroundStyle(by: .value("", point.label))
            default: if series { BarMark(x: x, y: y).foregroundStyle(by: .value("", point.series)) } else { BarMark(x: x, y: y) }
            }
        }
        .chartXAxis(size == .small ? .hidden : .automatic)
        .chartYAxis(size == .small ? .hidden : .automatic)
        .chartLegend(position: .trailing)
        .chartLegend((pie && size != .small) || (series && !pie) ? .visible : .hidden)
        .accessibilityChartDescriptor(descriptor)
        return Group {
            if node.prop("height") == "fill" { chart.frame(maxWidth: .infinity, maxHeight: .infinity) } else { chart.frame(height: side("height") ?? 60) }
        }
    }

    private var table: some View {
        let columns = node.children(of: "table-column")
        let lines = node.children(of: "line")
        let rows: [[Node]] = columns.isEmpty
            ? lines.map(\.children)
            : [columns] + lines.map(\.children)
        let showHeaderDivider = columns.isEmpty ? node.prop("head") == "true" : !lines.isEmpty
        return Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 3) {
            ForEach(Array(rows.enumerated()), id: \.offset) { n, cells in
                GridRow {
                    if !columns.isEmpty, n == 0 {
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, column in
                            Text(column.text).fontWeight(.semibold)
                        }
                    } else {
                        ForEach(Node.keyed(cells)) { WidgetNodeView(node: $0.node, size: size, scheme: scheme) }
                    }
                }
                if n == 0, showHeaderDivider { Divider() }
            }
        }
    }

    // A widget loads nothing from the web, so a person is their initials.
    private var avatar: some View {
        let side = side("width") ?? 40
        let initials = node.text.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
        return Text(initials).font(.system(size: max(1, side * 0.4), weight: .semibold)).foregroundStyle(.tint).frame(width: side, height: side)
            .background(.tint.opacity(0.18), in: Circle())
            .accessibilityLabel(node.text)
    }

    @ViewBuilder private var shape: some View {
        let fill = WidgetColors.color(node.prop("color"), theme: theme)
        switch node.prop("style") {
        case "circle": Circle().fill(fill)
        case "capsule": Capsule().fill(fill)
        case "ellipse": Ellipse().fill(fill)
        case "rounded": RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill)
        case "container": ContainerRelativeShape().fill(fill)
        case "concentric":
            if #available(iOS 26, macOS 26, *) {
                ConcentricRectangle().fill(fill)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill)
            }
        default: Rectangle().fill(fill)
        }
    }

    @ViewBuilder private var mesh: some View {
        if #available(iOS 18, macOS 15, *),
           let spec = MeshSpec.parse(
               columns: node.prop("columns"),
               rows: node.prop("rows"),
               palette: WidgetColors.palette(node.prop("colors"), theme: theme),
               smooth: node.prop("smooth"),
               fallback: theme.tint
           ) {
            MeshGradient(width: spec.columns, height: spec.rows, points: spec.points, colors: spec.colors, smoothsColors: spec.smooth)
        } else {
            WidgetColors(colors: node.prop("colors"), theme: theme)
        }
    }

    nonisolated static let minGridWidth: Double = 16
    nonisolated static let maxDimension: Double = 1000

    nonisolated static func amount(_ raw: String) -> Double {
        guard !raw.isEmpty else { return 0 }
        if let value = Double(raw) {
            return value.isFinite ? value : 0
        }
        guard let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)), value.isFinite else {
            return 0
        }
        return value
    }

    nonisolated static func clampedSide(_ raw: String) -> CGFloat? {
        let value = amount(raw)
        guard value > 0 else { return nil }
        return CGFloat(min(value, maxDimension))
    }

    nonisolated static func gridMinimumWidth(_ raw: String) -> CGFloat {
        CGFloat(min(max(minGridWidth, amount(raw)), maxDimension))
    }

    nonisolated static func portion(value rawValue: String, total rawTotal: String) -> Double {
        let value = amount(rawValue)
        let parsedTotal = amount(rawTotal)
        let total = parsedTotal > 0 ? parsedTotal : 1
        let ratio = value / total
        guard !ratio.isNaN else { return 0 }
        return min(max(ratio, 0), 1)
    }

    nonisolated static func progressFillWidth(containerWidth: CGFloat, portion: Double) -> CGFloat {
        guard containerWidth.isFinite, containerWidth > 0, portion.isFinite else { return 0 }
        let clampedPortion = min(max(portion, 0), 1)
        let width = containerWidth * CGFloat(clampedPortion)
        return width.isFinite ? max(0, width) : 0
    }

    private func side(_ name: String) -> CGFloat? { Self.clampedSide(node.prop(name)) }
    private var portion: Double { Self.portion(value: node.prop("value"), total: node.prop("total")) }
}

/// The style and tone Ruby gave. Without one, what is around it decides:
/// a font or a colour set here would win over one from `styled`.
private struct Said: ViewModifier {
    let node: Node
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let named = Set(Modified.parse(node.prop("with")).map(\.name))
        let font = named.contains("font") ? nil : Modified.font(node.prop("style"))
        let tone: Color? = named.contains("color") ? nil : ["secondary": theme.muted, "accent": theme.tint][node.prop("tone")]
        if let font, let tone { content.font(font).foregroundStyle(tone) } else if let font { content.font(font) } else if let tone { content.foregroundStyle(tone) } else { content }
    }
}

/// Colours by name, one or several.
struct WidgetColors: View {
    let colors: String
    var style = ""
    let theme: Theme

    var body: some View {
        let colors = Self.palette(colors, theme: theme)
        switch style {
        case "radial": RadialGradient(colors: colors, center: .center, startRadius: 0, endRadius: 200)
        case "angular": AngularGradient(colors: colors, center: .center)
        default: LinearGradient(colors: colors.count == 1 ? colors + colors : colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    static func palette(_ raw: String, theme: Theme) -> [Color] {
        let parsed = raw.split(whereSeparator: \.isWhitespace).map { Self.color(String($0), theme: theme) }
        return parsed.isEmpty ? [theme.tint] : parsed
    }

    static func color(_ name: String, theme: Theme) -> Color {
        Modified.color(name, theme: theme) ?? (name == "fill" ? .gray.opacity(0.3) : theme.tint)
    }
}
