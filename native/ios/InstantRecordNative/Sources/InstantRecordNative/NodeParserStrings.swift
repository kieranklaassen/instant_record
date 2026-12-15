import Foundation

extension NodeParser {
    @inline(__always)
    static func sliceHash(base: UnsafePointer<UInt8>, start: Int, length: Int) -> Int {
        var h = UInt64(bitPattern: Int64(length)) &* 0x9E3779B97F4A7C15
        if length > 0 {
            h ^= UInt64(base[start]) &* 0xBF58476D1CE4E5B9
            h ^= UInt64(base[start + length - 1]) &* 0x94D049BB133111EB
            if length >= 4 {
                h ^= UInt64(base[start + 1]) << 8
                h ^= UInt64(base[start + (length >> 1)]) << 16
                h ^= UInt64(base[start + length - 2]) << 24
                h ^= UInt64(base[start + length - 3]) << 32
                if length >= 8 {
                    h ^= UInt64(base[start + (length >> 2)]) << 40
                    h ^= UInt64(base[start + length - 1 - (length >> 2)]) << 48
                }
            }
        }
        h ^= h >> 30
        h &*= 0xBF58476D1CE4E5B9
        h ^= h >> 27
        return Int(truncatingIfNeeded: h)
    }

    @inline(__always)
    static func bytesEqual(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>, count: Int) -> Bool {
        count == 0 || memcmp(a, b, count) == 0
    }

    @inline(__always)
    private mutating func lookupCached(start: Int, length: Int) -> (slot: Int, hit: String?) {
        let slot = Self.sliceHash(base: base, start: start, length: length) & Self.cacheMask
        if !stringCache.isEmpty {
            let entryOffset = stringCache[slot].offset
            if entryOffset >= 0 && stringCache[slot].length == length && Self.bytesEqual(base.advanced(by: start), base.advanced(by: entryOffset), count: length) {
                return (slot, stringCache[slot].value)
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

    mutating func parseString(intern: Bool = false) throws -> String {
        skipWhitespace()
        guard index < count, base[index] == 0x22 else { throw NodeDecodeError.invalidJSON } // '"'
        return try parseStringRaw(intern: intern)
    }

    mutating func parseStringRaw(intern: Bool) throws -> String {
        index += 1
        if index < count, base[index] == 0x22 {
            index += 1
            return ""
        }
        let start = index
        #if _endian(little)
        while index + 8 <= count {
            let w = UnsafeRawPointer(base.advanced(by: index)).loadUnaligned(as: UInt64.self)
            let q = w ^ 0x2222_2222_2222_2222
            let s = w ^ 0x5C5C_5C5C_5C5C_5C5C
            let bad = (w
                | (w &- 0x2020_2020_2020_2020)
                | ((q &- 0x0101_0101_0101_0101) & ~q)
                | ((s &- 0x0101_0101_0101_0101) & ~s)) & 0x8080_8080_8080_8080
            if bad != 0 {
                index += bad.trailingZeroBitCount >> 3
                break
            }
            index += 8
        }
        #endif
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
                    if len >= 2 && count >= 256 {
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
            if base[start] == 0x69 && base[start + 1] == 0x6E && base[start + 2] == 0x74 { return "int" }
        case 4:
            switch base[start] {
            case 0x74:
                if base[start + 1] == 0x65 && base[start + 2] == 0x78 && base[start + 3] == 0x74 { return "text" }
                if base[start + 1] == 0x6F && base[start + 2] == 0x6E && base[start + 3] == 0x65 { return "tone" }
                if base[start + 1] == 0x72 && base[start + 2] == 0x75 && base[start + 3] == 0x65 { return "true" }
                if base[start + 1] == 0x79 && base[start + 2] == 0x70 && base[start + 3] == 0x65 { return "type" }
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
                if base[start + 1] == 0x6F && base[start + 2] == 0x6F && base[start + 3] == 0x6C { return "bool" }
            case 0x69:
                if base[start + 1] == 0x74 && base[start + 2] == 0x65 && base[start + 3] == 0x6D { return "item" }
            case 0x6D:
                if base[start + 1] == 0x6F && base[start + 2] == 0x72 && base[start + 3] == 0x65 { return "more" }
            case 0x6E:
                if base[start + 1] == 0x61 && base[start + 2] == 0x6D && base[start + 3] == 0x65 { return "name" }
            case 0x70:
                if base[start + 1] == 0x72 && base[start + 2] == 0x6F && base[start + 3] == 0x70 { return "prop" }
            default: break
            }
        case 5:
            switch base[start] {
            case 0x73:
                if base[start + 1] == 0x74 && base[start + 2] == 0x61 && base[start + 3] == 0x63 && base[start + 4] == 0x6B { return "stack" }
                if base[start + 1] == 0x74 && base[start + 2] == 0x79 && base[start + 3] == 0x6C && base[start + 4] == 0x65 { return "style" }
                if base[start + 1] == 0x77 && base[start + 2] == 0x69 && base[start + 3] == 0x70 && base[start + 4] == 0x65 { return "swipe" }
                if base[start + 1] == 0x77 && base[start + 2] == 0x69 && base[start + 3] == 0x66 && base[start + 4] == 0x74 { return "swift" }
            case 0x6C:
                if base[start + 1] == 0x69 && base[start + 2] == 0x6E && base[start + 3] == 0x65 && base[start + 4] == 0x73 { return "lines" }
                if base[start + 1] == 0x61 && base[start + 2] == 0x62 && base[start + 3] == 0x65 && base[start + 4] == 0x6C { return "label" }
            case 0x69:
                if base[start + 1] == 0x6D && base[start + 2] == 0x61 && base[start + 3] == 0x67 && base[start + 4] == 0x65 { return "image" }
                if base[start + 1] == 0x6E && base[start + 2] == 0x62 && base[start + 3] == 0x6F && base[start + 4] == 0x78 { return "inbox" }
            case 0x74:
                if base[start + 1] == 0x69 && base[start + 2] == 0x74 && base[start + 3] == 0x6C && base[start + 4] == 0x65 { return "title" }
            case 0x66:
                if base[start + 1] == 0x61 && base[start + 2] == 0x6C && base[start + 3] == 0x73 && base[start + 4] == 0x65 { return "false" }
                if base[start + 1] == 0x69 && base[start + 2] == 0x65 && base[start + 3] == 0x6C && base[start + 4] == 0x64 { return "field" }
            case 0x70:
                if base[start + 1] == 0x72 && base[start + 2] == 0x6F && base[start + 3] == 0x70 && base[start + 4] == 0x73 { return "props" }
            case 0x71:
                if base[start + 1] == 0x75 && base[start + 2] == 0x65 && base[start + 3] == 0x72 && base[start + 4] == 0x79 { return "query" }
            default: break
            }
        case 6:
            switch base[start] {
            case 0x73:
                if base[start + 1] == 0x70 && base[start + 2] == 0x61 && base[start + 3] == 0x63 && base[start + 4] == 0x65 && base[start + 5] == 0x72 { return "spacer" }
                if base[start + 1] == 0x63 && base[start + 2] == 0x72 && base[start + 3] == 0x65 && base[start + 4] == 0x65 && base[start + 5] == 0x6E { return "screen" }
                if base[start + 1] == 0x74 && base[start + 2] == 0x72 && base[start + 3] == 0x69 && base[start + 4] == 0x6E && base[start + 5] == 0x67 { return "string" }
            case 0x61:
                if base[start + 1] == 0x63 && base[start + 2] == 0x63 && base[start + 3] == 0x65 && base[start + 4] == 0x6E && base[start + 5] == 0x74 { return "accent" }
            case 0x62:
                if base[start + 1] == 0x75 && base[start + 2] == 0x74 && base[start + 3] == 0x74 && base[start + 4] == 0x6F && base[start + 5] == 0x6E { return "button" }
                if base[start + 1] == 0x6F && base[start + 2] == 0x74 && base[start + 3] == 0x74 && base[start + 4] == 0x6F && base[start + 5] == 0x6D { return "bottom" }
            case 0x72:
                if base[start + 1] == 0x65 && base[start + 2] == 0x63 && base[start + 3] == 0x6F && base[start + 4] == 0x72 && base[start + 5] == 0x64 { return "record" }
            case 0x6D:
                if base[start + 1] == 0x65 && base[start + 2] == 0x6D && base[start + 3] == 0x62 && base[start + 4] == 0x65 && base[start + 5] == 0x72 { return "member" }
            case 0x74:
                if base[start + 1] == 0x68 && base[start + 2] == 0x72 && base[start + 3] == 0x65 && base[start + 4] == 0x61 && base[start + 5] == 0x64 { return "thread" }
            case 0x6C:
                if base[start + 1] == 0x65 && base[start + 2] == 0x74 && base[start + 3] == 0x74 && base[start + 4] == 0x65 && base[start + 5] == 0x72 { return "letter" }
            default: break
            }
        case 7:
            switch base[start] {
            case 0x61:
                if base[start + 1] == 0x72 && base[start + 2] == 0x63 && base[start + 3] == 0x68
                    && base[start + 4] == 0x69 && base[start + 5] == 0x76 && base[start + 6] == 0x65 { return "archive" }
            case 0x63:
                if base[start + 1] == 0x61 && base[start + 2] == 0x70 && base[start + 3] == 0x74
                    && base[start + 4] == 0x69 && base[start + 5] == 0x6F && base[start + 6] == 0x6E { return "caption" }
            case 0x73:
                if base[start + 1] == 0x65 && base[start + 2] == 0x63 && base[start + 3] == 0x74
                    && base[start + 4] == 0x69 && base[start + 5] == 0x6F && base[start + 6] == 0x6E { return "section" }
            case 0x6C:
                if base[start + 1] == 0x65 && base[start + 2] == 0x61 && base[start + 3] == 0x64
                    && base[start + 4] == 0x69 && base[start + 5] == 0x6E && base[start + 6] == 0x67 { return "leading" }
            case 0x72:
                if base[start + 1] == 0x65 && base[start + 2] == 0x66 && base[start + 3] == 0x72
                    && base[start + 4] == 0x65 && base[start + 5] == 0x73 && base[start + 6] == 0x68 { return "refresh" }
                if base[start + 1] == 0x65 && base[start + 2] == 0x70 && base[start + 3] == 0x6C
                    && base[start + 4] == 0x61 && base[start + 5] == 0x63 && base[start + 6] == 0x65 { return "replace" }
            case 0x74:
                if base[start + 1] == 0x6F && base[start + 2] == 0x6F && base[start + 3] == 0x6C
                    && base[start + 4] == 0x62 && base[start + 5] == 0x61 && base[start + 6] == 0x72 { return "toolbar" }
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
            case 0x70:
                if base[start + 1] == 0x6F && base[start + 2] == 0x73 && base[start + 3] == 0x69
                    && base[start + 4] == 0x74 && base[start + 5] == 0x69 && base[start + 6] == 0x6F && base[start + 7] == 0x6E { return "position" }
            case 0x73:
                if base[start + 1] == 0x65 && base[start + 2] == 0x6C && base[start + 3] == 0x65
                    && base[start + 4] == 0x63 && base[start + 5] == 0x74 && base[start + 6] == 0x65 && base[start + 7] == 0x64 { return "selected" }
            default: break
            }
        case 9:
            if base[start] == 0x73 && base[start + 1] == 0x65 && base[start + 2] == 0x63 && base[start + 3] == 0x6F
                && base[start + 4] == 0x6E && base[start + 5] == 0x64 && base[start + 6] == 0x61 && base[start + 7] == 0x72 && base[start + 8] == 0x79 { return "secondary" }
        case 10:
            if base[start] == 0x68 && base[start + 1] == 0x6F && base[start + 2] == 0x72 && base[start + 3] == 0x69
                && base[start + 4] == 0x7A && base[start + 5] == 0x6F && base[start + 6] == 0x6E && base[start + 7] == 0x74
                && base[start + 8] == 0x61 && base[start + 9] == 0x6C { return "horizontal" }
            if base[start] == 0x6E && base[start + 1] == 0x61 && base[start + 2] == 0x76 && base[start + 3] == 0x69
                && base[start + 4] == 0x67 && base[start + 5] == 0x61 && base[start + 6] == 0x74 && base[start + 7] == 0x69
                && base[start + 8] == 0x6F && base[start + 9] == 0x6E { return "navigation" }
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

    mutating func parseEscapedString(from start: Int) throws -> String {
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
    mutating func advanceUTF8Sequence() throws {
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
}
