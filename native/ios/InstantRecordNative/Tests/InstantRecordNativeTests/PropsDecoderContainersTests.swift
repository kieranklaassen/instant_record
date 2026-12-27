import Foundation
import XCTest
@testable import InstantRecordNative

final class PropsDecoderContainersTests: XCTestCase {
    func testPropsDecodeSupportsAllDecoderContainerTypesAndDynamicDictionaries() throws {
        struct SingleValueTag: Decodable, Equatable {
            let raw: String
            init(from decoder: any Decoder) throws {
                let single = try decoder.singleValueContainer()
                XCTAssertFalse(single.decodeNil())
                raw = try single.decode(String.self)
            }
        }

        struct BasePart: Decodable, Equatable {
            let code: Int
        }

        struct ContainerExercise: Decodable, Equatable {
            let nestedLabel: String
            let unkeyedValues: [Int]
            let unkeyedRecordNames: [String]
            let base: BasePart
            let missingSuperIsNil: Bool
            let absentSuperOptionalString: String?
            let absentSuperRequiredThrewValueNotFound: Bool
            let tag: SingleValueTag
            let hasMissingKey: Bool
            let missingKeyDecodeNilThrewKeyNotFound: Bool
            let presentKeyDecodeNil: Bool
            let presentKeyCount: Int

            enum OuterKeys: String, CodingKey {
                case meta, numbers, records, base, tag, absent
            }
            enum MetaKeys: String, CodingKey {
                case label
            }
            enum RecordKeys: String, CodingKey {
                case name
            }

            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: OuterKeys.self)
                presentKeyCount = keyed.allKeys.count
                hasMissingKey = keyed.contains(.absent)
                presentKeyDecodeNil = try keyed.decodeNil(forKey: .tag)
                do {
                    _ = try keyed.decodeNil(forKey: .absent)
                    missingKeyDecodeNilThrewKeyNotFound = false
                } catch DecodingError.keyNotFound(let key, _) {
                    missingKeyDecodeNilThrewKeyNotFound = (key.stringValue == "absent")
                }

                let meta = try keyed.nestedContainer(keyedBy: MetaKeys.self, forKey: .meta)
                nestedLabel = try meta.decode(String.self, forKey: .label)

                var numbers = try keyed.nestedUnkeyedContainer(forKey: .numbers)
                XCTAssertEqual(numbers.count, 3)
                var nums: [Int] = []
                while !numbers.isAtEnd {
                    XCTAssertFalse(try numbers.decodeNil())
                    nums.append(try numbers.decode(Int.self))
                }
                unkeyedValues = nums

                var records = try keyed.nestedUnkeyedContainer(forKey: .records)
                var names: [String] = []
                while !records.isAtEnd {
                    let rec = try records.nestedContainer(keyedBy: RecordKeys.self)
                    names.append(try rec.decode(String.self, forKey: .name))
                }
                unkeyedRecordNames = names

                base = try BasePart(from: keyed.superDecoder(forKey: .base))
                let absentSuper = try keyed.superDecoder()
                missingSuperIsNil = try absentSuper.singleValueContainer().decodeNil()

                let absentKeySuper = try keyed.superDecoder(forKey: .absent)
                let absentSingle = try absentKeySuper.singleValueContainer()
                absentSuperOptionalString = try absentSingle.decode(String?.self)
                do {
                    _ = try absentSingle.decode(String.self)
                    absentSuperRequiredThrewValueNotFound = false
                } catch DecodingError.valueNotFound(let expectedType, _) {
                    do {
                        _ = try absentSingle.decode(UUID.self)
                        absentSuperRequiredThrewValueNotFound = false
                    } catch DecodingError.valueNotFound(let expectedUUID, _) {
                        absentSuperRequiredThrewValueNotFound = (expectedType == String.self && expectedUUID == UUID.self)
                    }
                }

                tag = try keyed.decode(SingleValueTag.self, forKey: .tag)
            }
        }

        let node = makeNode("swift", text: "Containers", children: [
            makeNode("record", props: ["name": "meta"], children: [
                makeNode("prop", text: "hello", props: ["name": "label", "type": "string"]),
            ]),
            makeNode("props", props: ["name": "numbers"], children: [
                makeNode("prop", text: "10", props: ["type": "int"]),
                makeNode("prop", text: "20", props: ["type": "int"]),
                makeNode("prop", text: "30", props: ["type": "int"]),
            ]),
            makeNode("props", props: ["name": "records"], children: [
                makeNode("record", children: [makeNode("prop", text: "first", props: ["name": "name", "type": "string"])]),
                makeNode("record", children: [makeNode("prop", text: "second", props: ["name": "name", "type": "string"])]),
            ]),
            makeNode("record", props: ["name": "base"], children: [
                makeNode("prop", text: "77", props: ["name": "code", "type": "int"]),
            ]),
            makeNode("prop", text: "v1", props: ["name": "tag", "type": "string"]),
        ])

        let decoded = try Props(node).decode(ContainerExercise.self)
        XCTAssertEqual(decoded.nestedLabel, "hello")
        XCTAssertEqual(decoded.unkeyedValues, [10, 20, 30])
        XCTAssertEqual(decoded.unkeyedRecordNames, ["first", "second"])
        XCTAssertEqual(decoded.base, BasePart(code: 77))
        XCTAssertTrue(decoded.missingSuperIsNil)
        XCTAssertNil(decoded.absentSuperOptionalString)
        XCTAssertTrue(decoded.absentSuperRequiredThrewValueNotFound)
        XCTAssertEqual(decoded.tag.raw, "v1")
        XCTAssertFalse(decoded.hasMissingKey)
        XCTAssertTrue(decoded.missingKeyDecodeNilThrewKeyNotFound)
        XCTAssertFalse(decoded.presentKeyDecodeNil)
        XCTAssertEqual(decoded.presentKeyCount, 5)

        // Dynamic dictionary decoding exercises allKeys across values.
        let dictNode = makeNode("swift", text: "Counts", children: [
            makeNode("prop", text: "1", props: ["name": "a", "type": "int"]),
            makeNode("prop", text: "2", props: ["name": "b", "type": "int"]),
        ])
        XCTAssertEqual(try Props(dictNode).decode([String: Int].self), ["a": 1, "b": 2])
    }

    func testPropsDecodeMatchesJsonObjectPrecedenceShadowingAndDeduplicatedAllKeys() throws {
        struct Entry: Decodable, Equatable { let id: String }
        struct Nested: Decodable, Equatable { let label: String }
        struct PrecedencePayload: Decodable, Equatable {
            let scalarWins: [String]
            let recordsWin: [Entry]
            let objectWins: Nested
            let plain: Int
        }
        struct DynamicKey: CodingKey {
            let stringValue: String
            let intValue: Int? = nil
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        struct KeyCollector: Decodable {
            let keys: [String]
            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: DynamicKey.self)
                keys = container.allKeys.map(\.stringValue)
            }
        }

        let collidingNode = makeNode("swift", text: "Precedence", children: [
            makeNode("prop", text: "shadowed-by-scalar-list", props: ["name": "scalarWins", "type": "string"]),
            makeNode("record", props: ["name": "scalarWins"], children: [
                makeNode("prop", text: "shadowed-record", props: ["name": "label", "type": "string"]),
            ]),
            makeNode("props", props: ["name": "scalarWins"], children: [
                makeNode("prop", text: "alpha", props: ["type": "string"]),
                makeNode("prop", text: "beta", props: ["type": "string"]),
            ]),
            makeNode("prop", text: "shadowed-by-record-list", props: ["name": "recordsWin", "type": "string"]),
            makeNode("record", props: ["name": "recordsWin"], children: [
                makeNode("prop", text: "shadowed-record", props: ["name": "label", "type": "string"]),
            ]),
            makeNode("props", props: ["name": "recordsWin"], children: [
                makeNode("record", children: [
                    makeNode("prop", text: "r1", props: ["name": "id", "type": "string"]),
                ]),
            ]),
            makeNode("prop", text: "shadowed-by-object", props: ["name": "objectWins", "type": "string"]),
            makeNode("record", props: ["name": "objectWins"], children: [
                makeNode("prop", text: "nested-winner", props: ["name": "label", "type": "string"]),
            ]),
            makeNode("prop", text: "7", props: ["name": "plain", "type": "int"]),
        ])

        let props = Props(collidingNode)
        let json = try props.jsonObject()
        XCTAssertEqual(json["scalarWins"] as? [String], ["alpha", "beta"])
        XCTAssertEqual((json["recordsWin"] as? [[String: Any]])?.first?["id"] as? String, "r1")
        XCTAssertEqual((json["objectWins"] as? [String: Any])?["label"] as? String, "nested-winner")
        XCTAssertEqual(json["plain"] as? Int, 7)

        let decoded = try props.decode(PrecedencePayload.self)
        XCTAssertEqual(
            decoded,
            PrecedencePayload(
                scalarWins: ["alpha", "beta"],
                recordsWin: [Entry(id: "r1")],
                objectWins: Nested(label: "nested-winner"),
                plain: 7
            )
        )

        let collected = try props.decode(KeyCollector.self)
        XCTAssertEqual(collected.keys.count, 4)
        XCTAssertEqual(Set(collected.keys), ["scalarWins", "recordsWin", "objectWins", "plain"])

        struct RequiredScalar: Decodable { let objectWins: String }
        struct OptionalScalar: Decodable { let objectWins: String? }
        struct RequiredRecordListAsScalar: Decodable { let recordsWin: String }
        struct OptionalScalarListAsScalar: Decodable { let scalarWins: String? }

        XCTAssertThrowsError(try props.decode(RequiredScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch for shadowed required scalar, got \(error)")
            }
        }
        XCTAssertThrowsError(try props.decode(OptionalScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch for shadowed optional scalar, got \(error)")
            }
        }
        XCTAssertThrowsError(try props.decode(RequiredRecordListAsScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch for record list as scalar, got \(error)")
            }
        }
        XCTAssertThrowsError(try props.decode(OptionalScalarListAsScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch for scalar list as optional scalar, got \(error)")
            }
        }

        // Exercise >16 non-value entries fallback (valuesCanBeShadowed = true).
        var manyChildren: [Node] = [
            makeNode("prop", text: "shadowed-scalar", props: ["name": "objectWins", "type": "string"]),
            makeNode("record", props: ["name": "objectWins"], children: [
                makeNode("prop", text: "winner-over-16", props: ["name": "label", "type": "string"]),
            ]),
            makeNode("prop", text: "99", props: ["name": "plain", "type": "int"]),
        ]
        for index in 0..<18 {
            manyChildren.append(
                makeNode("record", props: ["name": "extra_\(index)"], children: [
                    makeNode("prop", text: "v\(index)", props: ["name": "label", "type": "string"]),
                ])
            )
        }
        let largeProps = Props(makeNode("swift", text: "ManyNonValues", children: manyChildren))
        let largeJson = try largeProps.jsonObject()
        XCTAssertEqual((largeJson["objectWins"] as? [String: Any])?["label"] as? String, "winner-over-16")
        XCTAssertEqual(largeJson["plain"] as? Int, 99)

        struct LargePayload: Decodable, Equatable {
            let objectWins: Nested
            let plain: Int
        }
        XCTAssertEqual(
            try largeProps.decode(LargePayload.self),
            LargePayload(objectWins: Nested(label: "winner-over-16"), plain: 99)
        )
        XCTAssertThrowsError(try largeProps.decode(RequiredScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch on >16 fixture required scalar, got \(error)")
            }
        }
        XCTAssertThrowsError(try largeProps.decode(OptionalScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch on >16 fixture optional scalar, got \(error)")
            }
        }
        let largeKeys = try largeProps.decode(KeyCollector.self).keys
        XCTAssertEqual(largeKeys.count, 20)
        XCTAssertEqual(Set(largeKeys).count, 20)
    }

    func testPropsDecodeHandlesIsolatedSmallListsAndNestedObjectsShadowing() throws {
        struct Entry: Decodable, Equatable { let id: String }
        struct Nested: Decodable, Equatable { let label: String }

        // Fixture 1: otherCount <= 16, no scalarLists collision, ONLY lists shadows values.
        struct ListsShadowedPayload: Decodable, Equatable {
            let entries: [Entry]
            let plain: Int
        }
        struct EntriesAsRequiredScalar: Decodable { let entries: String }
        struct EntriesAsOptionalScalar: Decodable { let entries: String? }

        let listsOnlyProps = Props(makeNode("swift", text: "ListsShadow", children: [
            makeNode("prop", text: "shadowed-by-record-list", props: ["name": "entries", "type": "string"]),
            makeNode("props", props: ["name": "entries"], children: [
                makeNode("record", children: [
                    makeNode("prop", text: "e1", props: ["name": "id", "type": "string"]),
                ]),
            ]),
            makeNode("prop", text: "5", props: ["name": "plain", "type": "int"]),
        ]))
        let listsJson = try listsOnlyProps.jsonObject()
        XCTAssertEqual((listsJson["entries"] as? [[String: Any]])?.first?["id"] as? String, "e1")
        XCTAssertEqual(
            try listsOnlyProps.decode(ListsShadowedPayload.self),
            ListsShadowedPayload(entries: [Entry(id: "e1")], plain: 5)
        )
        XCTAssertThrowsError(try listsOnlyProps.decode(EntriesAsRequiredScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch for lists-shadowed required scalar, got \(error)")
            }
        }
        XCTAssertThrowsError(try listsOnlyProps.decode(EntriesAsOptionalScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch for lists-shadowed optional scalar, got \(error)")
            }
        }

        // Fixture 2: otherCount <= 16, no scalarLists or lists collisions, ONLY nestedObjects shadows values.
        struct ObjectShadowedPayload: Decodable, Equatable {
            let meta: Nested
            let plain: Int
        }
        struct MetaAsRequiredScalar: Decodable { let meta: String }
        struct MetaAsOptionalScalar: Decodable { let meta: String? }

        let objectOnlyProps = Props(makeNode("swift", text: "ObjectShadow", children: [
            makeNode("prop", text: "shadowed-by-object", props: ["name": "meta", "type": "string"]),
            makeNode("record", props: ["name": "meta"], children: [
                makeNode("prop", text: "nested-winner", props: ["name": "label", "type": "string"]),
            ]),
            makeNode("prop", text: "9", props: ["name": "plain", "type": "int"]),
        ]))
        let objectJson = try objectOnlyProps.jsonObject()
        XCTAssertEqual((objectJson["meta"] as? [String: Any])?["label"] as? String, "nested-winner")
        XCTAssertEqual(
            try objectOnlyProps.decode(ObjectShadowedPayload.self),
            ObjectShadowedPayload(meta: Nested(label: "nested-winner"), plain: 9)
        )
        XCTAssertThrowsError(try objectOnlyProps.decode(MetaAsRequiredScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch for object-shadowed required scalar, got \(error)")
            }
        }
        XCTAssertThrowsError(try objectOnlyProps.decode(MetaAsOptionalScalar.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch for object-shadowed optional scalar, got \(error)")
            }
        }
    }

    func testPropsDecodeReportsContainerTypeMismatchAndAbsentSuperDecoderValueNotFound() throws {
        struct ContainerErrorProbe: Decodable {
            enum CodingKeys: String, CodingKey { case scalar, scalarList, recordList, object, absent }
            enum ChildKeys: String, CodingKey { case label }

            let scalarAsKeyedMismatch: Bool
            let scalarListAsKeyedMismatch: Bool
            let recordListAsKeyedMismatch: Bool
            let scalarAsUnkeyedMismatch: Bool
            let objectAsUnkeyedMismatch: Bool
            let absentSuperKeyedValueNotFound: Bool
            let absentSuperUnkeyedValueNotFound: Bool
            let missingKeyNestedKeyedNotFound: Bool
            let missingKeyNestedUnkeyedNotFound: Bool

            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)

                do {
                    _ = try keyed.nestedContainer(keyedBy: ChildKeys.self, forKey: .scalar)
                    scalarAsKeyedMismatch = false
                } catch DecodingError.typeMismatch(let expectedType, let context) {
                    scalarAsKeyedMismatch = (expectedType == [String: Any].self && context.codingPath.map(\.stringValue) == ["scalar"])
                }

                do {
                    _ = try keyed.nestedContainer(keyedBy: ChildKeys.self, forKey: .scalarList)
                    scalarListAsKeyedMismatch = false
                } catch DecodingError.typeMismatch(let expectedType, let context) {
                    scalarListAsKeyedMismatch = (expectedType == [String: Any].self && context.codingPath.map(\.stringValue) == ["scalarList"])
                }

                do {
                    _ = try keyed.nestedContainer(keyedBy: ChildKeys.self, forKey: .recordList)
                    recordListAsKeyedMismatch = false
                } catch DecodingError.typeMismatch(let expectedType, let context) {
                    recordListAsKeyedMismatch = (expectedType == [String: Any].self && context.codingPath.map(\.stringValue) == ["recordList"])
                }

                do {
                    _ = try keyed.nestedUnkeyedContainer(forKey: .scalar)
                    scalarAsUnkeyedMismatch = false
                } catch DecodingError.typeMismatch(let expectedType, let context) {
                    scalarAsUnkeyedMismatch = (expectedType == [Any].self && context.codingPath.map(\.stringValue) == ["scalar"])
                }

                do {
                    _ = try keyed.nestedUnkeyedContainer(forKey: .object)
                    objectAsUnkeyedMismatch = false
                } catch DecodingError.typeMismatch(let expectedType, let context) {
                    objectAsUnkeyedMismatch = (expectedType == [Any].self && context.codingPath.map(\.stringValue) == ["object"])
                }

                let absentSuper = try keyed.superDecoder(forKey: .absent)
                do {
                    _ = try absentSuper.container(keyedBy: ChildKeys.self)
                    absentSuperKeyedValueNotFound = false
                } catch DecodingError.valueNotFound(_, let context) {
                    absentSuperKeyedValueNotFound = (context.codingPath.map(\.stringValue) == ["absent"])
                }

                do {
                    _ = try absentSuper.unkeyedContainer()
                    absentSuperUnkeyedValueNotFound = false
                } catch DecodingError.valueNotFound(_, let context) {
                    absentSuperUnkeyedValueNotFound = (context.codingPath.map(\.stringValue) == ["absent"])
                }

                do {
                    _ = try keyed.nestedContainer(keyedBy: ChildKeys.self, forKey: .absent)
                    missingKeyNestedKeyedNotFound = false
                } catch DecodingError.keyNotFound(let key, _) {
                    missingKeyNestedKeyedNotFound = (key.stringValue == "absent")
                }

                do {
                    _ = try keyed.nestedUnkeyedContainer(forKey: .absent)
                    missingKeyNestedUnkeyedNotFound = false
                } catch DecodingError.keyNotFound(let key, _) {
                    missingKeyNestedUnkeyedNotFound = (key.stringValue == "absent")
                }
            }
        }

        let props = Props(makeNode("swift", text: "ContainerErrors", children: [
            makeNode("prop", text: "42", props: ["name": "scalar", "type": "int"]),
            makeNode("props", props: ["name": "scalarList"], children: [
                makeNode("prop", text: "a", props: ["type": "string"]),
            ]),
            makeNode("props", props: ["name": "recordList"], children: [
                makeNode("record", children: [
                    makeNode("prop", text: "x", props: ["name": "label", "type": "string"]),
                ]),
            ]),
            makeNode("record", props: ["name": "object"], children: [
                makeNode("prop", text: "y", props: ["name": "label", "type": "string"]),
            ]),
        ]))

        let probe = try props.decode(ContainerErrorProbe.self)
        XCTAssertTrue(probe.scalarAsKeyedMismatch)
        XCTAssertTrue(probe.scalarListAsKeyedMismatch)
        XCTAssertTrue(probe.recordListAsKeyedMismatch)
        XCTAssertTrue(probe.scalarAsUnkeyedMismatch)
        XCTAssertTrue(probe.objectAsUnkeyedMismatch)
        XCTAssertTrue(probe.absentSuperKeyedValueNotFound)
        XCTAssertTrue(probe.absentSuperUnkeyedValueNotFound)
        XCTAssertTrue(probe.missingKeyNestedKeyedNotFound)
        XCTAssertTrue(probe.missingKeyNestedUnkeyedNotFound)
    }

    func testPropsUnkeyedContainerSuperDecoderEndOfContainerAndRecordListScalarMismatch() throws {
        struct RecordItem: Decodable, Equatable { let name: String }
        struct UnkeyedExercise: Decodable {
            enum CodingKeys: String, CodingKey { case records, scalars }
            enum ChildKeys: String, CodingKey { case name }

            let recordViaSuper: RecordItem
            let scalarViaSuper: Int
            let pastEndPrimitiveDecode: Bool
            let pastEndGenericDecode: Bool
            let pastEndDecodeNil: Bool
            let pastEndNestedContainer: Bool
            let pastEndNestedUnkeyed: Bool
            let pastEndSuperDecoder: Bool
            let recordListAsStringMismatch: Bool
            let recordListAsIntMismatch: Bool
            let recordListIndexAfterMismatch: Int

            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)

                var recordsForSuper = try keyed.nestedUnkeyedContainer(forKey: .records)
                let recSuper = try recordsForSuper.superDecoder()
                XCTAssertEqual(recSuper.codingPath.map(\.stringValue), ["records", "Index 0"])
                recordViaSuper = try RecordItem(from: recSuper)
                XCTAssertTrue(recordsForSuper.isAtEnd)

                var scalarsForSuper = try keyed.nestedUnkeyedContainer(forKey: .scalars)
                let scalarSuper = try scalarsForSuper.superDecoder()
                XCTAssertEqual(scalarSuper.codingPath.map(\.stringValue), ["scalars", "Index 0"])
                scalarViaSuper = try scalarSuper.singleValueContainer().decode(Int.self)
                XCTAssertTrue(scalarsForSuper.isAtEnd)

                do {
                    _ = try scalarsForSuper.decode(Int.self)
                    pastEndPrimitiveDecode = false
                } catch DecodingError.valueNotFound(let expectedType, let context) {
                    pastEndPrimitiveDecode = (expectedType == Int.self && context.codingPath.map(\.stringValue) == ["scalars", "Index 1"])
                }

                do {
                    _ = try recordsForSuper.decode(RecordItem.self)
                    pastEndGenericDecode = false
                } catch DecodingError.valueNotFound(let expectedType, let context) {
                    pastEndGenericDecode = (expectedType == RecordItem.self && context.codingPath.map(\.stringValue) == ["records", "Index 1"])
                }

                do {
                    _ = try scalarsForSuper.decodeNil()
                    pastEndDecodeNil = false
                } catch DecodingError.valueNotFound(_, let context) {
                    pastEndDecodeNil = (context.codingPath.map(\.stringValue) == ["scalars", "Index 1"])
                }

                do {
                    _ = try recordsForSuper.nestedContainer(keyedBy: ChildKeys.self)
                    pastEndNestedContainer = false
                } catch DecodingError.valueNotFound(_, let context) {
                    pastEndNestedContainer = (context.codingPath.map(\.stringValue) == ["records", "Index 1"])
                }

                do {
                    _ = try recordsForSuper.nestedUnkeyedContainer()
                    pastEndNestedUnkeyed = false
                } catch DecodingError.valueNotFound(_, let context) {
                    pastEndNestedUnkeyed = (context.codingPath.map(\.stringValue) == ["records", "Index 1"])
                }

                do {
                    _ = try recordsForSuper.superDecoder()
                    pastEndSuperDecoder = false
                } catch DecodingError.valueNotFound(_, let context) {
                    pastEndSuperDecoder = (context.codingPath.map(\.stringValue) == ["records", "Index 1"])
                }

                var recordsForScalar = try keyed.nestedUnkeyedContainer(forKey: .records)
                do {
                    _ = try recordsForScalar.decode(String.self)
                    recordListAsStringMismatch = false
                } catch DecodingError.typeMismatch(let expectedType, let context) {
                    recordListAsStringMismatch = (expectedType == String.self && context.codingPath.map(\.stringValue) == ["records", "Index 0"])
                }

                do {
                    _ = try recordsForScalar.decode(Int.self)
                    recordListAsIntMismatch = false
                } catch DecodingError.typeMismatch(let expectedType, let context) {
                    recordListAsIntMismatch = (expectedType == Int.self && context.codingPath.map(\.stringValue) == ["records", "Index 0"])
                }
                recordListIndexAfterMismatch = recordsForScalar.currentIndex
            }
        }

        let props = Props(makeNode("swift", text: "Unkeyed", children: [
            makeNode("props", props: ["name": "records"], children: [
                makeNode("record", children: [
                    makeNode("prop", text: "alpha", props: ["name": "name", "type": "string"]),
                ]),
            ]),
            makeNode("props", props: ["name": "scalars"], children: [
                makeNode("prop", text: "42", props: ["type": "int"]),
            ]),
        ]))

        let result = try props.decode(UnkeyedExercise.self)
        XCTAssertEqual(result.recordViaSuper, RecordItem(name: "alpha"))
        XCTAssertEqual(result.scalarViaSuper, 42)
        XCTAssertTrue(result.pastEndPrimitiveDecode)
        XCTAssertTrue(result.pastEndGenericDecode)
        XCTAssertTrue(result.pastEndDecodeNil)
        XCTAssertTrue(result.pastEndNestedContainer)
        XCTAssertTrue(result.pastEndNestedUnkeyed)
        XCTAssertTrue(result.pastEndSuperDecoder)
        XCTAssertTrue(result.recordListAsStringMismatch)
        XCTAssertTrue(result.recordListAsIntMismatch)
        XCTAssertEqual(result.recordListIndexAfterMismatch, 0)

        struct RecordsAsStrings: Decodable { let records: [String] }
        XCTAssertThrowsError(try props.decode(RecordsAsStrings.self)) { error in
            guard case let DecodingError.typeMismatch(expectedType, context) = error else {
                return XCTFail("Expected typeMismatch(String.self), got \(error)")
            }
            XCTAssertTrue(expectedType == String.self, "Expected String.self, got \(expectedType)")
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["records", "Index 0"])
        }
    }

    func testPropsDecodeErrorPathUsesDotsForNumericDictionaryKeysAndIntCodingKeys() throws {
        struct MapHolder: Decodable {
            let counts: [String: Int]
        }
        let numericDictNode = makeNode("swift", text: "NumericMap", children: [
            makeNode("record", props: ["name": "counts"], children: [
                makeNode("prop", text: "bad-int", props: ["name": "42", "type": "int"]),
            ]),
        ])
        let numericProps = Props(numericDictNode)
        let expectedDictError = PropsDecodingError.invalidValue(name: "counts.42", expected: "int", actual: "bad-int")
        XCTAssertThrowsError(try numericProps.jsonObject()) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedDictError)
        }
        XCTAssertThrowsError(try numericProps.decode(MapHolder.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedDictError)
        }

        struct IntKeyedPayload: Decodable {
            struct Inner: Decodable {
                enum CodingKeys: Int, CodingKey {
                    case count = 1
                }
                let count: Int
            }
            let nested: Inner
        }
        let intKeyNode = makeNode("swift", text: "IntCodingKeys", children: [
            makeNode("record", props: ["name": "nested"], children: [
                makeNode("prop", text: "oops", props: ["name": "count", "type": "int"]),
            ]),
        ])
        let intKeyProps = Props(intKeyNode)
        let expectedIntKeyError = PropsDecodingError.invalidValue(name: "nested.count", expected: "int", actual: "oops")
        XCTAssertThrowsError(try intKeyProps.jsonObject()) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedIntKeyError)
        }
        XCTAssertThrowsError(try intKeyProps.decode(IntKeyedPayload.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedIntKeyError)
        }
    }
}
