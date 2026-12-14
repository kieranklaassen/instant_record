import AVKit
import Accessibility
import Charts
import MapKit
import SceneKit
import SwiftUI

/// The elements beyond lists and text: controls, pictures, charts, maps,
/// video and 3D. A control's value is kept as what is typed into a field is,
/// and reaches `perform` in `values` under its name. One with an `action`
/// performs it at once.
struct ElementView: View {
    static let kinds: Set<String> = ["toggle", "slider", "stepper", "picker", "dates", "colors", "progress", "gauge", "divider", "scroll", "grid",
                                     "disclosure", "label", "picture", "share", "chart", "map", "video", "model", "pages", "card"]
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @Environment(\.theme) private var theme
    @State private var foot = Foot()

    /// The row at the foot of a vertical `scroll` as its reader left it. A box,
    /// not state: it changes with every row scrolled past, and draws nothing.
    private final class Foot { var id: String? }

    var body: some View {
        switch node.kind {
        case "toggle": Toggle(node.text, isOn: Binding(get: { value == "true" }, set: { put($0 ? "true" : "false") }))
        case "slider": slider
        case "stepper":
            Stepper("\(node.text) \(value)", value: number, in: range, step: step)
        case "picker": picker
        case "dates":
            DatePicker(node.text, selection: Binding(get: { (timed ? Moment.date(value) : Day.date(value)) ?? Date() }, set: { put(timed ? $0.formatted(.iso8601) : Day.written($0)) }),
                       displayedComponents: timed ? [.date, .hourAndMinute] : .date)
        case "colors":
            ColorPicker(node.text, selection: Binding(get: { Color(hex: value) ?? .accentColor }, set: { put($0.hex) }), supportsOpacity: false)
        case "progress":
            if node.prop("value").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { ProgressView(node.text) } else { ProgressView(node.text, value: min(max(amount("value"), 0), total), total: total) }
        case "gauge":
            Gauge(value: min(max(amount("value"), 0), total), in: 0...total) { Text(node.text) } currentValueLabel: { Text(node.prop("value")) }
                .gaugeStyle(.accessoryCircularCapacity)
        // The theme's hairline, as its lists' separators and its bars have.
        case "divider": Divider().overlay { theme.hairline }
        case "scroll": scroll
        case "grid":
            let item = GridItem(.adaptive(minimum: max(40, amount("width"))), spacing: 12)
            if node.prop("axis") == "horizontal" {
                LazyHGrid(rows: [item], spacing: 12) { children }
            } else {
                LazyVGrid(columns: [item], spacing: 12) { children }
            }
        case "disclosure":
            if node.prop("name").isEmpty {
                DisclosureGroup(node.text) { children }
            } else {
                DisclosureGroup(node.text, isExpanded: Binding(get: { host.local(node.prop("name"), on: route) == "true" }, set: { host.write($0 ? "true" : "false", to: node.prop("name"), on: route) })) { children }
            }
        case "label": Label(node.text, systemImage: Icons.symbol(node.prop("image")))
        case "picture":
            let maxHeight = amount("height")
            AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { theme.fill ?? Color.gray.opacity(0.15) }
                .frame(maxHeight: maxHeight > 0 ? maxHeight : nil)
                .accessibilityLabel(node.prop("label"))
        case "share": if let url { ShareLink(node.text, item: url) }
        case "chart": chart
        case "map": map
        case "video": if let url { Film(url: url).frame(height: height(220)) }
        case "model": if let url { Model(url: url).frame(height: height(280)).accessibilityLabel(node.prop("label")) }
        case "pages": pages
        case "card":
            VStack(alignment: .leading, spacing: 8) { children }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surface ?? Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: theme.corner))
        default: EmptyView()
        }
    }

    private var children: some View {
        ForEach(node.keyed) { NodeView(node: $0.node, route: route, host: host) }
    }

    nonisolated static func scrollTarget(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var scroll: some View {
        let horizontal = node.prop("axis") == "horizontal"
        let target = Self.scrollTarget(node.prop("to"))
        return ScrollViewReader { proxy in
            ScrollView(horizontal ? .horizontal : .vertical) {
                if horizontal {
                    LazyHStack(spacing: 12) { scrollChildren }.scrollTargetLayout()
                } else {
                    // A margin at the ends too, so the last row is not flush against a bar.
                    LazyVStack(alignment: .leading, spacing: 12) { scrollChildren }.scrollTargetLayout().padding()
                }
            }
            // Rows that come in above the first, a page of older messages say,
            // leave the offset as it was and so carry the reader away. The row
            // that was at the foot goes back there.
            .scrollPosition(id: Binding(get: { foot.id }, set: { foot.id = $0 }), anchor: .bottom)
            .onChange(of: Self.firstRow(node)) { was, _ in
                guard !horizontal, let was, let id = foot.id, node.keyed.contains(where: { $0.id == was }) else { return }
                proxy.scrollTo(id, anchor: .bottom)
            }
            .onAppear {
                if let target { proxy.scrollTo(target) }
            }
            .onChange(of: target) { _, next in
                if let next { proxy.scrollTo(next) }
            }
        }
    }

    /// The first of a scroll's rows: a spinner above them is none.
    static func firstRow(_ node: Node) -> String? {
        node.keyed.first { $0.node.kind != "more" }?.id
    }

    private var scrollChildren: some View {
        ForEach(node.keyed) { item in
            NodeView(node: item.node, route: route, host: host)
                .id(item.id)
        }
    }

    private var value: String { host.held(node, on: route, usual: node.prop("value")) }

    private func put(_ value: String) {
        host.hold(value, node, on: route)
        if !node.action.isEmpty { host.perform(node.action, args: node.args, on: route) }
    }

    private func amount(_ name: String) -> Double {
        let number = Double(node.prop(name).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return number.isFinite ? number : 0
    }

    private func height(_ usual: Double) -> Double { amount("height") > 0 ? amount("height") : usual }
    private var timed: Bool { node.prop("time") == "true" }
    private var total: Double { amount("total") > 0 ? amount("total") : 1 }
    private var step: Double { amount("step") > 0 ? amount("step") : 1 }
    // A range that ends before it starts would stop the app.
    private var range: ClosedRange<Double> { amount("min")...max(amount("max"), amount("min")) }
    private var number: Binding<Double> {
        Binding(
            get: {
                let parsed = Double(value).flatMap { $0.isFinite ? $0 : nil } ?? range.lowerBound
                return min(max(parsed, range.lowerBound), range.upperBound)
            },
            set: { put(Self.written($0)) }
        )
    }
    private var url: URL? {
        URL.web(node.prop("url"), relativeTo: host.site?.server)
    }

    nonisolated static func written(_ number: Double) -> String { number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number) }

    // A slider says where it ended, and not every place on the way.
    private var slider: some View { SliderView(label: node.text, range: range, step: step, number: number) }

    private var options: [Node] { node.children(of: "option") }

    @ViewBuilder private var picker: some View {
        let chosen = Picker(node.text, selection: Binding(get: { value }, set: { put($0) })) {
            ForEach(Array(options.enumerated()), id: \.offset) { Text($1.text).tag($1.prop("value")) }
        }
        switch node.prop("style") {
        case "segmented": chosen.pickerStyle(.segmented)
        case "inline": chosen.pickerStyle(.inline)
        default: chosen.pickerStyle(.menu)
        }
    }

    // One series is drawn in the theme's tint, as a link is, not Charts' blue.
    @ViewBuilder private var chart: some View {
        let points = ChartPoint.points(from: node)
        let style = node.prop("style")
        let several = style == "pie" || points.contains { !$0.series.isEmpty }
        if several { plot(points, style: style, several: true) } else { plot(points, style: style, several: false).chartForegroundStyleScale(range: [theme.tint]) }
    }

    private func plot(_ points: [ChartPoint], style: String, several: Bool) -> some View {
        let descriptor = ChartAccessibilityDescriptor(node: node, points: points)
        return Chart(points) { point in
            switch style {
            case "line": LineMark(x: .value("", point.label), y: .value("", point.value)).foregroundStyle(by: .value("", point.series))
            case "area": AreaMark(x: .value("", point.label), y: .value("", point.value)).foregroundStyle(by: .value("", point.series))
            case "point": PointMark(x: .value("", point.label), y: .value("", point.value)).foregroundStyle(by: .value("", point.series))
            case "pie": SectorMark(angle: .value("", max(0, point.value)), innerRadius: .ratio(0.5)).foregroundStyle(by: .value("", point.label))
            default: BarMark(x: .value("", point.label), y: .value("", point.value)).foregroundStyle(by: .value("", point.series))
            }
        }
        .chartLegend(several ? .visible : .hidden)
        .accessibilityChartDescriptor(descriptor)
        .frame(height: height(220))
    }

    private var map: some View {
        let pins = node.children(of: "pin").enumerated().compactMap { n, pin -> (Int, String, CLLocationCoordinate2D)? in
            guard let latitude = Double(pin.prop("latitude")), let longitude = Double(pin.prop("longitude")) else { return nil }
            let place = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            return CLLocationCoordinate2DIsValid(place) ? (n, pin.text, place) : nil
        }
        return Map { ForEach(pins, id: \.0) { Marker($0.1, coordinate: $0.2) } }.frame(height: height(260))
    }

    @ViewBuilder private var pages: some View {
        #if os(iOS)
        TabView { children }.tabViewStyle(.page(indexDisplayMode: .always)).frame(height: height(240))
        #else
        ScrollView(.horizontal) { HStack { children } }.frame(height: height(240))
        #endif
    }
}

/// A day with no time, as the calendar on the wall has it.
enum Day {
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private let formatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter
        }()

        func date(_ text: String, zone: TimeZone) -> Date? {
            lock.withLock {
                if formatter.timeZone != zone { formatter.timeZone = zone }
                guard let parsed = formatter.date(from: text),
                      formatter.string(from: parsed) == text else { return nil }
                return parsed
            }
        }

        func written(_ date: Date, zone: TimeZone) -> String {
            lock.withLock {
                if formatter.timeZone != zone { formatter.timeZone = zone }
                return formatter.string(from: date)
            }
        }
    }

    private static let cache = Cache()

    static func date(_ text: String, zone: TimeZone = .current) -> Date? { cache.date(text, zone: zone) }
    static func written(_ date: Date, zone: TimeZone = .current) -> String { cache.written(date, zone: zone) }
}

private struct SliderView: View {
    let label: String
    let range: ClosedRange<Double>
    let step: Double
    @Binding var number: Double
    @State private var moving: Double?

    var body: some View {
        if range.upperBound > range.lowerBound {
            Slider(value: Binding(get: { moving ?? number }, set: { moving = $0 }), in: range, step: step) { Text(label) } onEditingChanged: { began in
                if !began, let end = moving {
                    moving = nil
                    number = end
                }
            }
        }
    }
}

private struct Film: View {
    let url: URL
    @State private var player: AVPlayer?
    var body: some View {
        VideoPlayer(player: player)
            .onAppear { if player == nil { player = AVPlayer(url: url) } }
            .onChange(of: url) { _, next in
                player?.pause()
                player = AVPlayer(url: next)
            }
            .onDisappear { player?.pause() }
    }
}

/// A 3D model that a finger turns: a USDZ, fetched once.
struct Model: View {
    let url: URL
    @State private var scene: SCNScene?
    @State private var failed = false

    var body: some View {
        Group {
            if let scene {
                SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
            } else if failed {
                Label("The model could not be loaded", systemImage: "cube.transparent")
            } else {
                ProgressView()
            }
        }
        .task(id: url) {
            scene = nil
            failed = false
            do {
                scene = try await Self.load(from: url)
            } catch { failed = !Task.isCancelled }
        }
    }

    static func load(from url: URL, session: URLSession = .shared) async throws -> SCNScene {
        let (file, response) = try await session.download(from: url)
        var cleanup = file
        defer { try? FileManager.default.removeItem(at: cleanup) }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let named = file.deletingLastPathComponent()
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("usdz")
        try FileManager.default.moveItem(at: file, to: named)
        cleanup = named
        return try SCNScene(url: named)
    }
}

extension URL {
    /// Itself when it is the web's. A screen names no file of the phone's.
    var web: URL? {
        guard ["http", "https"].contains(scheme?.lowercased() ?? ""),
              let host, !host.isEmpty else { return nil }
        return self
    }

    /// Resolves a trimmed string (optionally against `base`) and accepts only http/https URLs.
    static func web(_ raw: String, relativeTo base: URL? = nil) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL.web
    }
}

extension Color {
    init?(hex: String) {
        guard let value = HybridConfig.hex(hex) else { return nil }
        self.init(Theme.Shade(light: value, dark: value))
    }

    var hex: String {
        let parts = resolve(in: EnvironmentValues())
        let byte = { (part: Float) in part.isNaN ? 0 : Int((min(max(part, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(parts.red), byte(parts.green), byte(parts.blue))
    }
}

struct ChartPoint: Identifiable, Equatable, Sendable {
    let id: Int
    let label: String
    let value: Double
    let series: String

    nonisolated static func points(from node: Node, limit: Int? = nil) -> [ChartPoint] {
        var result: [ChartPoint] = []
        if let limit {
            guard limit > 0 else { return [] }
            result.reserveCapacity(min(node.children.count, limit))
        }
        for child in node.children where child.kind == "point" {
            let trimmed = child.prop("value").trimmingCharacters(in: .whitespacesAndNewlines)
            let parsed = Motion.number(trimmed) ?? 0
            result.append(ChartPoint(id: result.count, label: child.text, value: parsed, series: child.prop("series")))
            if let limit, result.count >= limit { break }
        }
        return result
    }
}

struct ChartAccessibilityDescriptor: AXChartDescriptorRepresentable, Equatable, Sendable {
    let title: String
    let summary: String
    let xLabel: String
    let yLabel: String
    let style: String
    let points: [ChartPoint]

    nonisolated init(node: Node, points: [ChartPoint]) {
        self.title = node.prop("title").trimmingCharacters(in: .whitespacesAndNewlines)
        self.summary = node.prop("summary").trimmingCharacters(in: .whitespacesAndNewlines)
        self.xLabel = node.prop("x_label").trimmingCharacters(in: .whitespacesAndNewlines)
        self.yLabel = node.prop("y_label").trimmingCharacters(in: .whitespacesAndNewlines)
        self.style = node.prop("style").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.points = points
    }

    nonisolated var isContinuous: Bool {
        style == "line" || style == "area"
    }

    nonisolated var resolvedXLabel: String {
        xLabel.isEmpty ? "Category" : xLabel
    }

    nonisolated var resolvedYLabel: String {
        yLabel.isEmpty ? "Value" : yLabel
    }

    nonisolated func effectiveValue(_ raw: Double) -> Double {
        let finite = raw.isFinite ? raw : 0
        return style == "pie" ? max(0, finite) : finite
    }

    nonisolated var categoryOrder: [String] {
        var seen: Set<String> = []
        var order: [String] = []
        for point in points {
            if seen.insert(point.label).inserted {
                order.append(point.label)
            }
        }
        return order
    }

    nonisolated private var valueBounds: (min: Double, max: Double)? {
        guard let first = points.first else { return nil }
        var low = effectiveValue(first.value)
        var high = low
        for point in points.dropFirst() {
            let val = effectiveValue(point.value)
            if val < low { low = val }
            if val > high { high = val }
        }
        return (low, high)
    }

    nonisolated var valueRange: ClosedRange<Double> {
        Self.range(from: valueBounds)
    }

    nonisolated private static func range(from bounds: (min: Double, max: Double)?) -> ClosedRange<Double> {
        guard let bounds else { return 0...1 }
        return bounds.min < bounds.max ? bounds.min...bounds.max : bounds.min...(bounds.min + 1)
    }

    nonisolated var seriesGroups: [(name: String, points: [ChartPoint])] {
        let defaultName = title.isEmpty ? "Data" : title
        guard !points.isEmpty else {
            return [(name: defaultName, points: [])]
        }
        guard points.contains(where: { !$0.series.isEmpty }) else {
            return [(name: defaultName, points: points)]
        }
        var order: [String] = []
        var grouped: [String: [ChartPoint]] = [:]
        for point in points {
            let key = point.series
            if grouped[key] == nil {
                order.append(key)
            }
            grouped[key, default: []].append(point)
        }
        return order.map { key in
            (name: key.isEmpty ? "Series" : key, points: grouped[key] ?? [])
        }
    }

    nonisolated private func makeSummary(bounds: (min: Double, max: Double)?, seriesCount: Int) -> String {
        if !summary.isEmpty { return summary }
        guard let bounds else { return "Empty chart" }
        let countWord = points.count == 1 ? "point" : "points"
        let rangePart = bounds.min == bounds.max
            ? "value \(ElementView.written(bounds.min))"
            : "from \(ElementView.written(bounds.min)) to \(ElementView.written(bounds.max))"
        if seriesCount > 1 {
            return "\(seriesCount) series, \(points.count) \(countWord), \(rangePart)"
        }
        return "\(points.count) \(countWord), \(rangePart)"
    }

    private func buildParts() -> (
        title: String?,
        summary: String,
        xAxis: AXCategoricalDataAxisDescriptor,
        yAxis: AXNumericDataAxisDescriptor,
        series: [AXDataSeriesDescriptor]
    ) {
        let bounds = valueBounds
        let groups = seriesGroups
        let xAxis = AXCategoricalDataAxisDescriptor(
            title: resolvedXLabel,
            categoryOrder: categoryOrder
        )
        let yAxis = AXNumericDataAxisDescriptor(
            title: resolvedYLabel,
            range: Self.range(from: bounds),
            gridlinePositions: []
        ) { value in
            ElementView.written(value)
        }
        let seriesDescriptors = groups.map { group in
            let dataPoints = group.points.map { point in
                AXDataPoint(x: point.label, y: effectiveValue(point.value))
            }
            return AXDataSeriesDescriptor(
                name: group.name,
                isContinuous: isContinuous,
                dataPoints: dataPoints
            )
        }
        return (
            title: title.isEmpty ? nil : title,
            summary: makeSummary(bounds: bounds, seriesCount: groups.count),
            xAxis: xAxis,
            yAxis: yAxis,
            series: seriesDescriptors
        )
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        let parts = buildParts()
        return AXChartDescriptor(
            title: parts.title,
            summary: parts.summary,
            xAxis: parts.xAxis,
            yAxis: parts.yAxis,
            additionalAxes: [],
            series: parts.series
        )
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
        let parts = buildParts()
        descriptor.title = parts.title
        descriptor.summary = parts.summary
        descriptor.xAxis = parts.xAxis
        descriptor.yAxis = parts.yAxis
        descriptor.additionalAxes = []
        descriptor.series = parts.series
    }
}
