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

    public static func keyed(_ nodes: [Node]) -> [Keyed] {
        nodes.enumerated().map { Keyed(key: $0.element.id.isEmpty ? "#\($0.offset)" : $0.element.id, node: $0.element) }
    }

    public struct Keyed: Identifiable, Equatable, Sendable {
        public let key: String
        public let node: Node
        public var id: String { key }
    }
}

// Not in the struct, so that it keeps the init Swift gives it.
extension Node {
    public init(json: String) throws {
        var text = json
        self = try text.withUTF8 { buffer in
            try Self.parse(utf8: buffer)
        }
    }

    public init(jsonData: Data) throws {
        self = try jsonData.withUnsafeBytes { raw in
            try Self.parse(utf8: raw.bindMemory(to: UInt8.self))
        }
    }

    private static func parse(utf8 buffer: UnsafeBufferPointer<UInt8>) throws -> Node {
        guard let base = buffer.baseAddress, !buffer.isEmpty else {
            throw NodeDecodeError.invalidJSON
        }
        var parser = NodeParser(base: base, count: buffer.count)
        return try parser.parseRoot()
    }
}

private enum NodeDecodeError: Error {
    case invalidJSON
    case invalidUTF8
    case missingField
    case nestingTooDeep
}

private struct NodeParser {
    private static let maxDepth = 512

    let base: UnsafePointer<UInt8>
    let count: Int
    var index: Int = 0
    var depth: Int = 0

    @inline(__always)
    private mutating func skipWhitespace() {
        if index < count, base[index] > 0x20 { return }
        while index < count {
            let b = base[index]
            if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 {
                index += 1
            } else {
                break
            }
        }
    }

    mutating func parseRoot() throws -> Node {
        skipWhitespace()
        let node = try parseNode()
        skipWhitespace()
        guard index == count else { throw NodeDecodeError.invalidJSON }
        return node
    }

    private enum Field {
        case kind, id, text, action, params, args, props, children, unknown
    }

    private mutating func parseNode() throws -> Node {
        guard depth < Self.maxDepth else { throw NodeDecodeError.nestingTooDeep }
        depth += 1
        defer { depth -= 1 }

        skipWhitespace()
        guard index < count, base[index] == 0x7B else { throw NodeDecodeError.invalidJSON } // '{'
        index += 1
        skipWhitespace()

        var seen: UInt8 = 0
        var kind = ""
        var id = ""
        var text = ""
        var action = ""
        var params: [String: String] = [:]
        var args: [String: String] = [:]
        var props: [String: String] = [:]
        var children: [Node] = []

        if index < count, base[index] == 0x7D { // '}'
            index += 1
            throw NodeDecodeError.missingField
        }

        while true {
            let field = try parseFieldKey()
            skipWhitespace()
            guard index < count, base[index] == 0x3A else { throw NodeDecodeError.invalidJSON } // ':'
            index += 1

            switch field {
            case .kind:
                kind = try parseString()
                seen |= 1 << 0
            case .id:
                id = try parseString()
                seen |= 1 << 1
            case .text:
                text = try parseString()
                seen |= 1 << 2
            case .action:
                action = try parseString()
                seen |= 1 << 3
            case .params:
                params = try parseStringDict()
                seen |= 1 << 4
            case .args:
                args = try parseStringDict()
                seen |= 1 << 5
            case .props:
                props = try parseStringDict()
                seen |= 1 << 6
            case .children:
                children = try parseNodeArray()
                seen |= 1 << 7
            case .unknown:
                try skipValue()
            }

            skipWhitespace()
            guard index < count else { throw NodeDecodeError.invalidJSON }
            let sep = base[index]
            if sep == 0x2C { // ','
                index += 1
                skipWhitespace()
                continue
            } else if sep == 0x7D { // '}'
                index += 1
                break
            } else {
                throw NodeDecodeError.invalidJSON
            }
        }

        guard seen == 0xFF else { throw NodeDecodeError.missingField }
        return Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: children)
    }

    private mutating func parseFieldKey() throws -> Field {
        guard index < count, base[index] == 0x22 else { throw NodeDecodeError.invalidJSON } // '"'
        index += 1
        let start = index
        while index < count {
            let b = base[index]
            if b == 0x22 {
                let len = index - start
                index += 1
                return matchField(start: start, length: len)
            }
            if b == 0x5C { // '\'
                let key = try parseEscapedString(from: start)
                switch key {
                case "kind": return .kind
                case "id": return .id
                case "text": return .text
                case "action": return .action
                case "params": return .params
                case "args": return .args
                case "props": return .props
                case "children": return .children
                default: return .unknown
                }
            }
            if b < 0x20 { throw NodeDecodeError.invalidJSON }
            if b >= 0x80 {
                try advanceUTF8Sequence()
            } else {
                index += 1
            }
        }
        throw NodeDecodeError.invalidJSON
    }

    @inline(__always)
    private func matchField(start: Int, length: Int) -> Field {
        switch length {
        case 2:
            if base[start] == 0x69 && base[start + 1] == 0x64 { return .id }
        case 4:
            let b0 = base[start]
            if b0 == 0x6B && base[start + 1] == 0x69 && base[start + 2] == 0x6E && base[start + 3] == 0x64 { return .kind }
            if b0 == 0x74 && base[start + 1] == 0x65 && base[start + 2] == 0x78 && base[start + 3] == 0x74 { return .text }
            if b0 == 0x61 && base[start + 1] == 0x72 && base[start + 2] == 0x67 && base[start + 3] == 0x73 { return .args }
        case 5:
            if base[start] == 0x70 && base[start + 1] == 0x72 && base[start + 2] == 0x6F && base[start + 3] == 0x70 && base[start + 4] == 0x73 { return .props }
        case 6:
            let b0 = base[start]
            if b0 == 0x61 && base[start + 1] == 0x63 && base[start + 2] == 0x74 && base[start + 3] == 0x69 && base[start + 4] == 0x6F && base[start + 5] == 0x6E { return .action }
            if b0 == 0x70 && base[start + 1] == 0x61 && base[start + 2] == 0x72 && base[start + 3] == 0x61 && base[start + 4] == 0x6D && base[start + 5] == 0x73 { return .params }
        case 8:
            if base[start] == 0x63 && base[start + 1] == 0x68 && base[start + 2] == 0x69 && base[start + 3] == 0x6C
                && base[start + 4] == 0x64 && base[start + 5] == 0x72 && base[start + 6] == 0x65 && base[start + 7] == 0x6E { return .children }
        default:
            break
        }
        return .unknown
    }

    private mutating func parseString() throws -> String {
        skipWhitespace()
        guard index < count, base[index] == 0x22 else { throw NodeDecodeError.invalidJSON } // '"'
        index += 1
        if index < count, base[index] == 0x22 {
            index += 1
            return ""
        }
        let start = index
        while index < count {
            let b = base[index]
            if b == 0x22 {
                let len = index - start
                index += 1
                return String(decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: len), as: UTF8.self)
            }
            if b == 0x5C {
                return try parseEscapedString(from: start)
            }
            if b < 0x20 { throw NodeDecodeError.invalidJSON }
            if b >= 0x80 {
                try advanceUTF8Sequence()
            } else {
                index += 1
            }
        }
        throw NodeDecodeError.invalidJSON
    }

    private mutating func parseEscapedString(from start: Int) throws -> String {
        var out: [UInt8] = []
        let prefixLen = index - start
        if prefixLen > 0 {
            out.reserveCapacity(prefixLen + 16)
            for i in start..<index { out.append(base[i]) }
        }
        while index < count {
            let b = base[index]
            if b == 0x22 {
                index += 1
                return String(decoding: out, as: UTF8.self)
            }
            if b == 0x5C {
                index += 1
                guard index < count else { throw NodeDecodeError.invalidJSON }
                let esc = base[index]
                index += 1
                switch esc {
                case 0x22: out.append(0x22) // "
                case 0x5C: out.append(0x5C) // \
                case 0x2F: out.append(0x2F) // /
                case 0x62: out.append(0x08) // \b
                case 0x66: out.append(0x0C) // \f
                case 0x6E: out.append(0x0A) // \n
                case 0x72: out.append(0x0D) // \r
                case 0x74: out.append(0x09) // \t
                case 0x75: // \uXXXX
                    let u1 = try parseHex4()
                    let scalarValue: UInt32
                    if u1 >= 0xD800 && u1 <= 0xDBFF {
                        guard index + 1 < count, base[index] == 0x5C, base[index + 1] == 0x75 else {
                            throw NodeDecodeError.invalidJSON
                        }
                        index += 2
                        let u2 = try parseHex4()
                        guard u2 >= 0xDC00 && u2 <= 0xDFFF else { throw NodeDecodeError.invalidJSON }
                        scalarValue = 0x10000 + ((u1 - 0xD800) << 10) + (u2 - 0xDC00)
                    } else if u1 >= 0xDC00 && u1 <= 0xDFFF {
                        throw NodeDecodeError.invalidJSON
                    } else {
                        scalarValue = u1
                    }
                    guard let scalar = UnicodeScalar(scalarValue) else { throw NodeDecodeError.invalidJSON }
                    for byte in scalar.utf8 { out.append(byte) }
                default:
                    throw NodeDecodeError.invalidJSON
                }
            } else if b < 0x20 {
                throw NodeDecodeError.invalidJSON
            } else if b >= 0x80 {
                let seqStart = index
                try advanceUTF8Sequence()
                for i in seqStart..<index { out.append(base[i]) }
            } else {
                out.append(b)
                index += 1
            }
        }
        throw NodeDecodeError.invalidJSON
    }

    @inline(__always)
    private mutating func advanceUTF8Sequence() throws {
        let b0 = base[index]
        if b0 >= 0xC2 && b0 <= 0xDF {
            guard index + 1 < count else { throw NodeDecodeError.invalidUTF8 }
            let b1 = base[index + 1]
            guard b1 >= 0x80 && b1 <= 0xBF else { throw NodeDecodeError.invalidUTF8 }
            index += 2
        } else if b0 == 0xE0 {
            guard index + 2 < count else { throw NodeDecodeError.invalidUTF8 }
            let b1 = base[index + 1], b2 = base[index + 2]
            guard b1 >= 0xA0 && b1 <= 0xBF, b2 >= 0x80 && b2 <= 0xBF else { throw NodeDecodeError.invalidUTF8 }
            index += 3
        } else if (b0 >= 0xE1 && b0 <= 0xEC) || (b0 >= 0xEE && b0 <= 0xEF) {
            guard index + 2 < count else { throw NodeDecodeError.invalidUTF8 }
            let b1 = base[index + 1], b2 = base[index + 2]
            guard b1 >= 0x80 && b1 <= 0xBF, b2 >= 0x80 && b2 <= 0xBF else { throw NodeDecodeError.invalidUTF8 }
            index += 3
        } else if b0 == 0xED {
            guard index + 2 < count else { throw NodeDecodeError.invalidUTF8 }
            let b1 = base[index + 1], b2 = base[index + 2]
            guard b1 >= 0x80 && b1 <= 0x9F, b2 >= 0x80 && b2 <= 0xBF else { throw NodeDecodeError.invalidUTF8 }
            index += 3
        } else if b0 == 0xF0 {
            guard index + 3 < count else { throw NodeDecodeError.invalidUTF8 }
            let b1 = base[index + 1], b2 = base[index + 2], b3 = base[index + 3]
            guard b1 >= 0x90 && b1 <= 0xBF, b2 >= 0x80 && b2 <= 0xBF, b3 >= 0x80 && b3 <= 0xBF else { throw NodeDecodeError.invalidUTF8 }
            index += 4
        } else if b0 >= 0xF1 && b0 <= 0xF3 {
            guard index + 3 < count else { throw NodeDecodeError.invalidUTF8 }
            let b1 = base[index + 1], b2 = base[index + 2], b3 = base[index + 3]
            guard b1 >= 0x80 && b1 <= 0xBF, b2 >= 0x80 && b2 <= 0xBF, b3 >= 0x80 && b3 <= 0xBF else { throw NodeDecodeError.invalidUTF8 }
            index += 4
        } else if b0 == 0xF4 {
            guard index + 3 < count else { throw NodeDecodeError.invalidUTF8 }
            let b1 = base[index + 1], b2 = base[index + 2], b3 = base[index + 3]
            guard b1 >= 0x80 && b1 <= 0x8F, b2 >= 0x80 && b2 <= 0xBF, b3 >= 0x80 && b3 <= 0xBF else { throw NodeDecodeError.invalidUTF8 }
            index += 4
        } else {
            throw NodeDecodeError.invalidUTF8
        }
    }

    private mutating func parseHex4() throws -> UInt32 {
        guard index + 4 <= count else { throw NodeDecodeError.invalidJSON }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let b = base[index]
            index += 1
            let digit: UInt32
            if b >= 0x30 && b <= 0x39 {
                digit = UInt32(b - 0x30)
            } else if b >= 0x61 && b <= 0x66 {
                digit = UInt32(b - 0x61 + 10)
            } else if b >= 0x41 && b <= 0x46 {
                digit = UInt32(b - 0x41 + 10)
            } else {
                throw NodeDecodeError.invalidJSON
            }
            value = (value << 4) | digit
        }
        return value
    }

    private mutating func parseStringDict() throws -> [String: String] {
        skipWhitespace()
        guard index < count, base[index] == 0x7B else { throw NodeDecodeError.invalidJSON } // '{'
        index += 1
        skipWhitespace()
        if index < count, base[index] == 0x7D { // '}'
            index += 1
            return [:]
        }
        var dict: [String: String] = [:]
        while true {
            let key = try parseString()
            skipWhitespace()
            guard index < count, base[index] == 0x3A else { throw NodeDecodeError.invalidJSON } // ':'
            index += 1
            let value = try parseString()
            if dict[key] == nil { dict[key] = value }
            skipWhitespace()
            guard index < count else { throw NodeDecodeError.invalidJSON }
            let sep = base[index]
            if sep == 0x2C { // ','
                index += 1
                continue
            } else if sep == 0x7D { // '}'
                index += 1
                return dict
            } else {
                throw NodeDecodeError.invalidJSON
            }
        }
    }

    private mutating func parseNodeArray() throws -> [Node] {
        skipWhitespace()
        guard index < count, base[index] == 0x5B else { throw NodeDecodeError.invalidJSON } // '['
        index += 1
        skipWhitespace()
        if index < count, base[index] == 0x5D { // ']'
            index += 1
            return []
        }
        var nodes: [Node] = []
        while true {
            nodes.append(try parseNode())
            skipWhitespace()
            guard index < count else { throw NodeDecodeError.invalidJSON }
            let sep = base[index]
            if sep == 0x2C { // ','
                index += 1
                continue
            } else if sep == 0x5D { // ']'
                index += 1
                return nodes
            } else {
                throw NodeDecodeError.invalidJSON
            }
        }
    }

    private mutating func skipValue() throws {
        skipWhitespace()
        guard index < count else { throw NodeDecodeError.invalidJSON }
        switch base[index] {
        case 0x22: // string
            _ = try parseString()
        case 0x7B: // object
            guard depth < Self.maxDepth else { throw NodeDecodeError.nestingTooDeep }
            depth += 1
            defer { depth -= 1 }
            index += 1
            skipWhitespace()
            if index < count, base[index] == 0x7D {
                index += 1
                return
            }
            while true {
                _ = try parseString()
                skipWhitespace()
                guard index < count, base[index] == 0x3A else { throw NodeDecodeError.invalidJSON }
                index += 1
                try skipValue()
                skipWhitespace()
                guard index < count else { throw NodeDecodeError.invalidJSON }
                if base[index] == 0x2C {
                    index += 1
                    continue
                } else if base[index] == 0x7D {
                    index += 1
                    return
                } else {
                    throw NodeDecodeError.invalidJSON
                }
            }
        case 0x5B: // array
            guard depth < Self.maxDepth else { throw NodeDecodeError.nestingTooDeep }
            depth += 1
            defer { depth -= 1 }
            index += 1
            skipWhitespace()
            if index < count, base[index] == 0x5D {
                index += 1
                return
            }
            while true {
                try skipValue()
                skipWhitespace()
                guard index < count else { throw NodeDecodeError.invalidJSON }
                if base[index] == 0x2C {
                    index += 1
                    continue
                } else if base[index] == 0x5D {
                    index += 1
                    return
                } else {
                    throw NodeDecodeError.invalidJSON
                }
            }
        case 0x74: // true
            guard index + 4 <= count, base[index + 1] == 0x72, base[index + 2] == 0x75, base[index + 3] == 0x65 else {
                throw NodeDecodeError.invalidJSON
            }
            index += 4
        case 0x66: // false
            guard index + 5 <= count, base[index + 1] == 0x61, base[index + 2] == 0x6C, base[index + 3] == 0x73, base[index + 4] == 0x65 else {
                throw NodeDecodeError.invalidJSON
            }
            index += 5
        case 0x6E: // null
            guard index + 4 <= count, base[index + 1] == 0x75, base[index + 2] == 0x6C, base[index + 3] == 0x6C else {
                throw NodeDecodeError.invalidJSON
            }
            index += 4
        default: // number
            try skipNumber()
        }
    }

    private mutating func skipNumber() throws {
        if index < count, base[index] == 0x2D { index += 1 } // '-'
        guard index < count else { throw NodeDecodeError.invalidJSON }
        if base[index] == 0x30 {
            index += 1
        } else if base[index] >= 0x31 && base[index] <= 0x39 {
            index += 1
            while index < count, base[index] >= 0x30 && base[index] <= 0x39 { index += 1 }
        } else {
            throw NodeDecodeError.invalidJSON
        }
        if index < count, base[index] == 0x2E { // '.'
            index += 1
            guard index < count, base[index] >= 0x30 && base[index] <= 0x39 else { throw NodeDecodeError.invalidJSON }
            while index < count, base[index] >= 0x30 && base[index] <= 0x39 { index += 1 }
        }
        if index < count, base[index] == 0x65 || base[index] == 0x45 { // 'e'/'E'
            index += 1
            if index < count, base[index] == 0x2B || base[index] == 0x2D { index += 1 }
            guard index < count, base[index] >= 0x30 && base[index] <= 0x39 else { throw NodeDecodeError.invalidJSON }
            while index < count, base[index] >= 0x30 && base[index] <= 0x39 { index += 1 }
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
