struct PropsKeyedContainer<Key: CodingKey>: KeyedDecodingContainerProtocol {
    let props: Props
    let path: PropsPath
    let hasNonValueMaps: Bool
    let valuesCanBeShadowed: Bool

    init(props: Props, path: PropsPath) {
        self.props = props
        self.path = path
        let hasOther = !props.nestedObjects.isEmpty || !props.lists.isEmpty || !props.scalarLists.isEmpty
        self.hasNonValueMaps = hasOther
        if !hasOther || props.values.isEmpty {
            self.valuesCanBeShadowed = false
        } else if props.nestedObjects.count + props.lists.count + props.scalarLists.count > 16 {
            self.valuesCanBeShadowed = true
        } else {
            self.valuesCanBeShadowed =
                props.scalarLists.keys.contains { props.values.index(forKey: $0) != nil }
                || props.lists.keys.contains { props.values.index(forKey: $0) != nil }
                || props.nestedObjects.keys.contains { props.values.index(forKey: $0) != nil }
        }
    }

    var codingPath: [any CodingKey] { path.asArray }

    var allKeys: [Key] {
        if !hasNonValueMaps {
            return props.values.keys.compactMap(Key.init(stringValue:))
        }
        let total = props.values.count + props.nestedObjects.count + props.lists.count + props.scalarLists.count
        var seen = Set<String>()
        seen.reserveCapacity(total)
        var keys: [Key] = []
        keys.reserveCapacity(total)
        func appendKeys<S: Sequence>(_ names: S) where S.Element == String {
            for name in names where seen.insert(name).inserted {
                if let key = Key(stringValue: name) { keys.append(key) }
            }
        }
        appendKeys(props.scalarLists.keys)
        appendKeys(props.lists.keys)
        appendKeys(props.nestedObjects.keys)
        appendKeys(props.values.keys)
        return keys
    }

    func contains(_ key: Key) -> Bool {
        let name = key.stringValue
        if !props.values.isEmpty, props.values.index(forKey: name) != nil { return true }
        if hasNonValueMaps {
            if !props.nestedObjects.isEmpty, props.nestedObjects.index(forKey: name) != nil { return true }
            if !props.lists.isEmpty, props.lists.index(forKey: name) != nil { return true }
            if !props.scalarLists.isEmpty, props.scalarLists.index(forKey: name) != nil { return true }
        }
        return false
    }

    func decodeNil(forKey key: Key) throws -> Bool {
        guard contains(key) else {
            throw DecodingError.keyNotFound(
                key,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "No value associated with key \(key) (\"\(key.stringValue)\")."
                )
            )
        }
        return false
    }

    @inline(__always)
    private func node(for name: String) -> PropsNode? {
        if !valuesCanBeShadowed {
            if !props.values.isEmpty, let value = props.values[name] {
                return .value(value)
            }
            if !hasNonValueMaps {
                return nil
            }
        }
        if !props.scalarLists.isEmpty, let scalars = props.scalarLists[name] {
            return .scalarList(scalars)
        }
        if !props.lists.isEmpty, let records = props.lists[name] {
            return .recordList(records)
        }
        if !props.nestedObjects.isEmpty, let nested = props.nestedObjects[name] {
            return .object(nested)
        }
        if valuesCanBeShadowed, !props.values.isEmpty, let value = props.values[name] {
            return .value(value)
        }
        return nil
    }

    @inline(__always)
    private func scalarValue(for key: Key, expectedType: Any.Type) throws -> Props.Value {
        guard let value = try scalarValueIfPresent(for: key, expectedType: expectedType) else {
            throw DecodingError.keyNotFound(
                key,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "No value associated with key \(key) (\"\(key.stringValue)\")."
                )
            )
        }
        return value
    }

    @inline(__always)
    private func scalarValueIfPresent(for key: Key, expectedType: Any.Type) throws -> Props.Value? {
        guard let found = node(for: key.stringValue) else {
            return nil
        }
        guard case let .value(value) = found else {
            throw PropsDecoder.nonValueDecodeError(for: expectedType, node: found, path: path.appending(key))
        }
        return value
    }

    @inline(__always)
    private func decodeNode<T: Decodable>(_ type: T.Type, from found: PropsNode, forKey key: Key) throws -> T {
        if case let .value(val) = found {
            return try PropsDecoder.decodeValue(type, from: val, path: { path.appending(key) })
        }
        return try PropsDecoder.decode(type, from: found, path: path.appending(key))
    }

    func decode(_ type: Bool.Type, forKey key: Key) throws -> Bool {
        let val = try scalarValue(for: key, expectedType: Bool.self)
        return try PropsDecoder.decodeBool(val, path: { path.appending(key) })
    }

    func decode(_ type: String.Type, forKey key: Key) throws -> String {
        let val = try scalarValue(for: key, expectedType: String.self)
        return try PropsDecoder.decodeString(val, path: { path.appending(key) })
    }

    func decode(_ type: Double.Type, forKey key: Key) throws -> Double {
        let val = try scalarValue(for: key, expectedType: Double.self)
        return try PropsDecoder.decodeDouble(val, path: { path.appending(key) })
    }

    func decode(_ type: Float.Type, forKey key: Key) throws -> Float {
        let val = try scalarValue(for: key, expectedType: Float.self)
        return try PropsDecoder.decodeFloat(val, path: { path.appending(key) })
    }

    func decode(_ type: Int.Type, forKey key: Key) throws -> Int {
        let val = try scalarValue(for: key, expectedType: Int.self)
        return try PropsDecoder.decodeInt(val, path: { path.appending(key) })
    }

    @inline(__always)
    private func decodeInteger<T: FixedWidthInteger>(_ type: T.Type, forKey key: Key) throws -> T {
        let val = try scalarValue(for: key, expectedType: type)
        return try PropsDecoder.decodeFixedWidthInteger(type, from: val, path: { path.appending(key) })
    }

    func decode(_ type: Int8.Type, forKey key: Key) throws -> Int8 { try decodeInteger(Int8.self, forKey: key) }
    func decode(_ type: Int16.Type, forKey key: Key) throws -> Int16 { try decodeInteger(Int16.self, forKey: key) }
    func decode(_ type: Int32.Type, forKey key: Key) throws -> Int32 { try decodeInteger(Int32.self, forKey: key) }
    func decode(_ type: Int64.Type, forKey key: Key) throws -> Int64 { try decodeInteger(Int64.self, forKey: key) }
    func decode(_ type: UInt.Type, forKey key: Key) throws -> UInt { try decodeInteger(UInt.self, forKey: key) }
    func decode(_ type: UInt8.Type, forKey key: Key) throws -> UInt8 { try decodeInteger(UInt8.self, forKey: key) }
    func decode(_ type: UInt16.Type, forKey key: Key) throws -> UInt16 { try decodeInteger(UInt16.self, forKey: key) }
    func decode(_ type: UInt32.Type, forKey key: Key) throws -> UInt32 { try decodeInteger(UInt32.self, forKey: key) }
    func decode(_ type: UInt64.Type, forKey key: Key) throws -> UInt64 { try decodeInteger(UInt64.self, forKey: key) }

    func decode<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T {
        let name = key.stringValue
        guard let found = node(for: name) else {
            throw DecodingError.keyNotFound(
                key,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "No value associated with key \(key) (\"\(name)\")."
                )
            )
        }
        return try decodeNode(type, from: found, forKey: key)
    }

    func decodeIfPresent(_ type: Bool.Type, forKey key: Key) throws -> Bool? {
        guard let val = try scalarValueIfPresent(for: key, expectedType: Bool.self) else { return nil }
        return try PropsDecoder.decodeBool(val, path: { path.appending(key) })
    }

    func decodeIfPresent(_ type: String.Type, forKey key: Key) throws -> String? {
        guard let val = try scalarValueIfPresent(for: key, expectedType: String.self) else { return nil }
        return try PropsDecoder.decodeString(val, path: { path.appending(key) })
    }

    func decodeIfPresent(_ type: Double.Type, forKey key: Key) throws -> Double? {
        guard let val = try scalarValueIfPresent(for: key, expectedType: Double.self) else { return nil }
        return try PropsDecoder.decodeDouble(val, path: { path.appending(key) })
    }

    func decodeIfPresent(_ type: Float.Type, forKey key: Key) throws -> Float? {
        guard let val = try scalarValueIfPresent(for: key, expectedType: Float.self) else { return nil }
        return try PropsDecoder.decodeFloat(val, path: { path.appending(key) })
    }

    func decodeIfPresent(_ type: Int.Type, forKey key: Key) throws -> Int? {
        guard let val = try scalarValueIfPresent(for: key, expectedType: Int.self) else { return nil }
        return try PropsDecoder.decodeInt(val, path: { path.appending(key) })
    }

    @inline(__always)
    private func decodeIntegerIfPresent<T: FixedWidthInteger>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard let val = try scalarValueIfPresent(for: key, expectedType: type) else { return nil }
        return try PropsDecoder.decodeFixedWidthInteger(type, from: val, path: { path.appending(key) })
    }

    func decodeIfPresent(_ type: Int8.Type, forKey key: Key) throws -> Int8? { try decodeIntegerIfPresent(Int8.self, forKey: key) }
    func decodeIfPresent(_ type: Int16.Type, forKey key: Key) throws -> Int16? { try decodeIntegerIfPresent(Int16.self, forKey: key) }
    func decodeIfPresent(_ type: Int32.Type, forKey key: Key) throws -> Int32? { try decodeIntegerIfPresent(Int32.self, forKey: key) }
    func decodeIfPresent(_ type: Int64.Type, forKey key: Key) throws -> Int64? { try decodeIntegerIfPresent(Int64.self, forKey: key) }
    func decodeIfPresent(_ type: UInt.Type, forKey key: Key) throws -> UInt? { try decodeIntegerIfPresent(UInt.self, forKey: key) }
    func decodeIfPresent(_ type: UInt8.Type, forKey key: Key) throws -> UInt8? { try decodeIntegerIfPresent(UInt8.self, forKey: key) }
    func decodeIfPresent(_ type: UInt16.Type, forKey key: Key) throws -> UInt16? { try decodeIntegerIfPresent(UInt16.self, forKey: key) }
    func decodeIfPresent(_ type: UInt32.Type, forKey key: Key) throws -> UInt32? { try decodeIntegerIfPresent(UInt32.self, forKey: key) }
    func decodeIfPresent(_ type: UInt64.Type, forKey key: Key) throws -> UInt64? { try decodeIntegerIfPresent(UInt64.self, forKey: key) }

    func decodeIfPresent<T: Decodable>(_ type: T.Type, forKey key: Key) throws -> T? {
        guard let found = node(for: key.stringValue) else { return nil }
        return try decodeNode(type, from: found, forKey: key)
    }

    func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type,
        forKey key: Key
    ) throws -> KeyedDecodingContainer<NestedKey> {
        let name = key.stringValue
        guard let found = node(for: name) else {
            throw DecodingError.keyNotFound(
                key,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Cannot get nested keyed container -- no value found for key \(key) (\"\(name)\")."
                )
            )
        }
        return try PropsDecoder(node: found, path: path.appending(key)).container(keyedBy: type)
    }

    func nestedUnkeyedContainer(forKey key: Key) throws -> any UnkeyedDecodingContainer {
        let name = key.stringValue
        guard let found = node(for: name) else {
            throw DecodingError.keyNotFound(
                key,
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "Cannot get nested unkeyed container -- no value found for key \(key) (\"\(name)\")."
                )
            )
        }
        return try PropsDecoder(node: found, path: path.appending(key)).unkeyedContainer()
    }

    func superDecoder() throws -> any Decoder {
        makeSuperDecoder(forKey: PropsCodingKey.super)
    }

    func superDecoder(forKey key: Key) throws -> any Decoder {
        makeSuperDecoder(forKey: key)
    }

    private func makeSuperDecoder(forKey key: any CodingKey) -> any Decoder {
        let found = node(for: key.stringValue) ?? .null
        return PropsDecoder(node: found, path: path.appending(key))
    }
}

struct PropsUnkeyedContainer: UnkeyedDecodingContainer {
    enum Storage {
        case records([Props])
        case scalars([Props.Value])

        var count: Int {
            switch self {
            case let .records(records): records.count
            case let .scalars(scalars): scalars.count
            }
        }
    }

    let storage: Storage
    let path: PropsPath
    var currentIndex: Int = 0

    var codingPath: [any CodingKey] { path.asArray }
    var count: Int? { storage.count }
    var isAtEnd: Bool { currentIndex >= storage.count }

    @inline(__always)
    private func nextScalar(expectedType: Any.Type) throws -> Props.Value {
        guard !isAtEnd else {
            throw DecodingError.valueNotFound(
                expectedType,
                DecodingError.Context(
                    codingPath: path.appending(IndexKey(currentIndex)).asArray,
                    debugDescription: "Unkeyed container is at end."
                )
            )
        }
        guard case let .scalars(scalars) = storage else {
            throw DecodingError.typeMismatch(
                expectedType,
                DecodingError.Context(
                    codingPath: path.appending(IndexKey(currentIndex)).asArray,
                    debugDescription: "Expected to decode \(expectedType) but found object instead."
                )
            )
        }
        return scalars[currentIndex]
    }

    mutating func decodeNil() throws -> Bool {
        guard !isAtEnd else {
            throw DecodingError.valueNotFound(
                Any?.self,
                DecodingError.Context(
                    codingPath: path.appending(IndexKey(currentIndex)).asArray,
                    debugDescription: "Unkeyed container is at end."
                )
            )
        }
        return false
    }

    mutating func decode(_ type: Bool.Type) throws -> Bool {
        let idx = currentIndex
        let val = try nextScalar(expectedType: Bool.self)
        let result = try PropsDecoder.decodeBool(val, path: { path.appending(IndexKey(idx)) })
        currentIndex = idx + 1
        return result
    }

    mutating func decode(_ type: String.Type) throws -> String {
        let idx = currentIndex
        let val = try nextScalar(expectedType: String.self)
        let result = try PropsDecoder.decodeString(val, path: { path.appending(IndexKey(idx)) })
        currentIndex = idx + 1
        return result
    }

    mutating func decode(_ type: Double.Type) throws -> Double {
        let idx = currentIndex
        let val = try nextScalar(expectedType: Double.self)
        let result = try PropsDecoder.decodeDouble(val, path: { path.appending(IndexKey(idx)) })
        currentIndex = idx + 1
        return result
    }

    mutating func decode(_ type: Float.Type) throws -> Float {
        let idx = currentIndex
        let val = try nextScalar(expectedType: Float.self)
        let result = try PropsDecoder.decodeFloat(val, path: { path.appending(IndexKey(idx)) })
        currentIndex = idx + 1
        return result
    }

    mutating func decode(_ type: Int.Type) throws -> Int {
        let idx = currentIndex
        let val = try nextScalar(expectedType: Int.self)
        let result = try PropsDecoder.decodeInt(val, path: { path.appending(IndexKey(idx)) })
        currentIndex = idx + 1
        return result
    }

    @inline(__always)
    private mutating func decodeInteger<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let idx = currentIndex
        let val = try nextScalar(expectedType: type)
        let result = try PropsDecoder.decodeFixedWidthInteger(type, from: val, path: { path.appending(IndexKey(idx)) })
        currentIndex = idx + 1
        return result
    }

    mutating func decode(_ type: Int8.Type) throws -> Int8 { try decodeInteger(Int8.self) }
    mutating func decode(_ type: Int16.Type) throws -> Int16 { try decodeInteger(Int16.self) }
    mutating func decode(_ type: Int32.Type) throws -> Int32 { try decodeInteger(Int32.self) }
    mutating func decode(_ type: Int64.Type) throws -> Int64 { try decodeInteger(Int64.self) }
    mutating func decode(_ type: UInt.Type) throws -> UInt { try decodeInteger(UInt.self) }
    mutating func decode(_ type: UInt8.Type) throws -> UInt8 { try decodeInteger(UInt8.self) }
    mutating func decode(_ type: UInt16.Type) throws -> UInt16 { try decodeInteger(UInt16.self) }
    mutating func decode(_ type: UInt32.Type) throws -> UInt32 { try decodeInteger(UInt32.self) }
    mutating func decode(_ type: UInt64.Type) throws -> UInt64 { try decodeInteger(UInt64.self) }

    mutating func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let idx = currentIndex
        guard idx < storage.count else {
            throw DecodingError.valueNotFound(
                type,
                DecodingError.Context(
                    codingPath: path.appending(IndexKey(idx)).asArray,
                    debugDescription: "Unkeyed container is at end."
                )
            )
        }
        let result: T
        switch storage {
        case let .records(records):
            let childPath = path.appending(IndexKey(idx))
            result = try PropsDecoder.decode(type, from: .object(records[idx]), path: childPath)
        case let .scalars(scalars):
            result = try PropsDecoder.decodeValue(type, from: scalars[idx], path: { path.appending(IndexKey(idx)) })
        }
        currentIndex = idx + 1
        return result
    }

    @inline(__always)
    private func elementNode(at index: Int) -> PropsNode {
        switch storage {
        case let .records(records):
            return .object(records[index])
        case let .scalars(scalars):
            return .value(scalars[index])
        }
    }

    mutating func nestedContainer<NestedKey: CodingKey>(
        keyedBy type: NestedKey.Type
    ) throws -> KeyedDecodingContainer<NestedKey> {
        let idx = currentIndex
        guard idx < storage.count else {
            throw DecodingError.valueNotFound(
                KeyedDecodingContainer<NestedKey>.self,
                DecodingError.Context(
                    codingPath: path.appending(IndexKey(idx)).asArray,
                    debugDescription: "Cannot get nested keyed container -- unkeyed container is at end."
                )
            )
        }
        let childPath = path.appending(IndexKey(idx))
        let container = try PropsDecoder(node: elementNode(at: idx), path: childPath).container(keyedBy: type)
        currentIndex = idx + 1
        return container
    }

    mutating func nestedUnkeyedContainer() throws -> any UnkeyedDecodingContainer {
        let idx = currentIndex
        guard idx < storage.count else {
            throw DecodingError.valueNotFound(
                (any UnkeyedDecodingContainer).self,
                DecodingError.Context(
                    codingPath: path.appending(IndexKey(idx)).asArray,
                    debugDescription: "Cannot get nested unkeyed container -- unkeyed container is at end."
                )
            )
        }
        let childPath = path.appending(IndexKey(idx))
        let container = try PropsDecoder(node: elementNode(at: idx), path: childPath).unkeyedContainer()
        currentIndex = idx + 1
        return container
    }

    mutating func superDecoder() throws -> any Decoder {
        let idx = currentIndex
        guard idx < storage.count else {
            throw DecodingError.valueNotFound(
                (any Decoder).self,
                DecodingError.Context(
                    codingPath: path.appending(IndexKey(idx)).asArray,
                    debugDescription: "Cannot get superDecoder() -- unkeyed container is at end."
                )
            )
        }
        let childPath = path.appending(IndexKey(idx))
        let decoder = PropsDecoder(node: elementNode(at: idx), path: childPath)
        currentIndex = idx + 1
        return decoder
    }
}
