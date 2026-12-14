import Foundation

enum NodeDecodeError: Error {
    case invalidJSON
    case invalidUTF8
    case missingField
    case nestingTooDeep
}

struct NodeParser {
    static let maxDepth = 512
    static let cacheMask = 63
    static let propsCacheMask = 127

    struct CacheEntry {
        var offset: Int = -1
        var length: Int = 0
        var value: String = ""
    }

    struct DictCacheEntry {
        var offset: Int = -1
        var length: Int = 0
        var value: [String: String] = [:]
    }

    let base: UnsafePointer<UInt8>
    let count: Int
    var index: Int = 0
    var depth: Int = 0
    var escapeBuf: [UInt8] = []
    var stringCache: [CacheEntry] = []
    var propsCache: [DictCacheEntry] = []

    static func parse(utf8 buffer: UnsafeBufferPointer<UInt8>) throws -> Node {
        guard let base = buffer.baseAddress, !buffer.isEmpty else {
            throw NodeDecodeError.invalidJSON
        }
        var parser = NodeParser(base: base, count: buffer.count)
        return try parser.parseRoot()
    }

    @inline(__always)
    mutating func skipWhitespace() {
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

    mutating func parseNode() throws -> Node {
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
                action = try parseString(intern: true)
                seen |= 1 << 3
            case .params:
                params = try parseStringDict(internKeys: true)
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

    @inline(__always)
    private func matchesUInt64(at offset: Int, _ expected: UInt64) -> Bool {
        UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt64.self) == expected.littleEndian
    }

    @inline(__always)
    private func matchesUInt32(at offset: Int, _ expected: UInt32) -> Bool {
        UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt32.self) == expected.littleEndian
    }

    @inline(__always)
    private func matchesUInt16(at offset: Int, _ expected: UInt16) -> Bool {
        UnsafeRawPointer(base.advanced(by: offset)).loadUnaligned(as: UInt16.self) == expected.littleEndian
    }

    // Fast path for the canonical compact key order emitted by the Ruby view layer:
    // "kind","id","text","action","params","args","props","children".
    // Rewinds and returns nil on whitespace or alternate order before `children`.
    // Once `children` is parsed, never rewinds (avoids O(2^depth) backtracking).
    private mutating func parseCanonicalNodeBody() throws -> Node? {
        let saved = index
        // "kind":"
        guard index + 8 <= count, matchesUInt64(at: index, 0x223A22646E696B22) else { return nil }
        index += 7
        let kind = try parseStringRaw(intern: true)

        // ,"id":
        let id: String
        if index + 8 <= count, matchesUInt64(at: index, 0x22223A226469222C) { // ,"id":""
            index += 8
            id = ""
        } else {
            guard index + 7 <= count,
                  matchesUInt32(at: index, 0x6469222C), // ,"id
                  matchesUInt16(at: index + 4, 0x3A22), // ":
                  base[index + 6] == 0x22               // "
            else { index = saved; return nil }
            index += 6
            id = try parseStringRaw(intern: false)
        }

        // ,"text":
        guard index + 8 <= count, matchesUInt64(at: index, 0x3A2274786574222C) else { index = saved; return nil }
        index += 8
        let text: String
        if index + 1 < count, matchesUInt16(at: index, 0x2222) { // ""
            index += 2
            text = ""
        } else {
            guard index < count, base[index] == 0x22 else { index = saved; return nil }
            text = try parseStringRaw(intern: false)
        }

        // ,"action":,"params":,"args": — fast-path the common all-empty triple ,"action":"","params":{},"args":{}
        let action: String
        let params: [String: String]
        let args: [String: String]
        if index + 34 <= count,
           matchesUInt64(at: index, 0x6E6F69746361222C),      // ,"action
           matchesUInt64(at: index + 8, 0x6170222C22223A22),  // ":"","pa
           matchesUInt64(at: index + 16, 0x7D7B3A22736D6172), // rams":{}
           matchesUInt64(at: index + 24, 0x3A2273677261222C), // ,"args":
           matchesUInt16(at: index + 32, 0x7D7B) {            // {}
            index += 34
            action = ""
            params = [:]
            args = [:]
        } else {
            // ,"action":
            guard index + 10 <= count,
                  matchesUInt64(at: index, 0x6E6F69746361222C), // ,"action
                  matchesUInt16(at: index + 8, 0x3A22)          // ":
            else { index = saved; return nil }
            index += 10
            if index + 1 < count, matchesUInt16(at: index, 0x2222) { // ""
                index += 2
                action = ""
            } else {
                guard index < count, base[index] == 0x22 else { index = saved; return nil }
                action = try parseStringRaw(intern: true)
            }

            // ,"params":
            guard index + 10 <= count,
                  matchesUInt64(at: index, 0x736D61726170222C), // ,"params
                  matchesUInt16(at: index + 8, 0x3A22)          // ":
            else { index = saved; return nil }
            index += 10
            if index + 1 < count, matchesUInt16(at: index, 0x7D7B) { // {}
                index += 2
                params = [:]
            } else {
                params = try parseStringDict(internKeys: true)
            }

            // ,"args":
            guard index + 8 <= count, matchesUInt64(at: index, 0x3A2273677261222C) else { index = saved; return nil }
            index += 8
            if index + 1 < count, matchesUInt16(at: index, 0x7D7B) { // {}
                index += 2
                args = [:]
            } else {
                args = try parseStringDict(internKeys: true)
            }
        }

        // ,"props":
        guard index + 9 <= count,
              matchesUInt64(at: index, 0x2273706F7270222C), // ,"props"
              base[index + 8] == 0x3A                       // :
        else { index = saved; return nil }
        index += 9
        let props: [String: String]
        if index + 1 < count, matchesUInt16(at: index, 0x7D7B) { // {}
            index += 2
            props = [:]
        } else if count >= 256, index < count, base[index] == 0x7B {
            props = try parseCachedPropsDict()
        } else {
            props = try parseStringDict(intern: true)
        }

        // ,"children":[]}` — fast-path leaf nodes
        if index + 15 <= count,
           matchesUInt64(at: index, 0x72646C696863222C),      // ,"childr
           matchesUInt64(at: index + 7, 0x7D5D5B3A226E6572) { // ren":[]}
            index += 15
            return Node(kind: kind, id: id, text: text, action: action, params: params, args: args, props: props, children: [])
        }

        // ,"children":
        guard index + 12 <= count,
              matchesUInt64(at: index, 0x72646C696863222C), // ,"childr
              matchesUInt32(at: index + 8, 0x3A226E65)      // en":
        else { index = saved; return nil }
        index += 12
        let children: [Node]
        if index + 1 < count, matchesUInt16(at: index, 0x5D5B) { // []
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
}
