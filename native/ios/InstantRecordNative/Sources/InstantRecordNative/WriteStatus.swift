import Foundation
import SwiftUI

/// How a record's last local write stands, as `WriteStatus#facts` says it in
/// Ruby. "settled" means the server accepted the write, and not that another
/// device has seen it.
public struct WriteStatus: Equatable, Sendable {
    public enum State: String, Sendable { case none, held, waiting, settled, returned }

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
        at = facts["at"].flatMap { $0.isEmpty ? nil : Moment.date($0) }
        releaseAt = facts["release_at"].flatMap { $0.isEmpty ? nil : Moment.date($0) }
        reason = facts["reason"] ?? ""
        returned = max(0, Int(facts["returned"] ?? "") ?? 0)
        actions = Set((facts["actions"] ?? "").split(whereSeparator: \.isWhitespace).lazy.map(String.init))
        let prefix = "wrote:"
        var written: [String: String] = [:]
        for (key, value) in facts where key.hasPrefix(prefix) && key.count > prefix.count {
            written[String(key.dropFirst(prefix.count))] = value
        }
        wrote = written
    }

    private init(
        state: State,
        label: String,
        recordType: String,
        recordId: String,
        mutation: String,
        at: Date?,
        releaseAt: Date?,
        reason: String,
        returned: Int,
        actions: Set<String>,
        wrote: [String: String]
    ) {
        self.state = state
        self.label = label
        self.recordType = recordType
        self.recordId = recordId
        self.mutation = mutation
        self.at = at
        self.releaseAt = releaseAt
        self.reason = reason
        self.returned = returned
        self.actions = actions
        self.wrote = wrote
    }

    /// Still to be answered by the server.
    public var unsettled: Bool { state == .held || state == .waiting }

    /// The same, once a hold has run out by the clock alone.
    func after(_ moment: Date) -> WriteStatus {
        guard state == .held, let releaseAt, releaseAt <= moment else { return self }
        // It may be on its way, so it is not changed from here before it is read again.
        return WriteStatus(
            state: .waiting,
            label: "Saved on this device. Waiting for the server.",
            recordType: recordType,
            recordId: recordId,
            mutation: mutation,
            at: at,
            releaseAt: nil,
            reason: "",
            returned: returned,
            actions: [],
            wrote: wrote
        )
    }
}

/// What a person can do about a write.
public enum WriteAction: String, Sendable {
    case amend, retry
    case letGo = "let_go"

    var sends: Bool { self != .letGo }
}

/// A form of a page the library drew (instant_record_write_status), which its
/// own router has no route for: the gem's engine is not compiled.
struct WriteForm: Equatable, Sendable {
    let action: WriteAction
    let type: String
    let id: String
    let mutation: String
    let overrides: [String: String]
    let returnTo: String

    init?(path: String, mount: String, body: String) {
        let normalizedMount = Self.normalizeMount(mount)
        let prefix = normalizedMount + "/sync_notices/writes/"
        guard path.hasPrefix(prefix), let action = WriteAction(rawValue: String(path.dropFirst(prefix.count))) else { return nil }
        var fields: [String: String] = [:]
        var overrides: [String: String] = [:]
        for item in HTTPText.decodeFormBody(body) {
            if item.name.hasPrefix("overrides["), item.name.hasSuffix("]") {
                let key = String(item.name.dropFirst("overrides[".count).dropLast())
                if !key.isEmpty { overrides[key] = item.value }
            } else {
                fields[item.name] = item.value
            }
        }
        guard let type = fields["record_type"], !type.isEmpty, let id = fields["record_id"], !id.isEmpty else { return nil }
        self.action = action
        self.type = type
        self.id = id
        mutation = fields["mutation_id"] ?? ""
        self.overrides = overrides
        returnTo = Self.safeReturnTo(fields["return_to"] ?? "/")
    }

    private static func normalizeMount(_ mount: String) -> String {
        let trimmed = mount.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "" : "/" + trimmed
    }

    private static func safeReturnTo(_ back: String) -> String {
        guard back.hasPrefix("/"), !back.hasPrefix("//"), !back.contains("\\"),
              !back.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 || (0x80...0x9F).contains($0.value) || CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return "/"
        }
        return back
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func escapeCSSString(_ text: String) -> String {
        var out = "\""
        out.reserveCapacity(text.count + 2)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\0": out += "\\fffd "
            case _ where scalar.value <= 0x1F || scalar.value == 0x7F:
                out += "\\" + String(scalar.value, radix: 16) + " "
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    /// What the page shows when the write could not be changed. HTML, which is
    /// all Turbo takes for a form's answer.
    func failure(_ problem: String) -> String {
        "<!doctype html><title>Not changed</title><p role=\"alert\">\(Self.escapeHTML(problem))</p><p><a href=\"\(Self.escapeHTML(returnTo))\">Back</a></p>"
    }

    /// The same for Turbo, beside the form, which keeps what was typed.
    func failureStream(_ problem: String) -> String {
        let form = "[data-write-type=\(Self.escapeCSSString(type))][data-write-id=\(Self.escapeCSSString(id))] form[data-write-action=\(Self.escapeCSSString(action.rawValue))]"
        return "<turbo-stream action=\"remove\" targets=\"\(Self.escapeHTML(form)) [data-write-failure]\"></turbo-stream>"
            + "<turbo-stream action=\"prepend\" targets=\"\(Self.escapeHTML(form))\"><template><p role=\"alert\" data-write-failure>\(Self.escapeHTML(problem))</p></template></turbo-stream>"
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
        send: ([String: String], @escaping (String?) -> Void) -> Void,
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
    let send: ([String: String], @escaping (String?) -> Void) -> Void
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
