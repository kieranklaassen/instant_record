import Accessibility
import SwiftUI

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
