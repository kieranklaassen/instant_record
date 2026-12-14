import Foundation

extension NodeParser {
    /// Fast path for compact `props` dictionaries (`{...}`) on large screens.
    /// Entries are cached only after strict `parseStringDict(intern: true)` validation succeeds
    /// and consumes the exact scanned span, so invalid JSON, bad escapes, control bytes,
    /// invalid UTF-8, or non-string values never enter or match the cache.
    mutating func parseCachedPropsDict() throws -> [String: String] {
        if index < count, base[index] <= 0x20 { skipWhitespace() }
        if count >= 256, index + 1 < count, base[index] == 0x7B {
            if base[index + 1] == 0x7D {
                index += 2
                return [:]
            }
            let dictStart = index
            let innerStart = index + 1
            let limit = min(count, innerStart + 512)
            var scan = innerStart
            outer: while scan < limit {
                let b = base[scan]
                if b == 0x7D { break } // '}'
                if b == 0x22 { // '"'
                    scan += 1
                    while scan < limit {
                        #if _endian(little)
                        while scan + 8 <= limit {
                            let w = UnsafeRawPointer(base.advanced(by: scan)).loadUnaligned(as: UInt64.self)
                            let q = w ^ 0x2222_2222_2222_2222
                            let s = w ^ 0x5C5C_5C5C_5C5C_5C5C
                            let hit = (((q &- 0x0101_0101_0101_0101) & ~q)
                                | ((s &- 0x0101_0101_0101_0101) & ~s)) & 0x8080_8080_8080_8080
                            if hit != 0 {
                                scan += hit.trailingZeroBitCount >> 3
                                break
                            }
                            scan += 8
                        }
                        if scan >= limit { break }
                        #endif
                        let c = base[scan]
                        if c != 0x22 && c != 0x5C {
                            scan += 1
                            continue
                        }
                        if c == 0x22 {
                            scan += 1
                            continue outer
                        }
                        scan += 2
                    }
                    break
                }
                if b == 0x7B { // '{'
                    scan = limit
                    break
                }
                scan += 1
            }
            if scan < limit && base[scan] == 0x7D {
                let innerLen = scan - innerStart
                let hashStart = innerLen >= 2 ? innerStart + 1 : innerStart
                let hashLen = innerLen >= 2 ? innerLen - 2 : innerLen
                let slot = Self.sliceHash(base: base, start: hashStart, length: hashLen) & Self.propsCacheMask
                if !propsCache.isEmpty {
                    let entry = propsCache[slot]
                    if entry.offset >= 0 && entry.length == innerLen
                        && Self.bytesEqual(base.advanced(by: innerStart), base.advanced(by: entry.offset), count: innerLen) {
                        index = scan + 1
                        return entry.value
                    }
                }
                let dict = try parseStringDict(intern: true)
                if index == scan + 1 {
                    if propsCache.isEmpty {
                        propsCache = Array(repeating: DictCacheEntry(), count: Self.propsCacheMask + 1)
                    }
                    propsCache[slot] = DictCacheEntry(offset: innerStart, length: innerLen, value: dict)
                }
                return dict
            }
            index = dictStart
        }
        return try parseStringDict(intern: true)
    }

    @inline(__always)
    private static func insertIfAbsent(_ dict: inout [String: String], key: String, value: String) {
        { (_: inout String) in }(&dict[key, default: value])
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
            Self.insertIfAbsent(&dict, key: key, value: value)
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
