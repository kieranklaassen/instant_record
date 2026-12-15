import SwiftUI

/// The elements that read or write a local.
struct LocalElementView: View {
    static let kinds: Set<String> = ["local-text", "carousel", "dots", "drag-order"]
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost

    private var name: String { node.prop("name") }

    var body: some View {
        switch node.kind {
        case "local-text": NodeView(node: node.as("text", saying: node.prop("before") + Self.said(node, host.local(name, on: route)) + node.prop("after")), route: route, host: host, styled: node.prop("with"))
        case "carousel": Carousel(node: node, route: route, host: host)
        case "dots": dots
        case "drag-order": DragOrder(node: node, route: route, host: host)
        default: EmptyView()
        }
    }

    nonisolated static func said(_ node: Node, _ value: String) -> String {
        switch node.prop("shows") {
        case "length": String(value.count)
        case "left": String((Int(node.prop("limit")) ?? 0) - value.count)
        default: value
        }
    }

    nonisolated static func dotsValue(page: Int, count: Int) -> String {
        let total = min(50, max(0, count))
        guard total > 0 else { return "0 of 0" }
        let current = min(max(page, 0), total - 1)
        return "\(current + 1) of \(total)"
    }

    private var count: Int { min(50, max(0, Int(node.prop("count")) ?? 0)) }
    private var page: Int { min(max(Int(host.local(name, on: route)) ?? 0, 0), max(count - 1, 0)) }
    private func go(_ to: Int) { if (0..<count).contains(to) { host.write(String(to), to: name, on: route) } }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { dot in
                Circle().fill(dot == page ? AnyShapeStyle(.tint) : AnyShapeStyle(.gray.opacity(0.35))).frame(width: 8, height: 8)
                    .contentShape(Rectangle().inset(by: -8)).onTapGesture { go(dot) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.text)
        .accessibilityValue(Self.dotsValue(page: page, count: count))
        .accessibilityAdjustableAction { go(page + ($0 == .increment ? 1 : -1)) }
    }
}

extension Node {
    /// The same element as another kind, with no styles: whoever asks has them.
    func `as`(_ kind: String, saying text: String) -> Node {
        Node(kind: kind, id: id, text: text, action: "", params: [:], args: [:], props: props.filter { $0.key != "with" }, children: [])
    }
}

/// Pages a finger swipes between. The page on show is a local.
struct Carousel: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost

    struct Place: Equatable, Sendable { let page: Int?, keys: [String] }

    nonisolated static func page(_ was: Place, _ now: Place) -> Int? {
        guard let page = now.page, page == was.page, was.keys.indices.contains(page), !now.keys.isEmpty else { return now.page }
        return now.keys.firstIndex(of: was.keys[page]) ?? min(page, now.keys.count - 1)
    }

    nonisolated static func peek(_ raw: String) -> CGFloat {
        Motion.number(raw).map { CGFloat(max(0, $0)) } ?? 0
    }

    nonisolated static func height(_ raw: String) -> CGFloat? {
        Motion.number(raw).flatMap { $0 > 0 ? CGFloat($0) : nil }
    }

    var body: some View {
        let pages = node.keyed
        let name = node.prop("name")
        let peek = Self.peek(node.prop("peek"))
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(pages) { NodeView(node: $0.node, route: route, host: host).containerRelativeFrame(.horizontal) }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, peek, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollPosition(id: Binding(
            get: { Int(host.local(name, on: route)).flatMap { pages.indices.contains($0) ? pages[$0].key : nil } },
            set: { key in if let page = pages.firstIndex(where: { $0.key == key }) { host.write(String(page), to: name, on: route, moving: false) } }))
        // The page on show stays when others come and go around it, unless
        // Ruby or a tap says otherwise at the same time.
        .onChange(of: Place(page: Int(host.local(name, on: route)), keys: pages.map(\.key))) { was, now in
            guard let page = Self.page(was, now), page != now.page else { return }
            host.write(String(page), to: name, on: route, moving: false)
        }
        .frame(height: Self.height(node.prop("height")))
    }
}
