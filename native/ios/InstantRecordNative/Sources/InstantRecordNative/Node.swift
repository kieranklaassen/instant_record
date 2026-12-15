import Foundation

/// One element of a screen, as the Ruby view layer writes it
/// (lib/instant_record/native/node.rb). Every element has the same fields and
/// the renderer switches on `kind`. `params` are what the screen a link
/// leads to is opened with, and `args` are what the element's action is
/// performed with.
public struct Node: Decodable, Equatable, Sendable {
    public let kind: String
    public let id: String
    public let text: String
    public let action: String
    public let params: [String: String]
    public let args: [String: String]
    public let props: [String: String]
    public let children: [Node]

    public func prop(_ name: String) -> String { props[name] ?? "" }
    public func children(of kind: String) -> [Node] { children.filter { $0.kind == kind } }

    /// The children with the identity a list keeps them by: a node's `id`
    /// when it has one, which for a row is its record, or else its place.
    public var keyed: [Keyed] { Node.keyed(children) }

    private static let positionalIDs: [String] = (0..<64).map { "#\($0)" }

    static func positionalID(_ index: Int) -> String {
        index >= 0 && index < positionalIDs.count ? positionalIDs[index] : "#\(index)"
    }

    public static func keyed(_ nodes: [Node]) -> [Keyed] {
        nodes.enumerated().map { Keyed(key: $0.element.id.isEmpty ? positionalID($0.offset) : $0.element.id, node: $0.element) }
    }

    public struct Keyed: Identifiable, Equatable, Sendable {
        public let key: String
        public let node: Node
        public var id: String { key }
    }

    @inline(__always)
    static func sameDict(_ lhs: [String: String], _ rhs: [String: String]) -> Bool {
        let count = lhs.count
        guard count == rhs.count else { return false }
        if count == 0 { return true }
        if count == 1 {
            let l = lhs[lhs.startIndex]
            let r = rhs[rhs.startIndex]
            return l.key == r.key && l.value == r.value
        }
        if count == 2 {
            let li0 = lhs.startIndex
            let li1 = lhs.index(after: li0)
            let ri0 = rhs.startIndex
            let ri1 = rhs.index(after: ri0)
            let l0 = lhs[li0], l1 = lhs[li1]
            let r0 = rhs[ri0], r1 = rhs[ri1]
            return (l0.key == r0.key && l0.value == r0.value && l1.key == r1.key && l1.value == r1.value)
                || (l0.key == r1.key && l0.value == r1.value && l1.key == r0.key && l1.value == r0.value)
        }
        if count == 3 {
            let li0 = lhs.startIndex
            let li1 = lhs.index(after: li0)
            let li2 = lhs.index(after: li1)
            let ri0 = rhs.startIndex
            let ri1 = rhs.index(after: ri0)
            let ri2 = rhs.index(after: ri1)
            let l0 = lhs[li0], l1 = lhs[li1], l2 = lhs[li2]
            let r0 = rhs[ri0], r1 = rhs[ri1], r2 = rhs[ri2]
            if l0.key == r0.key {
                guard l0.value == r0.value else { return false }
                return (l1.key == r1.key && l1.value == r1.value && l2.key == r2.key && l2.value == r2.value)
                    || (l1.key == r2.key && l1.value == r2.value && l2.key == r1.key && l2.value == r1.value)
            }
            if l0.key == r1.key {
                guard l0.value == r1.value else { return false }
                return (l1.key == r0.key && l1.value == r0.value && l2.key == r2.key && l2.value == r2.value)
                    || (l1.key == r2.key && l1.value == r2.value && l2.key == r0.key && l2.value == r0.value)
            }
            if l0.key == r2.key {
                guard l0.value == r2.value else { return false }
                return (l1.key == r0.key && l1.value == r0.value && l2.key == r1.key && l2.value == r1.value)
                    || (l1.key == r1.key && l1.value == r1.value && l2.key == r0.key && l2.value == r0.value)
            }
            return false
        }
        return lhs == rhs
    }

    public static func == (lhs: Node, rhs: Node) -> Bool {
        guard lhs.text == rhs.text,
              lhs.kind == rhs.kind,
              lhs.id == rhs.id,
              lhs.action == rhs.action,
              lhs.children.count == rhs.children.count,
              lhs.props.count == rhs.props.count,
              lhs.params.count == rhs.params.count,
              lhs.args.count == rhs.args.count else {
            return false
        }
        if !lhs.children.isEmpty && lhs.children != rhs.children { return false }
        if !sameDict(lhs.props, rhs.props) { return false }
        if !sameDict(lhs.params, rhs.params) { return false }
        if !sameDict(lhs.args, rhs.args) { return false }
        return true
    }
}

// Not in the struct, so that it keeps the init Swift gives it.
extension Node {
    public init(json: String) throws {
        var text = json
        self = try text.withUTF8 { buffer in
            try NodeParser.parse(utf8: buffer)
        }
    }

    public init(jsonData: Data) throws {
        self = try jsonData.withUnsafeBytes { raw in
            try NodeParser.parse(utf8: raw.bindMemory(to: UInt8.self))
        }
    }
}

/// A screen and the named values it was opened with.
public struct Route: Hashable, Sendable {
    public let screen: String
    public let params: [String: String]

    public init(_ screen: String, _ params: [String: String] = [:]) {
        self.screen = screen
        self.params = params
    }

    /// What a render or an action is asked with: one JSON object, so that no
    /// value's meaning depends on what characters it holds.
    /// An action carries the arguments of the element that was tapped and the
    /// values of the screen's fields, each under its own name.
    func input(action: String? = nil, args: [String: String] = [:], values: [String: String] = [:]) -> String {
        var object: [String: Any] = ["screen": screen, "params": params]
        if let action {
            object["action"] = action
            object["args"] = args
            object["values"] = values
        }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
