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
        if !lhs.props.isEmpty && lhs.props != rhs.props { return false }
        if !lhs.params.isEmpty && lhs.params != rhs.params { return false }
        if !lhs.args.isEmpty && lhs.args != rhs.args { return false }
        return true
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
    private static let cacheMask = 63

    private struct CacheEntry {
        var offset: Int = -1
        var length: Int = 0
        var value: String = ""
    }

    private struct DictCacheEntry {
        var offset: Int = -1
        var length: Int = 0
        var value: [String: String] = [:]
    }

    let base: UnsafePointer<UInt8>
    let count: Int
    var index: Int = 0
    var depth: Int = 0
    private var escapeBuf: [UInt8] = []
    private var stringCache: [CacheEntry] = []
    private var propsCache: [DictCacheEntry] = []

    @inline(__always)
    private static func sliceHash(base: UnsafePointer<UInt8>, start: Int, length: Int) -> Int {
        var h = UInt64(bitPattern: Int64(length)) &* 0x9E3779B97F4A7C15
        if length > 0 {
            h ^= UInt64(base[start]) &* 0xBF58476D1CE4E5B9
            h ^= UInt64(base[start + length - 1]) &* 0x94D049BB133111EB
            if length >= 4 {
                h ^= UInt64(base[start + 1]) << 8
                h ^= UInt64(base[start + (length >> 1)]) << 16
                h ^= UInt64(base[start + length - 2]) << 24
                h ^= UInt64(base[start + length - 3]) << 32
            }
        }
        h ^= h >> 30
        h &*= 0xBF58476D1CE4E5B9
        h ^= h >> 27
        return Int(truncatingIfNeeded: h)
    }

    @inline(__always)
    private func lookupCached(start: Int, length: Int) -> (slot: Int, hit: String?) {
        let slot = Self.sliceHash(base: base, start: start, length: length) & Self.cacheMask
        if !stringCache.isEmpty {
            let entry = stringCache[slot]
            if entry.offset >= 0 && entry.length == length && memcmp(base.advanced(by: start), base.advanced(by: entry.offset), length) == 0 {
                return (slot, entry.value)
            }
        }
        return (slot, nil)
    }

    @inline(__always)
    private mutating func storeCached(slot: Int, start: Int, length: Int, value: String) {
        if stringCache.isEmpty {
            stringCache = Array(repeating: CacheEntry(), count: Self.cacheMask + 1)
        }
        stringCache[slot] = CacheEntry(offset: start, length: length, value: value)
    }

    /// Fast path for single-key `{"with":"..."}` props dictionaries emitted on styled nodes.
    /// Entries are cached only after strict `parseStringRaw(intern: true)` validation succeeds,
    /// so invalid escapes, control bytes, or invalid UTF-8 never match a cached dictionary.
    private mutating func parseCachedPropsDict() throws -> [String: String] {
        // Check exact 9-byte prefix `{"with":"`
        if count >= 256,
           index + 10 < count,
           base[index] == 0x7B, base[index + 1] == 0x22,
           base[index + 2] == 0x77, base[index + 3] == 0x69, base[index + 4] == 0x74, base[index + 5] == 0x68,
           base[index + 6] == 0x22, base[index + 7] == 0x3A, base[index + 8] == 0x22 {
            let dictStart = index
            let valStart = index + 9
            var scan = valStart
            while scan < count {
                let c = base[scan]
                if c == 0x22 { break }
                if c == 0x5C {
                    scan += 2
                    continue
                }
                scan += 1
            }
            if scan + 1 < count && base[scan + 1] == 0x7D {
                let valLen = scan - valStart
                let slot = Self.sliceHash(base: base, start: valStart, length: valLen) & Self.cacheMask
                if !propsCache.isEmpty {
                    let entry = propsCache[slot]
                    if entry.offset >= 0 && entry.length == valLen
                        && memcmp(base.advanced(by: valStart), base.advanced(by: entry.offset), valLen) == 0 {
                        index = scan + 2
                        return entry.value
                    }
                }
                index = valStart - 1 // opening '"' of value
                let value = try parseStringRaw(intern: true)
                if index < count && base[index] == 0x7D {
                    index += 1
                    let dict = ["with": value]
                    if propsCache.isEmpty {
                        propsCache = Array(repeating: DictCacheEntry(), count: Self.cacheMask + 1)
                    }
                    propsCache[slot] = DictCacheEntry(offset: valStart, length: valLen, value: dict)
                    return dict
                }
                index = dictStart
            }
        }
        return try parseStringDict(intern: true)
    }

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

        if index < count, base[index] <= 0x20 { skipWhitespace() }
        guard index < count, base[index] == 0x7B else { throw NodeDecodeError.invalidJSON } // '{'
        index += 1

        if let canonical = try parseCanonicalNodeBody() {
            return canonical
        }

        if index < count, base[index] <= 0x20 { skipWhitespace() }

        if index < count, base[index] == 0x7D { // '}'
            index += 1
            throw NodeDecodeError.missingField
        }

        return try parseRemainingNodeFields(
            seen: 0, kind: "", id: "", text: "", action: "",
            params: [:], args: [:], props: [:], children: []
        )
    }

    private mutating func parseRemainingNodeFields(
        seen initialSeen: UInt8,
        kind initialKind: String,
        id initialID: String,
        text initialText: String,
        action initialAction: String,
        params initialParams: [String: String],
        args initialArgs: [String: String],
        props initialProps: [String: String],
        children initialChildren: [Node]
    ) throws -> Node {
        var seen = initialSeen
        var kind = initialKind
        var id = initialID
        var text = initialText
        var action = initialAction
        var params = initialParams
        var args = initialArgs
        var props = initialProps
        var children = initialChildren

        while true {
            let field = try parseFieldKey()
            skipWhitespace()
            guard index < count, base[index] == 0x3A else { throw NodeDecodeError.invalidJSON } // ':'
            index += 1

            switch field {
            case .kind:
                kind = try parseString(intern: true)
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
                args = try parseStringDict(internKeys: true)
                seen |= 1 << 5
            case .props:
                props = try parseCachedPropsDict()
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

    // Fast path for the canonical compact key order emitted by the Ruby view layer:
    // "kind","id","text","action","params","args","props","children".
    // Rewinds and returns nil on whitespace or alternate order before `children`.
    // Once `children` is parsed, never rewinds (avoids O(2^depth) backtracking).
    private mutating func parseCanonicalNodeBody() throws -> Node? {
        let saved = index
        // "kind":
        guard index + 7 <= count,
              base[index] == 0x22, base[index + 1] == 0x6B, base[index + 2] == 0x69,
              base[index + 3] == 0x6E, base[index + 4] == 0x64, base[index + 5] == 0x22,
              base[index + 6] == 0x3A
        else { return nil }
        index += 7
        guard index < count, base[index] == 0x22 else { index = saved; return nil }
        let kind = try parseStringRaw(intern: true)

        // ,"id":
        guard index + 6 <= count,
              base[index] == 0x2C, base[index + 1] == 0x22, base[index + 2] == 0x69,
              base[index + 3] == 0x64, base[index + 4] == 0x22, base[index + 5] == 0x3A
        else { index = saved; return nil }
        index += 6
        let id: String
        if index + 1 < count, base[index] == 0x22, base[index + 1] == 0x22 {
            index += 2
            id = ""
        } else {
            guard index < count, base[index] == 0x22 else { index = saved; return nil }
            id = try parseStringRaw(intern: false)
        }

        // ,"text":
        guard index + 8 <= count,
              base[index] == 0x2C, base[index + 1] == 0x22, base[index + 2] == 0x74,
              base[index + 3] == 0x65, base[index + 4] == 0x78, base[index + 5] == 0x74,
              base[index + 6] == 0x22, base[index + 7] == 0x3A
        else { index = saved; return nil }
        index += 8
        let text: String
        if index + 1 < count, base[index] == 0x22, base[index + 1] == 0x22 {
            index += 2
            text = ""
        } else {
            guard index < count, base[index] == 0x22 else { index = saved; return nil }
            text = try parseStringRaw(intern: false)
        }

        // ,"action":
        guard index + 10 <= count,
              base[index] == 0x2C, base[index + 1] == 0x22, base[index + 2] == 0x61,
              base[index + 3] == 0x63, base[index + 4] == 0x74, base[index + 5] == 0x69,
              base[index + 6] == 0x6F, base[index + 7] == 0x6E, base[index + 8] == 0x22,
              base[index + 9] == 0x3A
        else { index = saved; return nil }
        index += 10
        let action: String
        if index + 1 < count, base[index] == 0x22, base[index + 1] == 0x22 {
            index += 2
            action = ""
        } else {
            guard index < count, base[index] == 0x22 else { index = saved; return nil }
            action = try parseStringRaw(intern: false)
        }

        // ,"params":
        guard index + 10 <= count,
              base[index] == 0x2C, base[index + 1] == 0x22, base[index + 2] == 0x70,
              base[index + 3] == 0x61, base[index + 4] == 0x72, base[index + 5] == 0x61,
              base[index + 6] == 0x6D, base[index + 7] == 0x73, base[index + 8] == 0x22,
              base[index + 9] == 0x3A
        else { index = saved; return nil }
        index += 10
        let params: [String: String]
        if index + 1 < count, base[index] == 0x7B, base[index + 1] == 0x7D {
            index += 2
            params = [:]
        } else {
            params = try parseStringDict()
        }

        // ,"args":
        guard index + 8 <= count,
              base[index] == 0x2C, base[index + 1] == 0x22, base[index + 2] == 0x61,
              base[index + 3] == 0x72, base[index + 4] == 0x67, base[index + 5] == 0x73,
              base[index + 6] == 0x22, base[index + 7] == 0x3A
        else { index = saved; return nil }
        index += 8
        let args: [String: String]
        if index + 1 < count, base[index] == 0x7B, base[index + 1] == 0x7D {
            index += 2
            args = [:]
        } else {
            args = try parseStringDict()
        }

        // ,"props":
        guard index + 9 <= count,
              base[index] == 0x2C, base[index + 1] == 0x22, base[index + 2] == 0x70,
              base[index + 3] == 0x72, base[index + 4] == 0x6F, base[index + 5] == 0x70,
              base[index + 6] == 0x73, base[index + 7] == 0x22, base[index + 8] == 0x3A
        else { index = saved; return nil }
        index += 9
        let props: [String: String]
        if index + 1 < count, base[index] == 0x7B, base[index + 1] == 0x7D {
            index += 2
            props = [:]
        } else if count >= 256 && index + 10 < count && base[index] == 0x7B && base[index + 1] == 0x22 && base[index + 2] == 0x77 {
            props = try parseCachedPropsDict()
        } else {
            props = try parseStringDict(intern: true)
        }

        // ,"children":
        guard index + 12 <= count,
              base[index] == 0x2C, base[index + 1] == 0x22, base[index + 2] == 0x63,
              base[index + 3] == 0x68, base[index + 4] == 0x69, base[index + 5] == 0x6C,
              base[index + 6] == 0x64, base[index + 7] == 0x72, base[index + 8] == 0x65,
              base[index + 9] == 0x6E, base[index + 10] == 0x22, base[index + 11] == 0x3A
        else { index = saved; return nil }
        index += 12
        let children: [Node]
        if index + 1 < count, base[index] == 0x5B, base[index + 1] == 0x5D {
            index += 2
            children = []
        } else {
            children = try parseNodeArray()
        }

        if index < count, base[index] == 0x7D {
            index += 1
            return Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: children)
        }
        // Never rewind after parsing `children`: skip optional whitespace and handle
        // trailing extra or duplicate keys linearly to avoid O(2^depth) backtracking.
        skipWhitespace()
        guard index < count else { throw NodeDecodeError.invalidJSON }
        if base[index] == 0x7D {
            index += 1
            return Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: children)
        }
        guard base[index] == 0x2C else { throw NodeDecodeError.invalidJSON } // ','
        index += 1
        skipWhitespace()
        return try parseRemainingNodeFields(
            seen: 0xFF, kind: kind, id: id, text: text, action: action,
            params: params, args: args, props: props, children: children
        )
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

    private mutating func parseString(intern: Bool = false) throws -> String {
        skipWhitespace()
        guard index < count, base[index] == 0x22 else { throw NodeDecodeError.invalidJSON } // '"'
        return try parseStringRaw(intern: intern)
    }

    private mutating func parseStringRaw(intern: Bool) throws -> String {
        index += 1
        if index < count, base[index] == 0x22 {
            index += 1
            return ""
        }
        let start = index
        while index < count {
            let b = base[index]
            if b >= 0x20 && b < 0x80 && b != 0x22 && b != 0x5C {
                index += 1
                continue
            }
            if b == 0x22 {
                let len = index - start
                index += 1
                if intern {
                    if let known = Self.internToken(base: base, start: start, length: len) {
                        return known
                    }
                    if len > 15 && count >= 256 {
                        let (slot, hit) = lookupCached(start: start, length: len)
                        if let hit { return hit }
                        let value = String(decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: len), as: UTF8.self)
                        storeCached(slot: slot, start: start, length: len, value: value)
                        return value
                    }
                }
                return String(decoding: UnsafeBufferPointer(start: base.advanced(by: start), count: len), as: UTF8.self)
            }
            if b == 0x5C {
                if intern && count >= 256 {
                    var scan = index
                    while scan < count {
                        let c = base[scan]
                        if c == 0x22 { break }
                        if c == 0x5C {
                            scan += 2
                            continue
                        }
                        scan += 1
                    }
                    if scan < count {
                        let rawLen = scan - start
                        let (slot, hit) = lookupCached(start: start, length: rawLen)
                        if let hit {
                            index = scan + 1
                            return hit
                        }
                        let value = try parseEscapedString(from: start)
                        storeCached(slot: slot, start: start, length: rawLen, value: value)
                        return value
                    }
                }
                return try parseEscapedString(from: start)
            }
            if b < 0x20 { throw NodeDecodeError.invalidJSON }
            try advanceUTF8Sequence()
        }
        throw NodeDecodeError.invalidJSON
    }

    private static func internToken(base: UnsafePointer<UInt8>, start: Int, length: Int) -> String? {
        switch length {
        case 1:
            switch base[start] {
            case 0x31: return "1"
            case 0x32: return "2"
            case 0x33: return "3"
            default: return nil
            }
        case 2:
            if base[start] == 0x69 && base[start + 1] == 0x64 { return "id" }
        case 3:
            if base[start] == 0x72 && base[start + 1] == 0x6F && base[start + 2] == 0x77 { return "row" }
        case 4:
            switch base[start] {
            case 0x74:
                if base[start + 1] == 0x65 && base[start + 2] == 0x78 && base[start + 3] == 0x74 { return "text" }
                if base[start + 1] == 0x6F && base[start + 2] == 0x6E && base[start + 3] == 0x65 { return "tone" }
                if base[start + 1] == 0x72 && base[start + 2] == 0x75 && base[start + 3] == 0x65 { return "true" }
            case 0x64:
                if base[start + 1] == 0x61 && base[start + 2] == 0x74 && base[start + 3] == 0x65 { return "date" }
            case 0x6C:
                if base[start + 1] == 0x69 && base[start + 2] == 0x6E && base[start + 3] == 0x6B { return "link" }
                if base[start + 1] == 0x69 && base[start + 2] == 0x73 && base[start + 3] == 0x74 { return "list" }
            case 0x61:
                if base[start + 1] == 0x78 && base[start + 2] == 0x69 && base[start + 3] == 0x73 { return "axis" }
            case 0x72:
                if base[start + 1] == 0x6F && base[start + 2] == 0x6C && base[start + 3] == 0x65 { return "role" }
            case 0x77:
                if base[start + 1] == 0x69 && base[start + 2] == 0x74 && base[start + 3] == 0x68 { return "with" }
            case 0x65:
                if base[start + 1] == 0x64 && base[start + 2] == 0x67 && base[start + 3] == 0x65 { return "edge" }
            case 0x62:
                if base[start + 1] == 0x6F && base[start + 2] == 0x64 && base[start + 3] == 0x79 { return "body" }
            case 0x69:
                if base[start + 1] == 0x74 && base[start + 2] == 0x65 && base[start + 3] == 0x6D { return "item" }
            case 0x6D:
                if base[start + 1] == 0x6F && base[start + 2] == 0x72 && base[start + 3] == 0x65 { return "more" }
            default: break
            }
        case 5:
            switch base[start] {
            case 0x73:
                if base[start + 1] == 0x74 && base[start + 2] == 0x61 && base[start + 3] == 0x63 && base[start + 4] == 0x6B { return "stack" }
                if base[start + 1] == 0x74 && base[start + 2] == 0x79 && base[start + 3] == 0x6C && base[start + 4] == 0x65 { return "style" }
                if base[start + 1] == 0x77 && base[start + 2] == 0x69 && base[start + 3] == 0x70 && base[start + 4] == 0x65 { return "swipe" }
            case 0x6C:
                if base[start + 1] == 0x69 && base[start + 2] == 0x6E && base[start + 3] == 0x65 && base[start + 4] == 0x73 { return "lines" }
            case 0x69:
                if base[start + 1] == 0x6D && base[start + 2] == 0x61 && base[start + 3] == 0x67 && base[start + 4] == 0x65 { return "image" }
            case 0x74:
                if base[start + 1] == 0x69 && base[start + 2] == 0x74 && base[start + 3] == 0x6C && base[start + 4] == 0x65 { return "title" }
            case 0x66:
                if base[start + 1] == 0x61 && base[start + 2] == 0x6C && base[start + 3] == 0x73 && base[start + 4] == 0x65 { return "false" }
                if base[start + 1] == 0x69 && base[start + 2] == 0x65 && base[start + 3] == 0x6C && base[start + 4] == 0x64 { return "field" }
            default: break
            }
        case 6:
            switch base[start] {
            case 0x73:
                if base[start + 1] == 0x70 && base[start + 2] == 0x61 && base[start + 3] == 0x63 && base[start + 4] == 0x65 && base[start + 5] == 0x72 { return "spacer" }
                if base[start + 1] == 0x63 && base[start + 2] == 0x72 && base[start + 3] == 0x65 && base[start + 4] == 0x65 && base[start + 5] == 0x6E { return "screen" }
            case 0x61:
                if base[start + 1] == 0x63 && base[start + 2] == 0x63 && base[start + 3] == 0x65 && base[start + 4] == 0x6E && base[start + 5] == 0x74 { return "accent" }
            case 0x62:
                if base[start + 1] == 0x75 && base[start + 2] == 0x74 && base[start + 3] == 0x74 && base[start + 4] == 0x6F && base[start + 5] == 0x6E { return "button" }
            default: break
            }
        case 7:
            switch base[start] {
            case 0x63:
                if base[start + 1] == 0x61 && base[start + 2] == 0x70 && base[start + 3] == 0x74
                    && base[start + 4] == 0x69 && base[start + 5] == 0x6F && base[start + 6] == 0x6E { return "caption" }
            case 0x73:
                if base[start + 1] == 0x65 && base[start + 2] == 0x63 && base[start + 3] == 0x74
                    && base[start + 4] == 0x69 && base[start + 5] == 0x6F && base[start + 6] == 0x6E { return "section" }
            case 0x6C:
                if base[start + 1] == 0x65 && base[start + 2] == 0x61 && base[start + 3] == 0x64
                    && base[start + 4] == 0x69 && base[start + 5] == 0x6E && base[start + 6] == 0x67 { return "leading" }
            default: break
            }
        case 8:
            switch base[start] {
            case 0x68:
                if base[start + 1] == 0x65 && base[start + 2] == 0x61 && base[start + 3] == 0x64
                    && base[start + 4] == 0x6C && base[start + 5] == 0x69 && base[start + 6] == 0x6E && base[start + 7] == 0x65 { return "headline" }
            case 0x74:
                if base[start + 1] == 0x72 && base[start + 2] == 0x61 && base[start + 3] == 0x69
                    && base[start + 4] == 0x6C && base[start + 5] == 0x69 && base[start + 6] == 0x6E && base[start + 7] == 0x67 { return "trailing" }
            case 0x76:
                if base[start + 1] == 0x65 && base[start + 2] == 0x72 && base[start + 3] == 0x74
                    && base[start + 4] == 0x69 && base[start + 5] == 0x63 && base[start + 6] == 0x61 && base[start + 7] == 0x6C { return "vertical" }
            default: break
            }
        case 9:
            if base[start] == 0x73 && base[start + 1] == 0x65 && base[start + 2] == 0x63 && base[start + 3] == 0x6F
                && base[start + 4] == 0x6E && base[start + 5] == 0x64 && base[start + 6] == 0x61 && base[start + 7] == 0x72 && base[start + 8] == 0x79 { return "secondary" }
        case 10:
            if base[start] == 0x68 && base[start + 1] == 0x6F && base[start + 2] == 0x72 && base[start + 3] == 0x69
                && base[start + 4] == 0x7A && base[start + 5] == 0x6F && base[start + 6] == 0x6E && base[start + 7] == 0x74
                && base[start + 8] == 0x61 && base[start + 9] == 0x6C { return "horizontal" }
        case 11:
            if base[start] == 0x73 && base[start + 1] == 0x75 && base[start + 2] == 0x62 && base[start + 3] == 0x68
                && base[start + 4] == 0x65 && base[start + 5] == 0x61 && base[start + 6] == 0x64 && base[start + 7] == 0x6C
                && base[start + 8] == 0x69 && base[start + 9] == 0x6E && base[start + 10] == 0x65 { return "subheadline" }
            if base[start] == 0x64 && base[start + 1] == 0x65 && base[start + 2] == 0x73 && base[start + 3] == 0x74
                && base[start + 4] == 0x72 && base[start + 5] == 0x75 && base[start + 6] == 0x63 && base[start + 7] == 0x74
                && base[start + 8] == 0x69 && base[start + 9] == 0x76 && base[start + 10] == 0x65 { return "destructive" }
        default:
            break
        }
        return nil
    }

    private mutating func parseEscapedString(from start: Int) throws -> String {
        escapeBuf.removeAll(keepingCapacity: true)
        var spanStart = start
        while index < count {
            let b = base[index]
            if b >= 0x20 && b < 0x80 && b != 0x22 && b != 0x5C {
                index += 1
                continue
            }
            if index > spanStart {
                escapeBuf.append(contentsOf: UnsafeBufferPointer(start: base.advanced(by: spanStart), count: index - spanStart))
            }
            if b == 0x22 {
                index += 1
                return String(decoding: escapeBuf, as: UTF8.self)
            }
            if b == 0x5C {
                index += 1
                guard index < count else { throw NodeDecodeError.invalidJSON }
                let esc = base[index]
                index += 1
                switch esc {
                case 0x6E: escapeBuf.append(0x0A) // \n
                case 0x22: escapeBuf.append(0x22) // "
                case 0x5C: escapeBuf.append(0x5C) // \
                case 0x74: escapeBuf.append(0x09) // \t
                case 0x72: escapeBuf.append(0x0D) // \r
                case 0x2F: escapeBuf.append(0x2F) // /
                case 0x62: escapeBuf.append(0x08) // \b
                case 0x66: escapeBuf.append(0x0C) // \f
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
                    for byte in scalar.utf8 { escapeBuf.append(byte) }
                default:
                    throw NodeDecodeError.invalidJSON
                }
                spanStart = index
            } else if b < 0x20 {
                throw NodeDecodeError.invalidJSON
            } else {
                let seqStart = index
                try advanceUTF8Sequence()
                escapeBuf.append(contentsOf: UnsafeBufferPointer(start: base.advanced(by: seqStart), count: index - seqStart))
                spanStart = index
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

    private mutating func parseStringDict(intern: Bool = false, internKeys: Bool = false) throws -> [String: String] {
        let shouldInternKey = intern || internKeys
        if index < count, base[index] <= 0x20 { skipWhitespace() }
        guard index < count, base[index] == 0x7B else { throw NodeDecodeError.invalidJSON } // '{'
        index += 1
        if index < count, base[index] <= 0x20 { skipWhitespace() }
        if index < count, base[index] == 0x7D { // '}'
            index += 1
            return [:]
        }
        guard index < count, base[index] == 0x22 else { throw NodeDecodeError.invalidJSON }
        let firstKey = try parseStringRaw(intern: shouldInternKey)
        if index < count, base[index] <= 0x20 { skipWhitespace() }
        guard index < count, base[index] == 0x3A else { throw NodeDecodeError.invalidJSON } // ':'
        index += 1
        if index < count, base[index] <= 0x20 { skipWhitespace() }
        guard index < count, base[index] == 0x22 else { throw NodeDecodeError.invalidJSON }
        let firstValue = try parseStringRaw(intern: intern)
        if index < count, base[index] <= 0x20 { skipWhitespace() }
        guard index < count else { throw NodeDecodeError.invalidJSON }
        let firstSep = base[index]
        if firstSep == 0x7D { // '}'
            index += 1
            return [firstKey: firstValue]
        }
        guard firstSep == 0x2C else { throw NodeDecodeError.invalidJSON } // ','
        index += 1

        var dict = Dictionary<String, String>(minimumCapacity: 4)
        dict[firstKey] = firstValue
        while true {
            if index < count, base[index] <= 0x20 { skipWhitespace() }
            guard index < count, base[index] == 0x22 else { throw NodeDecodeError.invalidJSON }
            let key = try parseStringRaw(intern: shouldInternKey)
            if index < count, base[index] <= 0x20 { skipWhitespace() }
            guard index < count, base[index] == 0x3A else { throw NodeDecodeError.invalidJSON } // ':'
            index += 1
            if index < count, base[index] <= 0x20 { skipWhitespace() }
            guard index < count, base[index] == 0x22 else { throw NodeDecodeError.invalidJSON }
            let value = try parseStringRaw(intern: intern)
            if dict[key] == nil { dict[key] = value }
            if index < count, base[index] <= 0x20 { skipWhitespace() }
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
        if index < count, base[index] <= 0x20 { skipWhitespace() }
        guard index < count, base[index] == 0x5B else { throw NodeDecodeError.invalidJSON } // '['
        index += 1
        if index < count, base[index] <= 0x20 { skipWhitespace() }
        if index < count, base[index] == 0x5D { // ']'
            index += 1
            return []
        }
        var nodes: [Node] = []
        nodes.reserveCapacity(4)
        while true {
            nodes.append(try parseNode())
            if index < count, base[index] <= 0x20 { skipWhitespace() }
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
