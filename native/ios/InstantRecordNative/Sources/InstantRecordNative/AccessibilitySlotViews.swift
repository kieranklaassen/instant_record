import SwiftUI

/// Separates visual content from `accessibility-content` slot nodes for
/// `accessibility_children` and `accessibility_representation`.
struct AccessibilitySlotSplit: Equatable, Sendable {
    let main: [Node]
    let slots: [Node]

    nonisolated var hasSlot: Bool { !slots.isEmpty }

    nonisolated static func split(_ node: Node) -> AccessibilitySlotSplit {
        var main: [Node] = []
        var slots: [Node] = []
        main.reserveCapacity(node.children.count)
        for child in node.children {
            if child.kind == "accessibility-content" {
                slots.append(child)
            } else {
                main.append(child)
            }
        }
        return AccessibilitySlotSplit(main: main, slots: slots)
    }
}

/// Renders an `accessibility-children` container with SwiftUI's `.accessibilityChildren`.
struct AccessibilityChildrenView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost

    var body: some View {
        let split = AccessibilitySlotSplit.split(node)
        if split.hasSlot {
            ContainerChildrenView(nodes: split.main, route: route, host: host)
                .accessibilityChildren {
                    ForEach(Node.keyed(split.slots)) { NodeView(node: $0.node, route: route, host: host) }
                }
        } else {
            ContainerChildrenView(nodes: split.main, route: route, host: host)
        }
    }
}

/// Renders an `accessibility-representation` container with SwiftUI's `.accessibilityRepresentation`.
struct AccessibilityRepresentationView: View {
    let node: Node
    let route: Route
    @ObservedObject var host: AppHost

    var body: some View {
        let split = AccessibilitySlotSplit.split(node)
        if split.hasSlot {
            ContainerChildrenView(nodes: split.main, route: route, host: host)
                .accessibilityRepresentation {
                    ForEach(Node.keyed(split.slots)) { NodeView(node: $0.node, route: route, host: host) }
                }
        } else {
            ContainerChildrenView(nodes: split.main, route: route, host: host)
        }
    }
}
