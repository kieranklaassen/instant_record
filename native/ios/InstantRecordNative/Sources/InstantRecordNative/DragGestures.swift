import SwiftUI

/// Follows one finger. Let go beyond a threshold, it performs: a card has
/// left by then, and anything else springs back.
struct Dragged: ViewModifier {
    @MainActor
    final class Controller: ObservableObject {
        typealias Schedule = Reorder.Controller.Schedule

        struct Ticket: Equatable {
            let flight: Int
            let slot: Int
        }

        static let fallbackDelay: TimeInterval = 1.5

        @Published private(set) var way = CGSize.zero
        @Published private(set) var leaving = false
        // Which swipe it is leaving by, and whether Ruby has been told of it.
        private(set) var flight = 0
        private(set) var told = false

        private let schedule: Schedule
        private let active = CancellationSlot()
        private var awaitingAfterwardsSlot: Int?

        init(schedule: @escaping Schedule = Reorder.Controller.mainQueueSchedule) {
            self.schedule = schedule
        }

        deinit {
            active.cancel()
        }

        func move(to next: CGSize) {
            guard !leaving else { return }
            way = next
        }

        func rest(reducedMotion: Bool) {
            cancelFallback()
            flight += 1
            told = false
            withAnimation(reducedMotion ? nil : .spring(duration: 0.4, bounce: 0.25)) {
                way = .zero
                leaving = false
            }
        }

        func acceptReplacement() {
            cancel()
        }

        func beginLeave() -> Ticket {
            let slot = active.begin()
            awaitingAfterwardsSlot = nil
            flight += 1
            told = false
            return Ticket(flight: flight, slot: slot)
        }

        func setLeaving(to target: CGSize) {
            leaving = true
            way = target
        }

        func completeLeave(
            _ ticket: Ticket,
            after afterwards: (@escaping () -> Void) -> Void,
            reducedMotion: Bool
        ) {
            guard leaving, ticket.flight == flight, active.isCurrent(ticket.slot) else { return }
            told = true
            awaitingAfterwardsSlot = ticket.slot
            afterwards { [weak self] in
                guard let self,
                      self.awaitingAfterwardsSlot == ticket.slot,
                      self.active.isCurrent(ticket.slot) else { return }
                self.awaitingAfterwardsSlot = nil
                let stop = self.schedule(Self.fallbackDelay) { [weak self] in
                    guard let self, self.active.finish(ifGeneration: ticket.slot) else { return }
                    if self.leaving, ticket.flight == self.flight {
                        self.rest(reducedMotion: reducedMotion)
                    }
                }
                self.active.store(stop, for: ticket.slot)
            }
        }

        func cancel() {
            cancelFallback()
            flight += 1
            told = false
            leaving = false
            way = .zero
        }

        private func cancelFallback() {
            awaitingAfterwardsSlot = nil
            active.cancel()
        }
    }

    let node: Node
    let swipes: [Node]
    let drag: Node?
    let perform: (Node, [String: String]) -> Void
    let afterwards: (@escaping () -> Void) -> Void
    @StateObject private var controller = Controller()
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var rightToLeft: Bool { direction == .rightToLeft }

    /// Cards whose gestures carry the same `args` are told apart only once
    /// Ruby has been told.
    static func another(_ was: Node, _ now: Node, told: Bool) -> Bool {
        func args(_ node: Node) -> [[String: String]] { Touch.lines(node).map(\.args) }
        return args(was) != args(now) || (told && args(now).allSatisfy(\.isEmpty))
    }

    private var across: Bool { swipes.contains { ["leading", "trailing"].contains($0.prop("edge")) } || drag.map { $0.prop("axis") != "vertical" } ?? false }
    private var down: Bool { swipes.contains { ["top", "bottom"].contains($0.prop("edge")) } || drag.map { $0.prop("axis") != "horizontal" } ?? false }
    private var highPriority: Bool { (drag.map(Touch.isHighPriority) ?? false) || swipes.contains(where: Touch.isHighPriority) }

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(drag == nil && across && !reduced ? Double(controller.way.width) / 22 : 0))
            // `way` is the finger's, and an offset is mirrored right to left.
            .offset(reduced && controller.leaving ? .zero : CGSize(width: rightToLeft ? -controller.way.width : controller.way.width, height: controller.way.height))
            .opacity(controller.leaving ? 0 : 1)
            .onChange(of: node) { was, now in
                // Another card in the same place, and not a word changed on
                // the one that leaves.
                guard controller.leaving, Self.another(was, now, told: controller.told) else { return }
                controller.acceptReplacement()
            }
            .onDisappear { controller.cancel() }
            .modifier(Pan(across: across, down: down, highPriority: highPriority, moved: moved, ended: ended, cancelled: rest))
    }

    // It gives little towards an edge that it cannot leave by.
    private func moved(_ to: CGSize) {
        guard !controller.leaving else { return }
        func give(_ amount: Double, _ less: String, _ more: String) -> Double {
            let free = drag != nil || swipes.contains { $0.prop("edge") == (amount < 0 ? less : more) }
            return free ? amount : amount / 4
        }
        controller.move(to: CGSize(width: across ? give(to.width, rightToLeft ? "trailing" : "leading", rightToLeft ? "leading" : "trailing") : 0,
                                   height: down ? give(to.height, "top", "bottom") : 0))
    }

    private func rest() {
        controller.rest(reducedMotion: reduced)
    }

    private func ended(_ at: CGSize, _ thrown: CGSize) {
        guard !controller.leaving else { return }
        if let swipe = Touch.swipe(swipes, way: at, thrown: thrown, rightToLeft: rightToLeft) { return leave(swipe, at) }
        if let drag, let values = Touch.drag(drag, way: at, rightToLeft: rightToLeft) { perform(drag, values) }
        rest()
    }

    private func leave(_ swipe: Node, _ at: CGSize) {
        let edge = swipe.prop("edge")
        let far = 700.0
        let target = switch edge {
        case "leading": CGSize(width: rightToLeft ? far : -far, height: at.height)
        case "trailing": CGSize(width: rightToLeft ? -far : far, height: at.height)
        case "top": CGSize(width: at.width, height: -far)
        default: CGSize(width: at.width, height: far)
        }
        let ticket = controller.beginLeave()
        withAnimation(reduced ? nil : .easeOut(duration: 0.25)) {
            controller.setLeaving(to: target)
        } completion: {
            perform(swipe, ["edge": edge])
            // It is back when Ruby kept it.
            controller.completeLeave(ticket, after: afterwards, reducedMotion: reduced)
        }
    }
}

/// One finger, along the axes it may go. From iOS 18 a recognizer that does
/// not begin along another, so that what scrolls around it still scrolls.
private struct Pan: ViewModifier {
    let across: Bool
    let down: Bool
    let highPriority: Bool
    let moved: (CGSize) -> Void
    let ended: (CGSize, CGSize) -> Void
    let cancelled: () -> Void
    @GestureState private var held = false
    @State private var begun: Bool?

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($held) { _, held, _ in held = true }
            .onChanged { now in
                if begun == nil { begun = Touch.begins(speed: .zero, translation: CGPoint(x: now.translation.width, y: now.translation.height), across: across, down: down) }
                if begun == true { moved(now.translation) }
            }
            .onEnded { now in
                if begun == true { ended(now.translation, now.predictedEndTranslation) }
                begun = nil
            }
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18, *) {
            // SwiftUI only exposes `View.gesture(_ representable: some UIGestureRecognizerRepresentable)`
            // (no `highPriorityGesture` overload exists in the iOS SDK because
            // `UIGestureRecognizerRepresentable` does not conform to `Gesture`), and falling back to
            // `.highPriorityGesture(dragGesture)` would break axis-gated `ScrollView` handoff.
            // `AxisPan.Coordinator` enforces `highPriority` at the UIKit failure-requirement layer.
            content.gesture(AxisPan(across: across, down: down, highPriority: highPriority, moved: moved, ended: ended, cancelled: cancelled))
        } else {
            dragged(content)
        }
        #else
        dragged(content)
        #endif
    }

    private func dragged(_ content: Content) -> some View {
        content
            .gesture(dragGesture, isEnabled: !highPriority)
            .highPriorityGesture(dragGesture, isEnabled: highPriority)
            .onChange(of: held) { _, now in
                // Taken from it by what scrolls.
                guard !now else { return }
                DispatchQueue.main.async {
                    if begun == true { cancelled() }
                    begun = nil
                }
            }
    }
}

#if os(iOS)
@available(iOS 18, *)
struct AxisPan: UIGestureRecognizerRepresentable {
    let across: Bool
    let down: Bool
    let highPriority: Bool
    let moved: (CGSize) -> Void
    let ended: (CGSize, CGSize) -> Void
    let cancelled: () -> Void

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var across = false, down = false, highPriority = false

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            return Touch.begins(speed: pan.velocity(in: pan.view), translation: pan.translation(in: pan.view), across: across, down: down)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            let isScreenEdgePan = otherGestureRecognizer is UIScreenEdgePanGestureRecognizer
            let isPanOrSwipe = (otherGestureRecognizer is UIPanGestureRecognizer && !isScreenEdgePan) || otherGestureRecognizer is UISwipeGestureRecognizer
            let otherCoordinator = otherGestureRecognizer.delegate as? Coordinator
            let otherIsHighPriorityAxisPan = otherCoordinator?.highPriority ?? false
            let otherIsStrictDescendant: Bool
            if let mine = gestureRecognizer.view, let theirs = otherGestureRecognizer.view, mine !== theirs {
                otherIsStrictDescendant = theirs.isDescendant(of: mine)
            } else {
                otherIsStrictDescendant = false
            }
            return Touch.panPreempts(
                highPriority: highPriority,
                isPanOrSwipe: isPanOrSwipe,
                isScreenEdgePan: isScreenEdgePan,
                otherIsHighPriorityAxisPan: otherIsHighPriorityAxisPan,
                otherIsStrictDescendant: otherIsStrictDescendant
            )
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        context.coordinator.across = across
        context.coordinator.down = down
        context.coordinator.highPriority = highPriority
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        context.coordinator.across = across
        context.coordinator.down = down
        context.coordinator.highPriority = highPriority
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        // In the window, since the view itself moves with the finger.
        let at = pan.translation(in: pan.view?.window), speed = pan.velocity(in: pan.view?.window)
        let way = CGSize(width: at.x, height: at.y)
        switch pan.state {
        case .began, .changed: moved(way)
        case .ended: ended(way, CGSize(width: at.x + speed.x * 0.25, height: at.y + speed.y * 0.25))
        case .cancelled, .failed: cancelled()
        default: break
        }
    }
}
#endif
