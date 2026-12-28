import Foundation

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
