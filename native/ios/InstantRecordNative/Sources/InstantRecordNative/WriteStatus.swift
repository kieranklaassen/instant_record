import Foundation
import SwiftUI

/// How a record's last local write stands, as `WriteStatus#facts` says it in
/// Ruby. "settled" means the server accepted the write, and not that another
/// device has seen it.
public struct WriteStatus: Equatable {
    public enum State: String { case none, held, waiting, settled, returned }

    public let state: State
    /// One sentence for a person.
    public let label: String
    public let recordType: String
    public let recordId: String
    /// The write this is about: an action is on it, and on no later one.
    public let mutation: String
    public let at: Date?
    /// When a held write is let on its way.
    public let releaseAt: Date?
    /// Why the server refused it.
    public let reason: String
    /// How many earlier writes of the record came back and wait for a person.
    public let returned: Int
    public let actions: Set<String>
    /// What the person wrote, by column.
    public let wrote: [String: String]

    public init(_ facts: [String: String]) {
        state = State(rawValue: facts["state"] ?? "") ?? .none
        label = facts["label"] ?? ""
        recordType = facts["type"] ?? ""
        recordId = facts["id"] ?? ""
        mutation = facts["mutation"] ?? ""
        at = facts["at"].flatMap(Moment.date)
        releaseAt = facts["release_at"].flatMap(Moment.date)
        reason = facts["reason"] ?? ""
        returned = Int(facts["returned"] ?? "") ?? 0
        actions = Set((facts["actions"] ?? "").split(separator: " ").map(String.init))
        let prefix = "wrote:"
        wrote = Dictionary(uniqueKeysWithValues: facts.filter { $0.key.hasPrefix(prefix) }.map { (String($0.key.dropFirst(prefix.count)), $0.value) })
    }

    /// Still to be answered by the server.
    public var unsettled: Bool { state == .held || state == .waiting }

    /// The same, once a hold has run out by the clock alone.
    func after(_ moment: Date) -> WriteStatus {
        guard state == .held, let releaseAt, releaseAt <= moment else { return self }
        var facts = ["state": "waiting", "label": "Saved on this device. Waiting for the server.", "type": recordType, "id": recordId, "mutation": mutation, "returned": String(returned)]
        // It may be on its way, so it is not changed from here before it is read again.
        for (name, value) in wrote { facts["wrote:" + name] = value }
        return WriteStatus(facts)
    }
}

/// What a person can do about a write.
public enum WriteAction: String {
    case amend, retry
    case letGo = "let_go"

    var sends: Bool { self != .letGo }
}

/// A form of a page the library drew (instant_record_write_status), which its
/// own router has no route for: the gem's engine is not compiled.
struct WriteForm: Equatable {
    let action: WriteAction
    let type: String
    let id: String
    let mutation: String
    let overrides: [String: String]
    let returnTo: String

    init?(path: String, mount: String, body: String) {
        let prefix = mount + "/sync_notices/writes/"
        guard path.hasPrefix(prefix), let action = WriteAction(rawValue: String(path.dropFirst(prefix.count))) else { return nil }
        var parts = URLComponents()
        parts.percentEncodedQuery = body.replacingOccurrences(of: "+", with: "%20")
        var fields: [String: String] = [:]
        var overrides: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            if item.name.hasPrefix("overrides["), item.name.hasSuffix("]") {
                overrides[String(item.name.dropFirst("overrides[".count).dropLast())] = item.value ?? ""
            } else {
                fields[item.name] = item.value ?? ""
            }
        }
        guard let type = fields["record_type"], let id = fields["record_id"] else { return nil }
        self.action = action
        self.type = type
        self.id = id
        mutation = fields["mutation_id"] ?? ""
        self.overrides = overrides
        let back = fields["return_to"] ?? "/"
        returnTo = back.hasPrefix("/") && !back.hasPrefix("//") && !back.contains("\\") ? back : "/"
    }

    /// What the page shows when the write could not be changed. HTML, which is
    /// all Turbo takes for a form's answer.
    func failure(_ problem: String) -> String {
        func safe(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        return "<!doctype html><title>Not changed</title><p role=\"alert\">\(safe(problem))</p><p><a href=\"\(safe(returnTo))\">Back</a></p>"
    }

    /// The same for Turbo, beside the form, which keeps what was typed.
    func failureStream(_ problem: String) -> String {
        func safe(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
        }
        func quoted(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let form = "[data-write-type=\(quoted(type))][data-write-id=\(quoted(id))] form[data-write-action=\(quoted(action.rawValue))]"
        return "<turbo-stream action=\"remove\" targets=\"\(safe(form)) [data-write-failure]\"></turbo-stream>"
            + "<turbo-stream action=\"prepend\" targets=\"\(safe(form))\"><template><p role=\"alert\" data-write-failure>\(safe(problem))</p></template></turbo-stream>"
    }

    /// A page of the library's that shows a write still to be answered.
    static func shown(in page: String) -> Bool {
        page.contains("data-write-state=\"waiting\"") || page.contains("data-write-state=\"held\"")
    }
}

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

    // The sheet hangs on the outside, which stands still as the write moves on.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let release = told.releaseAt, told.state == .held {
                TimelineView(.explicit([.now, release])) { drawn(told.after($0.date)) }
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
            let fields = node.prop("amend").split(separator: " ").map(String.init).filter { status.wrote[$0] != nil }
            VStack(alignment: .leading, spacing: 4) {
                Label(status.label, systemImage: symbol(status.state))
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

/// What was written, to be changed and sent again.
private struct AmendSheet: View {
    let status: WriteStatus
    let fields: [String]
    let theme: Theme
    /// Told what was wrong, or nil.
    let send: ([String: String], @escaping (String?) -> Void) -> Void
    @State private var values: [String: String] = [:]
    @State private var problem = ""
    @State private var sending = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if !problem.isEmpty { Section { Text(problem).foregroundStyle(.red).accessibilityIdentifier("amend-problem") } }
                if !status.reason.isEmpty { Section { Text(status.reason) } }
                ForEach(fields, id: \.self) { name in
                    Section(name) {
                        TextField(name, text: Binding(get: { values[name] ?? status.wrote[name] ?? "" }, set: { values[name] = $0 }), axis: .vertical)
                            .accessibilityIdentifier("amend-\(name)")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Amend")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        sending = true
                        send(values) { said in
                            sending = false
                            if let said { problem = said } else { dismiss() }
                        }
                    }
                    .disabled(sending || values.isEmpty)
                }
            }
        }
        .tint(theme.tint)
        .environment(\.theme, theme)
    }
}
