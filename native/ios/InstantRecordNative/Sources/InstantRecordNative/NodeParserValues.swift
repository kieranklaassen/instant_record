import Foundation

extension NodeParser {
    /// Fast path for single-key `{"with":"..."}` props dictionaries emitted on styled nodes.
    /// Entries are cached only after strict `parseStringRaw(intern: true)` validation succeeds,
    /// so invalid escapes, control bytes, or invalid UTF-8 never match a cached dictionary.
    mutating func parseCachedPropsDict() throws -> [String: String] {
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

    mutating func parseStringDict(intern: Bool = false, internKeys: Bool = false) throws -> [String: String] {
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

    mutating func parseNodeArray() throws -> [Node] {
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

    mutating func skipValue() throws {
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
