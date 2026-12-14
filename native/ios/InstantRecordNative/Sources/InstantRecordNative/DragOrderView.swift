import SwiftUI

/// Elements outside a list that a finger puts in another order. Ruby hears
/// the ids as they are, once, when the finger leaves.
struct DragOrder: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost
    @State private var order: [String] = []
    @State private var held: String?
    @State private var way = CGSize.zero
    @State private var start = CGPoint.zero
    @State private var frames: [String: CGRect] = [:]
    @Namespace private var space
    @State private var asked = 0
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.layoutDirection) private var direction

    private var rightToLeft: Bool { across && direction == .rightToLeft }
    private var given: [String] { node.keyed.map(\.key) }
    private var shown: [String] { order.isEmpty || Set(order) != Set(given) ? given : order }
    private var across: Bool { node.prop("axis") == "horizontal" }

    var body: some View {
        let items = Dictionary(node.keyed.map { ($0.key, $0.node) }) { first, _ in first }
        let layout = across ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        layout {
            ForEach(shown, id: \.self) { id in
                if let item = items[id] { one(item, id) }
            }
        }
        .coordinateSpace(.named(space))
        .onChange(of: given) { _, now in
            guard let one = held, now.contains(one) else {
                held = nil
                way = .zero
                order = []
                return
            }
            order = Self.kept(order, of: now)
        }
    }

    /// The order under the finger, of what there is now.
    static func kept(_ order: [String], of given: [String]) -> [String] {
        order.filter(given.contains) + given.filter { !order.contains($0) }
    }

    private func one(_ item: Node, _ id: String) -> some View {
        let space = space
        return NodeView(node: item, route: route, host: host)
            .offset(held == id ? offset(id) : .zero)
            .scaleEffect(held == id && !reduced ? 1.03 : 1)
            .shadow(color: .black.opacity(held == id ? 0.2 : 0), radius: 8, y: 4)
            // Outside the offset, which is worked out from it: inside, each
            // would move the other without end.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { frames[id] = $0 }
            .zIndex(held == id ? 1 : 0)
            .sensoryFeedback(.selection, trigger: held == id ? shown : [])
            .modifier(Holding(moved: { moved(id, $0) }, ended: { ended(id, $0) }))
            .accessibilityAction(named: across ? "Move left" : "Move up") { step(id, rightToLeft ? 1 : -1) }
            .accessibilityAction(named: across ? "Move right" : "Move down") { step(id, rightToLeft ? -1 : 1) }
    }

    // Under the finger, wherever the layout has since put it.
    private func offset(_ id: String) -> CGSize {
        let now = frames[id].map { CGPoint(x: $0.midX, y: $0.midY) } ?? start
        // Frames and fingers are not mirrored right to left, and an offset is.
        let x = start.x + way.width - now.x
        return across ? CGSize(width: rightToLeft ? -x : x, height: 0) : CGSize(width: 0, height: start.y + way.height - now.y)
    }

    private func moved(_ id: String, _ to: CGSize) {
        if held == nil {
            start = frames[id].map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero
            held = id
            order = shown
        }
        guard held == id else { return }
        way = to
        let sign = rightToLeft ? -1.0 : 1
        let next = Self.order(order, moving: id, to: across ? sign * (start.x + to.width) : start.y + to.height, middles: frames.mapValues { across ? sign * $0.midX : $0.midY })
        if next != order { withAnimation(reduced ? nil : .snappy) { order = next } }
    }

    /// The order with one element where its middle now is among the others'.
    static func order(_ order: [String], moving id: String, to place: Double, middles: [String: Double]) -> [String] {
        var others = order.filter { $0 != id }
        // An element's own slot is left out: the others' middles say where it fits.
        let at = others.firstIndex { place < (middles[$0] ?? .infinity) } ?? others.count
        others.insert(id, at: at)
        return others
    }

    private func ended(_ id: String, _ kept: Bool) {
        guard held == id else { return }
        withAnimation(reduced ? nil : .snappy) {
            held = nil
            way = .zero
            if !kept { order = [] }
        }
        if kept { tell() }
    }

    private func step(_ id: String, _ by: Int) {
        var now = shown
        guard let at = now.firstIndex(of: id), now.indices.contains(at + by) else { return }
        now.swapAt(at, at + by)
        order = now
        tell()
    }

    private func tell() {
        guard order != given, Set(order) == Set(given) else { return }
        host.perform(node.action, args: node.args.merging(["order": order.joined(separator: ",")]) { _, new in new }, on: route)
        // Ruby's order is the one that counts, also when it said no.
        asked += 1
        let mine = asked
        host.afterwards { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if held == nil, mine == asked { withAnimation(reduced ? nil : .default) { order = [] } } } }
    }
}

private struct Holding: ViewModifier {
    let moved: (CGSize) -> Void
    let ended: (Bool) -> Void
    @GestureState private var holding = false
    @State private var going = false

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *) {
            content.gesture(HeldDrag(moved: moved, ended: ended))
        } else {
            sequenced(content)
        }
        #else
        sequenced(content)
        #endif
    }

    private func sequenced(_ content: Content) -> some View {
        content
            .gesture(LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
                .updating($holding) { now, holding, _ in if case .second(true, _) = now { holding = true } }
                .onChanged { now in
                    guard case .second(true, let drag) = now else { return }
                    going = true
                    moved(drag?.translation ?? .zero)
                }
                .onEnded { _ in
                    if going { ended(true) }
                    going = false
                })
            .onChange(of: holding) { _, now in
                guard !now else { return }
                DispatchQueue.main.async {
                    if going { ended(false) }
                    going = false
                }
            }
    }
}

#if os(iOS)
/// Held, and then moved, which leaves a finger that does not wait to what scrolls.
@available(iOS 18, *)
private struct HeldDrag: UIGestureRecognizerRepresentable {
    let moved: (CGSize) -> Void
    let ended: (Bool) -> Void

    final class Coordinator: NSObject { var from = CGPoint.zero }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.3
        return press
    }

    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        let at = press.location(in: press.view?.window)
        switch press.state {
        case .began:
            context.coordinator.from = at
            moved(.zero)
        case .changed: moved(CGSize(width: at.x - context.coordinator.from.x, height: at.y - context.coordinator.from.y))
        case .ended: ended(true)
        case .cancelled, .failed: ended(false)
        default: break
        }
    }
}
#endif
