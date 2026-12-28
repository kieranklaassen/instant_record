import SwiftUI

/// Renders a list `Section`, separating any `section-actions` children out of
/// the body rows and attaching them through `.sectionActions` on iOS 18+ /
/// macOS 15+.
struct SectionNodeView: View {
    let node: Node
    let context: RenderContext

    nonisolated static func split(_ children: [Node]) -> (body: [Node], actionGroups: [Node]) {
        guard children.contains(where: { $0.kind == "section-actions" }) else {
            return (children, [])
        }
        var body: [Node] = []
        var actionGroups: [Node] = []
        body.reserveCapacity(children.count)
        for child in children {
            if child.kind == "section-actions" {
                if !child.children.isEmpty {
                    actionGroups.append(child)
                }
            } else {
                body.append(child)
            }
        }
        return (body, actionGroups)
    }

    var body: some View {
        let parts = Self.split(node.children)
        sectionBody(parts.body)
            .modifier(SectionActionsModifier(groups: parts.actionGroups, context: context.plain))
    }

    @ViewBuilder private func sectionBody(_ rows: [Node]) -> some View {
        if node.text.isEmpty {
            Section { ListChildrenView(nodes: rows, context: context.plain) }
        } else {
            Section(node.text) { ListChildrenView(nodes: rows, context: context.plain) }
        }
    }
}

private struct SectionActionsModifier: ViewModifier {
    let groups: [Node]
    let context: RenderContext

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.sectionActions {
                ForEach(Node.keyed(groups)) { group in
                    if group.node.props.isEmpty || (group.node.props["with"] ?? "").isEmpty {
                        ForEach(group.node.keyed) { NodeBodyView(node: $0.node, context: context) }
                    } else {
                        NodeBodyView(node: group.node, context: context)
                    }
                }
            }
        } else {
            content
        }
    }
}

/// Attaches `content-toolbar` children unconditionally on iOS 18.4+ using
/// `.contentToolbar(for: .tabViewSidebar)` so toggling between empty and
/// populated never changes structural view identity.
struct ContentToolbarModifier: ViewModifier {
    let items: [Node.Keyed]
    let context: RenderContext

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 18.4, *) {
            content.contentToolbar(for: .tabViewSidebar) {
                if !items.isEmpty {
                    ForEach(items) { NodeBodyView(node: $0.node, context: context) }
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Attaches `toolbar-overflow-menu` children on iOS 27+ as a toolbar's
/// `ToolbarOverflowMenu`. The toolbar is always there, so toggling between empty
/// and populated never changes structural view identity, and the menu only when
/// it has items: an empty one still puts a More button in the bar, which opens
/// nothing.
struct ToolbarOverflowMenuModifier: ViewModifier {
    let items: [Node.Keyed]
    let context: RenderContext

    @ViewBuilder func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27, *) {
            content.toolbar {
                if !items.isEmpty {
                    ToolbarOverflowMenu {
                        ForEach(items) { NodeBodyView(node: $0.node, context: context) }
                    }
                }
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
