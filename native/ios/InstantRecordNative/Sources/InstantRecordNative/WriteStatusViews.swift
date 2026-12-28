import Foundation
import SwiftUI

/// `write_standing` in a Ruby screen: how a write stands, beside its record.
struct WriteStanding: View {
    let node: Node
    @ObservedObject var host: AppHost
    @Environment(\.theme) private var theme
    // What is being amended stays as it was, whatever the write does meanwhile.
    @State private var amending: Amending?

    private struct Amending: Identifiable {
        let id = UUID()
        let status: WriteStatus
        let fields: [String]
    }

    private var told: WriteStatus { WriteStatus(node.args) }

    nonisolated static func amendFields(_ prop: String, wrote: [String: String]) -> [String] {
        var seen: Set<String> = []
        return prop.split(whereSeparator: \.isWhitespace).map(String.init).filter { wrote[$0] != nil && seen.insert($0).inserted }
    }

    // The sheet hangs on the outside, which stands still as the write moves on.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let release = told.releaseAt, told.state == .held {
                let now = Date()
                if release > now {
                    TimelineView(.explicit([now, release])) { drawn(told.after($0.date)) }
                } else {
                    drawn(told.after(now))
                }
            } else {
                drawn(told)
            }
        }
        .sheet(item: $amending) { one in
            AmendSheet(status: one.status, fields: one.fields, theme: theme) { values, done in
                host.changeWrite(.amend, type: one.status.recordType, id: one.status.recordId, mutation: one.status.mutation, overrides: values, done: done)
            }
        }
    }

    @ViewBuilder private func drawn(_ status: WriteStatus) -> some View {
        if status.unsettled || status.state == .returned || (status.state == .settled && node.prop("settled") == "true") {
            let fields = Self.amendFields(node.prop("amend"), wrote: status.wrote)
            VStack(alignment: .leading, spacing: 4) {
                // Not a Label: a list's row sets a label's words in its own
                // column, to the right of the lines under them.
                HStack(spacing: 6) { Image(systemName: symbol(status.state)); Text(status.label) }
                    .accessibilityElement(children: .combine)
                    .foregroundStyle(status.state == .returned ? AnyShapeStyle(.red) : AnyShapeStyle(theme.muted))
                    .accessibilityIdentifier("write-\(status.state.rawValue)-\(status.recordId)")
                if status.state == .returned, !status.reason.isEmpty { Text(status.reason).foregroundStyle(theme.ink) }
                if status.state == .returned { wrote(status) }
                if status.state != .returned, status.returned > 0 { Text("An earlier change was not accepted.").foregroundStyle(theme.muted) }
                HStack(spacing: 12) {
                    if status.actions.contains("amend"), !fields.isEmpty { Button("Amend") { amending = Amending(status: status, fields: fields) } }
                    if status.actions.contains("retry") { Button("Retry") { change(.retry, status) } }
                    if status.actions.contains("let_go") {
                        Button(status.state == .held ? "Undo" : "Let go", role: status.state == .held ? nil : .destructive) { change(.letGo, status) }
                    }
                }
                // In a row, a borderless button takes its own tap and not the row's.
                .buttonStyle(.borderless)
            }
            .font(.caption)
            .fontDesign(theme.ui)
        }
    }

    @ViewBuilder private func wrote(_ status: WriteStatus) -> some View {
        ForEach(status.wrote.keys.sorted(), id: \.self) { name in
            Text("\(name): \(status.wrote[name] ?? "")").foregroundStyle(theme.muted).lineLimit(3)
        }
    }

    private func change(_ action: WriteAction, _ status: WriteStatus) {
        host.changeWrite(action, type: status.recordType, id: status.recordId, mutation: status.mutation)
    }

    private func symbol(_ state: WriteStatus.State) -> String {
        switch state {
        case .none, .settled: "checkmark.circle"
        case .held: "timer"
        case .waiting: "arrow.up.circle"
        case .returned: "exclamationmark.circle"
        }
    }
}

/// Owns in-flight amend submission state so late, duplicate, or post-teardown
/// callbacks cannot mutate state or dismiss the parent presentation.
@MainActor
final class AmendSheetController: ObservableObject {
    @Published private(set) var sending = false
    @Published private(set) var problem = ""

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var active = true
        private var generation: UInt64 = 0
        private var inFlightGeneration: UInt64?

        func activate() {
            lock.withLock {
                active = true
            }
        }

        func begin() -> UInt64? {
            lock.withLock {
                guard active, inFlightGeneration == nil else { return nil }
                generation &+= 1
                inFlightGeneration = generation
                return generation
            }
        }

        func isPending(generation token: UInt64) -> Bool {
            lock.withLock {
                active && inFlightGeneration == token
            }
        }

        func finish(generation token: UInt64) -> Bool {
            lock.withLock {
                guard active, inFlightGeneration == token else { return false }
                inFlightGeneration = nil
                return true
            }
        }

        func invalidate() {
            lock.withLock {
                active = false
                generation &+= 1
                inFlightGeneration = nil
            }
        }
    }

    private let gate = Gate()
    private var onDismiss: (@MainActor () -> Void)?

    deinit {
        gate.invalidate()
    }

    func activate() {
        gate.activate()
    }

    func invalidate() {
        gate.invalidate()
        if sending { sending = false }
        onDismiss = nil
    }

    @discardableResult
    func submit(
        _ payload: [String: String],
        send: ([String: String], @escaping @Sendable (String?) -> Void) -> Void,
        dismiss: @escaping @MainActor () -> Void
    ) -> Bool {
        guard !payload.isEmpty, let token = gate.begin() else { return false }
        if !problem.isEmpty { problem = "" }
        sending = true
        onDismiss = dismiss
        send(payload) { [weak self, gate] said in
            guard gate.isPending(generation: token) else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.complete(token: token, said: said)
                }
            } else {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.complete(token: token, said: said)
                    }
                }
            }
        }
        return true
    }

    private func complete(token: UInt64, said: String?) {
        guard gate.finish(generation: token) else { return }
        sending = false
        let dismiss = onDismiss
        onDismiss = nil
        if let said {
            problem = said.isEmpty ? "The write could not be changed." : said
        } else {
            dismiss?()
        }
    }
}

/// What was written, to be changed and sent again.
struct AmendSheet: View {
    let status: WriteStatus
    let fields: [String]
    let theme: Theme
    /// Told what was wrong, or nil.
    let send: ([String: String], @escaping @Sendable (String?) -> Void) -> Void
    @State private var values: [String: String] = [:]
    @StateObject private var controller = AmendSheetController()
    @Environment(\.dismiss) private var dismiss

    nonisolated static func overrides(edited: [String: String], original: [String: String], fields: [String]) -> [String: String] {
        var changed: [String: String] = [:]
        for name in fields {
            if let value = edited[name], value != (original[name] ?? "") {
                changed[name] = value
            }
        }
        return changed
    }

    var body: some View {
        let effectiveOverrides = Self.overrides(edited: values, original: status.wrote, fields: fields)
        NavigationStack {
            Form {
                if !controller.problem.isEmpty { Section { Text(controller.problem).foregroundStyle(.red).accessibilityIdentifier("amend-problem") } }
                if !status.reason.isEmpty { Section { Text(status.reason) } }
                ForEach(fields, id: \.self) { name in
                    Section(name) {
                        TextField(name, text: Binding(get: { values[name] ?? status.wrote[name] ?? "" }, set: { values[name] = $0 }), axis: .vertical)
                            .disabled(controller.sending)
                            .accessibilityIdentifier("amend-\(name)")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Amend")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(controller.sending) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        let payload = Self.overrides(edited: values, original: status.wrote, fields: fields)
                        controller.submit(payload, send: send) { dismiss() }
                    }
                    .disabled(controller.sending || effectiveOverrides.isEmpty)
                }
            }
        }
        .onAppear { controller.activate() }
        .onDisappear { controller.invalidate() }
        .interactiveDismissDisabled(controller.sending)
        .tint(theme.tint)
        .environment(\.theme, theme)
    }
}
