import Foundation

extension Props.Value {
    var wireTypeDescription: String {
        switch type {
        case "bool": "bool"
        case "int": "int"
        case "float": "float"
        default: "string"
        }
    }
}

enum PropsNode {
    case object(Props)
    case recordList([Props])
    case scalarList([Props.Value])
    case value(Props.Value)
    case null

    var typeDescription: String {
        switch self {
        case .object: "object"
        case .recordList, .scalarList: "array"
        case let .value(val): val.wireTypeDescription
        case .null: "null"
        }
    }
}

struct PropsCodingKey: CodingKey, Sendable {
    let stringValue: String
    let intValue: Int?

    static let `super` = PropsCodingKey(stringValue: "super")

    init(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = "Index \(intValue)"
        self.intValue = intValue
    }
}

struct IndexKey: CodingKey, Sendable {
    let index: Int

    var stringValue: String { "Index \(index)" }
    var intValue: Int? { index }

    init(_ index: Int) {
        self.index = index
    }

    init?(stringValue: String) {
        nil
    }

    init?(intValue: Int) {
        self.index = intValue
    }
}

enum PropsPath {
    case empty
    case one(any CodingKey)
    case two(any CodingKey, any CodingKey)
    case three(any CodingKey, any CodingKey, any CodingKey)
    case array([any CodingKey])

    @inline(__always)
    func appending(_ key: any CodingKey) -> PropsPath {
        switch self {
        case .empty:
            return .one(key)
        case let .one(k0):
            return .two(k0, key)
        case let .two(k0, k1):
            return .three(k0, k1, key)
        case let .three(k0, k1, k2):
            return .array([k0, k1, k2, key])
        case let .array(keys):
            var next = keys
            next.append(key)
            return .array(next)
        }
    }

    var asArray: [any CodingKey] {
        switch self {
        case .empty: []
        case let .one(k0): [k0]
        case let .two(k0, k1): [k0, k1]
        case let .three(k0, k1, k2): [k0, k1, k2]
        case let .array(keys): keys
        }
    }

    func errorPath() -> String {
        var result = ""
        func appendKey(_ key: any CodingKey) {
            if let indexKey = key as? IndexKey {
                result.append("[\(indexKey.index)]")
            } else {
                if !result.isEmpty {
                    result.append(".")
                }
                result.append(key.stringValue)
            }
        }
        switch self {
        case .empty:
            break
        case let .one(k0):
            appendKey(k0)
        case let .two(k0, k1):
            appendKey(k0)
            appendKey(k1)
        case let .three(k0, k1, k2):
            appendKey(k0)
            appendKey(k1)
            appendKey(k2)
        case let .array(keys):
            for key in keys {
                appendKey(key)
            }
        }
        return result
    }
}

struct PropsDecoder: Decoder {
    let node: PropsNode
    let path: PropsPath

    var codingPath: [any CodingKey] { path.asArray }
    var userInfo: [CodingUserInfoKey: Any] { [:] }

    func container<Key: CodingKey>(keyedBy type: Key.Type) throws -> KeyedDecodingContainer<Key> {
        switch node {
        case let .object(props):
            return KeyedDecodingContainer(PropsKeyedContainer<Key>(props: props, path: path))
        case .null:
            throw DecodingError.valueNotFound(
                KeyedDecodingContainer<Key>.self,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Cannot get keyed decoding container -- found null value instead."
                )
            )
        default:
            if case let .value(val) = node {
                try Self.validateWireValue(val, path: { path })
            }
            throw DecodingError.typeMismatch(
                [String: Any].self,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Expected to decode Dictionary<String, Any> but found \(node.typeDescription) instead."
                )
            )
        }
    }

    func unkeyedContainer() throws -> any UnkeyedDecodingContainer {
        switch node {
        case let .recordList(records):
            return PropsUnkeyedContainer(storage: .records(records), path: path)
        case let .scalarList(scalars):
            return PropsUnkeyedContainer(storage: .scalars(scalars), path: path)
        case .null:
            throw DecodingError.valueNotFound(
                (any UnkeyedDecodingContainer).self,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Cannot get unkeyed decoding container -- found null value instead."
                )
            )
        default:
            if case let .value(val) = node {
                try Self.validateWireValue(val, path: { path })
            }
            throw DecodingError.typeMismatch(
                [Any].self,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Expected to decode Array<Any> but found \(node.typeDescription) instead."
                )
            )
        }
    }

    func singleValueContainer() throws -> any SingleValueDecodingContainer {
        PropsSingleValueContainer(node: node, path: path)
    }

    @inline(__always)
    static func decode<T: Decodable>(_ type: T.Type, from node: PropsNode, path: PropsPath) throws -> T {
        if case let .value(val) = node {
            return try decodeValue(type, from: val, path: { path })
        }
        if type == Data.self {
            return try decodeData(from: node, path: path) as! T
        }
        if isScalarOnlyType(type) {
            throw nonValueDecodeError(for: type, node: node, path: path)
        }
        return try T(from: PropsDecoder(node: node, path: path))
    }

    @inline(__always)
    static func decodeValue<T: Decodable>(
        _ type: T.Type,
        from value: Props.Value,
        path: () -> PropsPath
    ) throws -> T {
        if type == String.self {
            return try decodeString(value, path: path) as! T
        }
        if type == Int.self {
            return try decodeInt(value, path: path) as! T
        }
        if type == Double.self {
            return try decodeDouble(value, path: path) as! T
        }
        if type == Bool.self {
            return try decodeBool(value, path: path) as! T
        }
        if type == Date.self {
            return try decodeDate(value, path: path) as! T
        }
        if type == Float.self {
            return try decodeFloat(value, path: path) as! T
        }
        if type == URL.self {
            return try decodeURL(value, path: path) as! T
        }
        if type == UUID.self {
            return try decodeUUID(value, path: path) as! T
        }
        if type == Decimal.self {
            return try decodeDecimal(value, path: path) as! T
        }
        if type == Data.self {
            return try decodeData(from: .value(value), path: path()) as! T
        }
        return try T(from: PropsDecoder(node: .value(value), path: path()))
    }

    @inline(__always)
    private static func isScalarOnlyType(_ type: Any.Type) -> Bool {
        type == Date.self
            || type == URL.self
            || type == UUID.self
            || type == Decimal.self
            || type == String.self
            || type == Int.self
            || type == Double.self
            || type == Bool.self
            || type == Float.self
    }

    @inline(never)
    static func nonValueDecodeError(for type: Any.Type, node: PropsNode, path: PropsPath) -> DecodingError {
        if case .null = node {
            return DecodingError.valueNotFound(
                type,
                DecodingError.Context(
                    codingPath: path.asArray,
                    debugDescription: "Expected \(type) value but found null instead."
                )
            )
        }
        return DecodingError.typeMismatch(
            type,
            DecodingError.Context(
                codingPath: path.asArray,
                debugDescription: "Expected to decode \(type) but found \(node.typeDescription) instead."
            )
        )
    }

    @inline(__always)
    static func decodeScalarNode<R>(
        _ type: R.Type,
        from node: PropsNode,
        path: PropsPath,
        _ parse: (Props.Value) throws -> R
    ) throws -> R {
        switch node {
        case let .value(val):
            return try parse(val)
        default:
            throw nonValueDecodeError(for: type, node: node, path: path)
        }
    }

    @inline(__always)
    static func decodeString(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> String {
        switch value.type {
        case "string", "date", "":
            return value.text
        case "bool", "int", "float":
            try validateWireValue(value, path: path)
            throw typeMismatch(String.self, value: value, codingPath: path().asArray)
        default:
            return value.text
        }
    }

    @inline(__always)
    static func decodeBool(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> Bool {
        if value.type == "bool" {
            return try Props.parseBool(value.text, name: path().errorPath())
        }
        try validateWireValue(value, path: path)
        throw typeMismatch(Bool.self, value: value, codingPath: path().asArray)
    }

    @inline(__always)
    static func decodeInt(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> Int {
        if value.type == "int" {
            return try Props.parseInt(value.text, name: path().errorPath())
        }
        return try decodeFixedWidthIntegerSlow(Int.self, from: value, path: path)
    }

    @inline(__always)
    static func decodeFixedWidthInteger<T: FixedWidthInteger>(
        _ type: T.Type,
        from value: Props.Value,
        path: () -> PropsPath
    ) throws -> T {
        if value.type == "int" {
            let parsed = try Props.parseInt(value.text, name: path().errorPath())
            guard let exact = T(exactly: parsed) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: path().asArray,
                        debugDescription: "Parsed number <\(value.text)> does not fit in \(T.self)."
                    )
                )
            }
            return exact
        }
        return try decodeFixedWidthIntegerSlow(type, from: value, path: path)
    }

    @inline(never)
    static func decodeFixedWidthIntegerSlow<T: FixedWidthInteger>(
        _ type: T.Type,
        from value: Props.Value,
        path: () -> PropsPath
    ) throws -> T {
        if value.type == "float" {
            let parsed = try Props.parseFloat(value.text, name: path().errorPath())
            guard let exact = T(exactly: parsed) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: path().asArray,
                        debugDescription: "Parsed number <\(value.text)> does not fit in \(T.self)."
                    )
                )
            }
            return exact
        }
        try validateWireValue(value, path: path)
        throw typeMismatch(T.self, value: value, codingPath: path().asArray)
    }

    @inline(__always)
    static func decodeDouble(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> Double {
        if value.type == "float" {
            return try Props.parseFloat(value.text, name: path().errorPath())
        }
        if value.type == "int" {
            return Double(try Props.parseInt(value.text, name: path().errorPath()))
        }
        try validateWireValue(value, path: path)
        throw typeMismatch(Double.self, value: value, codingPath: path().asArray)
    }

    @inline(__always)
    static func decodeFloat(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> Float {
        if value.type == "float" {
            let parsed = try Props.parseFloat(value.text, name: path().errorPath())
            let result = Float(parsed)
            guard result.isFinite, result != 0 || parsed == 0 else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: path().asArray,
                        debugDescription: "Parsed number <\(value.text)> does not fit in Float."
                    )
                )
            }
            return result
        }
        if value.type == "int" {
            return Float(try Props.parseInt(value.text, name: path().errorPath()))
        }
        try validateWireValue(value, path: path)
        throw typeMismatch(Float.self, value: value, codingPath: path().asArray)
    }

    @inline(__always)
    static func decodeDate(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> Date {
        let raw = try decodeString(value, path: path)
        guard let parsed = Moment.date(raw) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: path().asArray,
                    debugDescription: "Invalid ISO 8601 date: \(raw)"
                )
            )
        }
        return parsed
    }

    @inline(__always)
    static func decodeURL(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> URL {
        let raw = try decodeString(value, path: path)
        guard let url = URL(string: raw) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: path().asArray,
                    debugDescription: "Invalid URL string."
                )
            )
        }
        return url
    }

    @inline(__always)
    static func decodeUUID(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> UUID {
        let raw = try decodeString(value, path: path)
        guard let uuid = UUID(uuidString: raw) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: path().asArray,
                    debugDescription: "Attempted to decode UUID from invalid UUID string."
                )
            )
        }
        return uuid
    }

    @inline(__always)
    static func decodeDecimal(
        _ value: Props.Value,
        path: () -> PropsPath
    ) throws -> Decimal {
        if value.type == "float" {
            let parsed = try Props.parseFloat(value.text, name: path().errorPath())
            let decimal: Decimal
            if value.text.utf8.contains(where: { $0 == UInt8(ascii: "x") || $0 == UInt8(ascii: "X") }) {
                decimal = Decimal(parsed)
            } else {
                decimal = Decimal(string: value.text, locale: nil) ?? Decimal(parsed)
            }
            guard !decimal.isNaN else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: path().asArray,
                        debugDescription: "Parsed number <\(value.text)> does not fit in Decimal."
                    )
                )
            }
            return decimal
        }
        if value.type == "int" {
            return Decimal(try Props.parseInt(value.text, name: path().errorPath()))
        }
        try validateWireValue(value, path: path)
        throw typeMismatch(Decimal.self, value: value, codingPath: path().asArray)
    }

    static func decodeData(from node: PropsNode, path: PropsPath) throws -> Data {
        switch node {
        case let .value(value):
            let raw = try decodeString(value, path: { path })
            guard let data = Data(base64Encoded: raw) else {
                throw DecodingError.dataCorrupted(
                    DecodingError.Context(
                        codingPath: path.asArray,
                        debugDescription: "Encountered Data is not valid Base64."
                    )
                )
            }
            return data
        case let .scalarList(scalars):
            var bytes = Data()
            bytes.reserveCapacity(scalars.count)
            for index in scalars.indices {
                let byte = try decodeFixedWidthInteger(
                    UInt8.self,
                    from: scalars[index],
                    path: { path.appending(IndexKey(index)) }
                )
                bytes.append(byte)
            }
            return bytes
        case let .recordList(records):
            if records.isEmpty {
                return Data()
            }
            throw nonValueDecodeError(for: UInt8.self, node: .object(records[0]), path: path.appending(IndexKey(0)))
        case .object, .null:
            throw nonValueDecodeError(for: Data.self, node: node, path: path)
        }
    }

    @inline(never)
    static func validateWireValue(_ value: Props.Value, path: () -> PropsPath) throws {
        _ = try Props.wireValue(value, name: path().errorPath())
    }

    @inline(never)
    static func typeMismatch(_ type: Any.Type, value: Props.Value, codingPath: [any CodingKey]) -> DecodingError {
        DecodingError.typeMismatch(
            type,
            DecodingError.Context(
                codingPath: codingPath,
                debugDescription: "Expected to decode \(type) but found \(value.wireTypeDescription) instead."
            )
        )
    }
}

struct PropsSingleValueContainer: SingleValueDecodingContainer {
    let node: PropsNode
    let path: PropsPath

    var codingPath: [any CodingKey] { path.asArray }

    func decodeNil() -> Bool {
        if case .null = node { return true }
        return false
    }

    func decode(_ type: Bool.Type) throws -> Bool {
        try PropsDecoder.decodeScalarNode(Bool.self, from: node, path: path) {
            try PropsDecoder.decodeBool($0, path: { path })
        }
    }

    func decode(_ type: String.Type) throws -> String {
        try PropsDecoder.decodeScalarNode(String.self, from: node, path: path) {
            try PropsDecoder.decodeString($0, path: { path })
        }
    }

    func decode(_ type: Double.Type) throws -> Double {
        try PropsDecoder.decodeScalarNode(Double.self, from: node, path: path) {
            try PropsDecoder.decodeDouble($0, path: { path })
        }
    }

    func decode(_ type: Float.Type) throws -> Float {
        try PropsDecoder.decodeScalarNode(Float.self, from: node, path: path) {
            try PropsDecoder.decodeFloat($0, path: { path })
        }
    }

    func decode(_ type: Int.Type) throws -> Int {
        try PropsDecoder.decodeScalarNode(Int.self, from: node, path: path) {
            try PropsDecoder.decodeInt($0, path: { path })
        }
    }

    @inline(__always)
    private func decodeInteger<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        try PropsDecoder.decodeScalarNode(type, from: node, path: path) {
            try PropsDecoder.decodeFixedWidthInteger(type, from: $0, path: { path })
        }
    }

    func decode(_ type: Int8.Type) throws -> Int8 { try decodeInteger(Int8.self) }
    func decode(_ type: Int16.Type) throws -> Int16 { try decodeInteger(Int16.self) }
    func decode(_ type: Int32.Type) throws -> Int32 { try decodeInteger(Int32.self) }
    func decode(_ type: Int64.Type) throws -> Int64 { try decodeInteger(Int64.self) }
    func decode(_ type: UInt.Type) throws -> UInt { try decodeInteger(UInt.self) }
    func decode(_ type: UInt8.Type) throws -> UInt8 { try decodeInteger(UInt8.self) }
    func decode(_ type: UInt16.Type) throws -> UInt16 { try decodeInteger(UInt16.self) }
    func decode(_ type: UInt32.Type) throws -> UInt32 { try decodeInteger(UInt32.self) }
    func decode(_ type: UInt64.Type) throws -> UInt64 { try decodeInteger(UInt64.self) }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try PropsDecoder.decode(type, from: node, path: path)
    }
}
