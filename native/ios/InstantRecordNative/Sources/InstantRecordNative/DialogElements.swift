import SwiftUI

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

struct Confirm: View {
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

struct Popover<Inside: View>: View {
    let label: String
    let image: String
    @ViewBuilder let inside: () -> Inside
    @State private var open = false
    var body: some View {
        Button { open = true } label: { if image.isEmpty { Text(label) } else { Label(label, systemImage: Icons.symbol(image)) } }
            .popover(isPresented: $open) { VStack(alignment: .leading, spacing: 10) { inside() }.padding().presentationCompactAdaptation(.popover) }
    }
}
