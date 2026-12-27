import Foundation
import XCTest
@testable import InstantRecordNative

final class PropsDecoderTests: XCTestCase {
    func testPropsDecodeCoversAllNumericTypesAndRangeErrors() throws {
        struct AllNumerics: Decodable, Equatable {
            let i: Int
            let i8: Int8
            let i16: Int16
            let i32: Int32
            let i64: Int64
            let u: UInt
            let u8: UInt8
            let u16: UInt16
            let u32: UInt32
            let u64: UInt64
            let f: Float
            let d: Double
            let dec: Decimal
            let intFromExactFloat: Int
            let doubleFromInt: Double
            let floatFromInt: Float
        }

        let node = makeNode("swift", text: "Numerics", children: [
            makeNode("prop", text: "-42", props: ["name": "i", "type": "int"]),
            makeNode("prop", text: "-128", props: ["name": "i8", "type": "int"]),
            makeNode("prop", text: "-32768", props: ["name": "i16", "type": "int"]),
            makeNode("prop", text: "-2147483648", props: ["name": "i32", "type": "int"]),
            makeNode("prop", text: "-9223372036854775808", props: ["name": "i64", "type": "int"]),
            makeNode("prop", text: "42", props: ["name": "u", "type": "int"]),
            makeNode("prop", text: "255", props: ["name": "u8", "type": "int"]),
            makeNode("prop", text: "65535", props: ["name": "u16", "type": "int"]),
            makeNode("prop", text: "4294967295", props: ["name": "u32", "type": "int"]),
            makeNode("prop", text: "9223372036854775807", props: ["name": "u64", "type": "int"]),
            makeNode("prop", text: "1.25", props: ["name": "f", "type": "float"]),
            makeNode("prop", text: "3.141592653589793", props: ["name": "d", "type": "float"]),
            makeNode("prop", text: "19.95", props: ["name": "dec", "type": "float"]),
            makeNode("prop", text: "12.0", props: ["name": "intFromExactFloat", "type": "float"]),
            makeNode("prop", text: "7", props: ["name": "doubleFromInt", "type": "int"]),
            makeNode("prop", text: "9", props: ["name": "floatFromInt", "type": "int"]),
        ])

        let decoded = try Props(node).decode(AllNumerics.self)
        XCTAssertEqual(decoded.i, -42)
        XCTAssertEqual(decoded.i8, .min)
        XCTAssertEqual(decoded.i16, .min)
        XCTAssertEqual(decoded.i32, .min)
        XCTAssertEqual(decoded.i64, .min)
        XCTAssertEqual(decoded.u, 42)
        XCTAssertEqual(decoded.u8, .max)
        XCTAssertEqual(decoded.u16, .max)
        XCTAssertEqual(decoded.u32, .max)
        XCTAssertEqual(decoded.u64, UInt64(Int.max))
        XCTAssertEqual(decoded.f, 1.25)
        XCTAssertEqual(decoded.d, 3.141592653589793, accuracy: 1e-15)
        XCTAssertEqual(decoded.dec, Decimal(string: "19.95"))
        XCTAssertEqual(decoded.intFromExactFloat, 12)
        XCTAssertEqual(decoded.doubleFromInt, 7.0)
        XCTAssertEqual(decoded.floatFromInt, 9.0)

        struct NarrowInt: Decodable { let v: Int8 }
        let overflowInt8 = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "200", props: ["name": "v", "type": "int"]),
        ])
        XCTAssertThrowsError(try Props(overflowInt8).decode(NarrowInt.self)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)")
            }
        }

        struct UnsignedBox: Decodable { let v: UInt }
        let negativeUint = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "-1", props: ["name": "v", "type": "int"]),
        ])
        XCTAssertThrowsError(try Props(negativeUint).decode(UnsignedBox.self)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)")
            }
        }

        struct FloatBox: Decodable { let v: Float }
        for outOfRange in ["1e308", "1e-50", "-1e-50"] {
            let node = makeNode("swift", text: "T", children: [
                makeNode("prop", text: outOfRange, props: ["name": "v", "type": "float"]),
            ])
            XCTAssertThrowsError(try Props(node).decode(FloatBox.self), "Expected dataCorrupted for \(outOfRange)") { error in
                guard case DecodingError.dataCorrupted = error else {
                    return XCTFail("Expected dataCorrupted for \(outOfRange), got \(error)")
                }
            }
        }
        for zeroText in ["0.0", "-0.0"] {
            let node = makeNode("swift", text: "T", children: [
                makeNode("prop", text: zeroText, props: ["name": "v", "type": "float"]),
            ])
            let decoded = try Props(node).decode(FloatBox.self).v
            XCTAssertEqual(decoded, 0)
            XCTAssertEqual(decoded.sign, zeroText.hasPrefix("-") ? .minus : .plus)
        }

        struct IntBox: Decodable { let v: Int }
        let fractionalInt = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "3.5", props: ["name": "v", "type": "float"]),
        ])
        XCTAssertThrowsError(try Props(fractionalInt).decode(IntBox.self)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)")
            }
        }

        struct BoolBox: Decodable { let v: Bool }
        let intAsBool = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "1", props: ["name": "v", "type": "int"]),
        ])
        XCTAssertThrowsError(try Props(intAsBool).decode(BoolBox.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch, got \(error)")
            }
        }

        let boolAsInt = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "true", props: ["name": "v", "type": "bool"]),
        ])
        XCTAssertThrowsError(try Props(boolAsInt).decode(IntBox.self)) { error in
            guard case DecodingError.typeMismatch = error else {
                return XCTFail("Expected typeMismatch, got \(error)")
            }
        }

        struct DecimalBox: Decodable { let v: Decimal }
        for outOfRange in ["1e165", "1e200", "1e308", "1e-129", "0x1p600"] {
            let node = makeNode("swift", text: "T", children: [
                makeNode("prop", text: outOfRange, props: ["name": "v", "type": "float"]),
            ])
            XCTAssertThrowsError(try Props(node).decode(DecimalBox.self), "Expected dataCorrupted for \(outOfRange)") { error in
                guard case DecodingError.dataCorrupted = error else {
                    return XCTFail("Expected dataCorrupted for \(outOfRange), got \(error)")
                }
            }
        }

        for (hexText, expected) in [("0x1.8p3", Decimal(12)), ("0x1p4", Decimal(16))] {
            let node = makeNode("swift", text: "T", children: [
                makeNode("prop", text: hexText, props: ["name": "v", "type": "float"]),
            ])
            XCTAssertEqual(try Props(node).decode(DecimalBox.self).v, expected)
        }
    }

    func testPropsDecodeCoversURLUUIDDataDatesEnumsAndNestedOptionals() throws {
        enum Priority: String, Decodable, Equatable {
            case low, high
        }

        struct Leaf: Decodable, Equatable {
            let label: String
            let link: URL?
        }

        struct Branch: Decodable, Equatable {
            let leaf: Leaf?
        }

        struct RichPayload: Decodable, Equatable {
            let id: UUID
            let homepage: URL
            let createdAt: Date
            let payload: Data
            let rawBytes: Data
            let emptyBytes: Data
            let priority: Priority
            let optionalDate: Date?
            let optionalURL: URL?
            let optionalUUID: UUID?
            let missingBranch: Branch?
            let presentBranch: Branch?
            let dates: [Date]
            let links: [URL]
            let ids: [UUID]
        }

        let uuidStr = "550E8400-E29B-41D4-A716-446655440000"
        let base64Hello = Data("hello".utf8).base64EncodedString()

        let node = makeNode("swift", text: "Rich", children: [
            makeNode("prop", text: uuidStr, props: ["name": "id", "type": "string"]),
            makeNode("prop", text: "https://example.com/inbox?tab=all", props: ["name": "homepage", "type": "string"]),
            makeNode("prop", text: "2026-11-19T06:21:00+02:00", props: ["name": "createdAt", "type": "date"]),
            makeNode("prop", text: base64Hello, props: ["name": "payload", "type": "string"]),
            makeNode("props", props: ["name": "rawBytes"], children: [
                makeNode("prop", text: "65", props: ["type": "int"]),
                makeNode("prop", text: "66", props: ["type": "int"]),
            ]),
            makeNode("props", props: ["name": "emptyBytes"], children: []),
            makeNode("prop", text: "high", props: ["name": "priority", "type": "string"]),
            makeNode("record", props: ["name": "presentBranch"], children: [
                makeNode("record", props: ["name": "leaf"], children: [
                    makeNode("prop", text: "nested", props: ["name": "label", "type": "string"]),
                    makeNode("prop", text: "https://example.com/leaf", props: ["name": "link", "type": "string"]),
                ]),
            ]),
            makeNode("props", props: ["name": "dates"], children: [
                makeNode("prop", text: "2026-11-19T06:21:00Z", props: ["type": "date"]),
                makeNode("prop", text: "2026-11-19T06:21:00.500Z", props: ["type": "date"]),
            ]),
            makeNode("props", props: ["name": "links"], children: [
                makeNode("prop", text: "https://example.com/a", props: ["type": "string"]),
            ]),
            makeNode("props", props: ["name": "ids"], children: [
                makeNode("prop", text: uuidStr, props: ["type": "string"]),
            ]),
        ])

        let decoded = try Props(node).decode(RichPayload.self)
        XCTAssertEqual(decoded.id, UUID(uuidString: uuidStr))
        XCTAssertEqual(decoded.homepage, URL(string: "https://example.com/inbox?tab=all"))
        XCTAssertEqual(decoded.createdAt, Moment.date("2026-11-19T06:21:00+02:00"))
        XCTAssertEqual(decoded.payload, Data("hello".utf8))
        XCTAssertEqual(decoded.rawBytes, Data([65, 66]))
        XCTAssertEqual(decoded.emptyBytes, Data())
        XCTAssertEqual(decoded.priority, .high)
        XCTAssertNil(decoded.optionalDate)
        XCTAssertNil(decoded.optionalURL)
        XCTAssertNil(decoded.optionalUUID)
        XCTAssertNil(decoded.missingBranch)
        XCTAssertEqual(decoded.presentBranch?.leaf?.label, "nested")
        XCTAssertEqual(decoded.presentBranch?.leaf?.link, URL(string: "https://example.com/leaf"))
        XCTAssertEqual(decoded.dates, [Moment.date("2026-11-19T06:21:00Z")!, Moment.date("2026-11-19T06:21:00.500Z")!])
        XCTAssertEqual(decoded.links, [URL(string: "https://example.com/a")!])
        XCTAssertEqual(decoded.ids, [UUID(uuidString: uuidStr)!])

        struct URLBox: Decodable { let url: URL }
        let badURL = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "", props: ["name": "url", "type": "string"]),
        ])
        XCTAssertThrowsError(try Props(badURL).decode(URLBox.self)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)")
            }
        }

        struct UUIDBox: Decodable { let id: UUID }
        let badUUID = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "not-a-uuid", props: ["name": "id", "type": "string"]),
        ])
        XCTAssertThrowsError(try Props(badUUID).decode(UUIDBox.self)) { error in
            guard case DecodingError.dataCorrupted = error else {
                return XCTFail("Expected dataCorrupted, got \(error)")
            }
        }

        struct UUIDListBox: Decodable { let ids: [UUID] }
        let recordListForUUIDs = makeNode("swift", text: "T", children: [
            makeNode("props", props: ["name": "ids"], children: [
                makeNode("record", children: [
                    makeNode("prop", text: uuidStr, props: ["name": "value", "type": "string"]),
                ]),
            ]),
        ])
        XCTAssertThrowsError(try Props(recordListForUUIDs).decode(UUIDListBox.self)) { error in
            guard case let DecodingError.typeMismatch(expectedType, context) = error else {
                return XCTFail("Expected typeMismatch(UUID.self), got \(error)")
            }
            XCTAssertTrue(expectedType == UUID.self, "Expected UUID.self, got \(expectedType)")
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["ids", "Index 0"])
        }
    }

    func testPropsDecodeDataNegativeCases() throws {
        struct DataBox: Decodable { let payload: Data }

        let invalidBase64 = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "!!!not-base64!!!", props: ["name": "payload", "type": "string"]),
        ])
        XCTAssertThrowsError(try Props(invalidBase64).decode(DataBox.self)) { error in
            guard case let DecodingError.dataCorrupted(context) = error else {
                return XCTFail("Expected dataCorrupted for invalid Base64, got \(error)")
            }
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["payload"])
        }

        let outOfRangeByte = makeNode("swift", text: "T", children: [
            makeNode("props", props: ["name": "payload"], children: [
                makeNode("prop", text: "65", props: ["type": "int"]),
                makeNode("prop", text: "256", props: ["type": "int"]),
            ]),
        ])
        XCTAssertThrowsError(try Props(outOfRangeByte).decode(DataBox.self)) { error in
            guard case let DecodingError.dataCorrupted(context) = error else {
                return XCTFail("Expected dataCorrupted for out-of-range byte, got \(error)")
            }
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["payload", "Index 1"])
        }

        let malformedIntByte = makeNode("swift", text: "T", children: [
            makeNode("props", props: ["name": "payload"], children: [
                makeNode("prop", text: "65", props: ["type": "int"]),
                makeNode("prop", text: "oops", props: ["type": "int"]),
            ]),
        ])
        XCTAssertThrowsError(try Props(malformedIntByte).decode(DataBox.self)) { error in
            XCTAssertEqual(
                error as? PropsDecodingError,
                PropsDecodingError.invalidValue(name: "payload[1]", expected: "int", actual: "oops")
            )
        }

        let nonEmptyRecordList = makeNode("swift", text: "T", children: [
            makeNode("props", props: ["name": "payload"], children: [
                makeNode("record", children: [
                    makeNode("prop", text: "1", props: ["name": "byte", "type": "int"]),
                ]),
            ]),
        ])
        XCTAssertThrowsError(try Props(nonEmptyRecordList).decode(DataBox.self)) { error in
            guard case let DecodingError.typeMismatch(expectedType, context) = error else {
                return XCTFail("Expected typeMismatch(UInt8.self), got \(error)")
            }
            XCTAssertTrue(expectedType == UInt8.self, "Expected UInt8.self, got \(expectedType)")
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["payload", "Index 0"])
        }

        let nestedObject = makeNode("swift", text: "T", children: [
            makeNode("record", props: ["name": "payload"], children: [
                makeNode("prop", text: "1", props: ["name": "byte", "type": "int"]),
            ]),
        ])
        XCTAssertThrowsError(try Props(nestedObject).decode(DataBox.self)) { error in
            guard case let DecodingError.typeMismatch(expectedType, context) = error else {
                return XCTFail("Expected typeMismatch(Data.self), got \(error)")
            }
            XCTAssertTrue(expectedType == Data.self, "Expected Data.self, got \(expectedType)")
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["payload"])
        }

        struct AbsentSuperDataProbe: Decodable {
            enum CodingKeys: String, CodingKey { case absent }
            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)
                let absentSuper = try keyed.superDecoder(forKey: .absent)
                _ = try absentSuper.singleValueContainer().decode(Data.self)
            }
        }
        let empty = makeNode("swift", text: "T", children: [])
        XCTAssertThrowsError(try Props(empty).decode(AbsentSuperDataProbe.self)) { error in
            guard case let DecodingError.valueNotFound(expectedType, context) = error else {
                return XCTFail("Expected valueNotFound(Data.self), got \(error)")
            }
            XCTAssertTrue(expectedType == Data.self, "Expected Data.self, got \(expectedType)")
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["absent"])
        }
    }

    func testPropsDecodeReportsExactErrorPathsAndMissingKeysThroughDirectDecoder() throws {
        struct NestedSender: Decodable {
            struct Sender: Decodable { let verified: Bool }
            let sender: Sender
        }
        let badNested = makeNode("swift", text: "T", children: [
            makeNode("record", props: ["name": "sender"], children: [
                makeNode("prop", text: "maybe", props: ["name": "verified", "type": "bool"]),
            ]),
        ])
        XCTAssertThrowsError(try Props(badNested).decode(NestedSender.self)) { error in
            XCTAssertEqual(
                PropsDecodingError.invalidValue(name: "sender.verified", expected: "bool", actual: "maybe"),
                error as? PropsDecodingError
            )
        }

        struct DeepList: Decodable {
            struct Author: Decodable { let verified: Bool }
            struct Item: Decodable { let author: Author }
            let items: [Item]
        }
        let badDeep = makeNode("swift", text: "T", children: [
            makeNode("props", props: ["name": "items"], children: [
                makeNode("record", children: [
                    makeNode("record", props: ["name": "author"], children: [
                        makeNode("prop", text: "true", props: ["name": "verified", "type": "bool"]),
                    ]),
                ]),
                makeNode("record", children: [
                    makeNode("record", props: ["name": "author"], children: [
                        makeNode("prop", text: "nope", props: ["name": "verified", "type": "bool"]),
                    ]),
                ]),
            ]),
        ])
        XCTAssertThrowsError(try Props(badDeep).decode(DeepList.self)) { error in
            XCTAssertEqual(
                PropsDecodingError.invalidValue(name: "items[1].author.verified", expected: "bool", actual: "nope"),
                error as? PropsDecodingError
            )
        }

        struct ScoreList: Decodable { let scores: [Int] }
        let badScalar = makeNode("swift", text: "T", children: [
            makeNode("props", props: ["name": "scores"], children: [
                makeNode("prop", text: "1", props: ["type": "int"]),
                makeNode("prop", text: "two", props: ["type": "int"]),
            ]),
        ])
        XCTAssertThrowsError(try Props(badScalar).decode(ScoreList.self)) { error in
            XCTAssertEqual(
                PropsDecodingError.invalidValue(name: "scores[1]", expected: "int", actual: "two"),
                error as? PropsDecodingError
            )
        }

        struct OptionalMetric: Decodable { let ratio: Double? }
        let presentInvalidOptional = makeNode("swift", text: "T", children: [
            makeNode("prop", text: "nan", props: ["name": "ratio", "type": "float"]),
        ])
        XCTAssertThrowsError(try Props(presentInvalidOptional).decode(OptionalMetric.self)) { error in
            XCTAssertEqual(
                PropsDecodingError.invalidValue(name: "ratio", expected: "float", actual: "nan"),
                error as? PropsDecodingError
            )
        }

        struct RequiredField: Decodable { let requiredName: String }
        let empty = makeNode("swift", text: "T", children: [])
        XCTAssertThrowsError(try Props(empty).decode(RequiredField.self)) { error in
            guard case let DecodingError.keyNotFound(key, _) = error else {
                return XCTFail("Expected keyNotFound, got \(error)")
            }
            XCTAssertEqual(key.stringValue, "requiredName")
        }
    }

    func testPropsDecodeHandlesDeepPathOverflowBeyondInlineStorage() throws {
        struct Document: Decodable {
            struct Section: Decodable {
                struct Item: Decodable {
                    struct Author: Decodable {
                        let verified: Bool
                    }
                    let author: Author
                }
                let items: [Item]
            }
            let sections: [Section]
        }

        func makeDeepNode(verifiedProp: Node?) -> Node {
            let authorChildren = verifiedProp.map { [$0] } ?? []
            return makeNode("swift", text: "Deep", children: [
                makeNode("props", props: ["name": "sections"], children: [
                    makeNode("record", children: [
                        makeNode("props", props: ["name": "items"], children: [
                            makeNode("record", children: [
                                makeNode("record", props: ["name": "author"], children: [
                                    makeNode("prop", text: "true", props: ["name": "verified", "type": "bool"]),
                                ]),
                            ]),
                            makeNode("record", children: [
                                makeNode("record", props: ["name": "author"], children: authorChildren),
                            ]),
                        ]),
                    ]),
                ]),
            ])
        }

        let invalidBoolProps = Props(
            makeDeepNode(verifiedProp: makeNode("prop", text: "maybe", props: ["name": "verified", "type": "bool"]))
        )
        let expectedPathError = PropsDecodingError.invalidValue(
            name: "sections[0].items[1].author.verified",
            expected: "bool",
            actual: "maybe"
        )
        XCTAssertThrowsError(try invalidBoolProps.jsonObject()) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedPathError)
        }
        XCTAssertThrowsError(try invalidBoolProps.decode(Document.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedPathError)
        }

        let mismatchedTypeProps = Props(
            makeDeepNode(verifiedProp: makeNode("prop", text: "yes", props: ["name": "verified", "type": "string"]))
        )
        XCTAssertThrowsError(try mismatchedTypeProps.decode(Document.self)) { error in
            guard case let DecodingError.typeMismatch(expectedType, context) = error else {
                return XCTFail("Expected typeMismatch(Bool.self), got \(error)")
            }
            XCTAssertTrue(expectedType == Bool.self, "Expected Bool.self, got \(expectedType)")
            XCTAssertEqual(
                context.codingPath.map(\.stringValue),
                ["sections", "Index 0", "items", "Index 1", "author", "verified"]
            )
            XCTAssertGreaterThanOrEqual(context.codingPath.count, 5)
        }

        let missingLeafProps = Props(makeDeepNode(verifiedProp: nil))
        XCTAssertThrowsError(try missingLeafProps.decode(Document.self)) { error in
            guard case let DecodingError.keyNotFound(key, context) = error else {
                return XCTFail("Expected keyNotFound, got \(error)")
            }
            XCTAssertEqual(key.stringValue, "verified")
            XCTAssertEqual(
                context.codingPath.map(\.stringValue),
                ["sections", "Index 0", "items", "Index 1", "author"]
            )
            XCTAssertEqual(context.codingPath.count, 5)
        }
    }

    func testPropsDecodeReportsInvalidWireValueBeforeTypeMismatchAcrossTargetTypesAndNestedPaths() throws {
        struct NestedStub: Decodable { let label: String }
        struct StringBox: Decodable { let value: String }
        struct BoolBox: Decodable { let value: Bool }
        struct IntBox: Decodable { let value: Int }
        struct DoubleBox: Decodable { let value: Double }
        struct FloatBox: Decodable { let value: Float }
        struct DecimalBox: Decodable { let value: Decimal }
        struct NestedBox: Decodable { let value: NestedStub }
        struct ArrayBox: Decodable { let value: [String] }

        struct KeyedNestedContainerProbe: Decodable {
            enum CodingKeys: String, CodingKey { case value }
            enum ChildKeys: String, CodingKey { case label }
            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)
                _ = try keyed.nestedContainer(keyedBy: ChildKeys.self, forKey: .value)
            }
        }

        struct KeyedNestedUnkeyedProbe: Decodable {
            enum CodingKeys: String, CodingKey { case value }
            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)
                _ = try keyed.nestedUnkeyedContainer(forKey: .value)
            }
        }

        // Malformed int wire value decoded as mismatched scalar & container target types.
        let badIntProps = Props(makeNode("swift", text: "BadInt", children: [
            makeNode("prop", text: "oops", props: ["name": "value", "type": "int"]),
        ]))
        let expectedBadInt = PropsDecodingError.invalidValue(name: "value", expected: "int", actual: "oops")

        XCTAssertThrowsError(try badIntProps.decode(StringBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadInt)
        }
        XCTAssertThrowsError(try badIntProps.decode(BoolBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadInt)
        }
        XCTAssertThrowsError(try badIntProps.decode(NestedBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadInt)
        }
        XCTAssertThrowsError(try badIntProps.decode(ArrayBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadInt)
        }
        XCTAssertThrowsError(try badIntProps.decode(KeyedNestedContainerProbe.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadInt)
        }
        XCTAssertThrowsError(try badIntProps.decode(KeyedNestedUnkeyedProbe.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadInt)
        }

        // Malformed bool wire value decoded as mismatched numeric target types.
        let badBoolProps = Props(makeNode("swift", text: "BadBool", children: [
            makeNode("prop", text: "maybe", props: ["name": "value", "type": "bool"]),
        ]))
        let expectedBadBool = PropsDecodingError.invalidValue(name: "value", expected: "bool", actual: "maybe")

        XCTAssertThrowsError(try badBoolProps.decode(IntBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadBool)
        }
        XCTAssertThrowsError(try badBoolProps.decode(DoubleBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadBool)
        }
        XCTAssertThrowsError(try badBoolProps.decode(FloatBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadBool)
        }
        XCTAssertThrowsError(try badBoolProps.decode(DecimalBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadBool)
        }

        // Malformed float wire value decoded as String.
        let badFloatProps = Props(makeNode("swift", text: "BadFloat", children: [
            makeNode("prop", text: "NaN", props: ["name": "value", "type": "float"]),
        ]))
        let expectedBadFloat = PropsDecodingError.invalidValue(name: "value", expected: "float", actual: "NaN")

        XCTAssertThrowsError(try badFloatProps.decode(StringBox.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedBadFloat)
        }

        // Nested object path: sender.count
        struct NestedSenderString: Decodable {
            struct Sender: Decodable { let count: String }
            let sender: Sender
        }
        struct NestedSenderContainer: Decodable {
            struct Sender: Decodable { let count: NestedStub }
            let sender: Sender
        }
        struct NestedSenderArray: Decodable {
            struct Sender: Decodable { let count: [String] }
            let sender: Sender
        }

        let badNestedProps = Props(makeNode("swift", text: "BadNested", children: [
            makeNode("record", props: ["name": "sender"], children: [
                makeNode("prop", text: "oops", props: ["name": "count", "type": "int"]),
            ]),
        ]))
        let expectedSenderCount = PropsDecodingError.invalidValue(name: "sender.count", expected: "int", actual: "oops")

        XCTAssertThrowsError(try badNestedProps.decode(NestedSenderString.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedSenderCount)
        }
        XCTAssertThrowsError(try badNestedProps.decode(NestedSenderContainer.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedSenderCount)
        }
        XCTAssertThrowsError(try badNestedProps.decode(NestedSenderArray.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedSenderCount)
        }

        // Nested scalar list path: items[0]
        struct ItemsAsStrings: Decodable { let items: [String] }
        struct ItemsAsObjects: Decodable { let items: [NestedStub] }
        struct ItemsAsArrays: Decodable { let items: [[String]] }
        struct UnkeyedNestedProbe: Decodable {
            enum CodingKeys: String, CodingKey { case items }
            enum ChildKeys: String, CodingKey { case label }
            let nestedKeyedIndexAfterError: Int
            let nestedUnkeyedIndexAfterError: Int
            let nestedKeyedError: PropsDecodingError?
            let nestedUnkeyedError: PropsDecodingError?

            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)

                var listForKeyed = try keyed.nestedUnkeyedContainer(forKey: .items)
                do {
                    _ = try listForKeyed.nestedContainer(keyedBy: ChildKeys.self)
                    nestedKeyedError = nil
                } catch let error as PropsDecodingError {
                    nestedKeyedError = error
                }
                nestedKeyedIndexAfterError = listForKeyed.currentIndex

                var listForUnkeyed = try keyed.nestedUnkeyedContainer(forKey: .items)
                do {
                    _ = try listForUnkeyed.nestedUnkeyedContainer()
                    nestedUnkeyedError = nil
                } catch let error as PropsDecodingError {
                    nestedUnkeyedError = error
                }
                nestedUnkeyedIndexAfterError = listForUnkeyed.currentIndex
            }
        }

        let badListProps = Props(makeNode("swift", text: "BadList", children: [
            makeNode("props", props: ["name": "items"], children: [
                makeNode("prop", text: "oops", props: ["type": "int"]),
            ]),
        ]))
        let expectedItemsZero = PropsDecodingError.invalidValue(name: "items[0]", expected: "int", actual: "oops")

        XCTAssertThrowsError(try badListProps.decode(ItemsAsStrings.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedItemsZero)
        }
        XCTAssertThrowsError(try badListProps.decode(ItemsAsObjects.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedItemsZero)
        }
        XCTAssertThrowsError(try badListProps.decode(ItemsAsArrays.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, expectedItemsZero)
        }

        let unkeyedProbe = try badListProps.decode(UnkeyedNestedProbe.self)
        XCTAssertEqual(unkeyedProbe.nestedKeyedError, expectedItemsZero)
        XCTAssertEqual(unkeyedProbe.nestedUnkeyedError, expectedItemsZero)
        XCTAssertEqual(unkeyedProbe.nestedKeyedIndexAfterError, 0)
        XCTAssertEqual(unkeyedProbe.nestedUnkeyedIndexAfterError, 0)
    }

    func testPropsDecodeValidScalarTypeMismatchesAndNumericConversions() throws {
        struct Box<T: Decodable>: Decodable { let v: T }

        func propNode(_ text: String, type: String) -> Props {
            Props(makeNode("swift", text: "T", children: [
                makeNode("prop", text: text, props: ["name": "v", "type": type]),
            ]))
        }

        func assertTypeMismatch<T: Decodable>(
            _ target: T.Type,
            expectedType: Any.Type,
            props: Props,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            XCTAssertThrowsError(try props.decode(Box<T>.self), file: file, line: line) { error in
                guard case let DecodingError.typeMismatch(actualType, context) = error else {
                    return XCTFail("Expected typeMismatch(\(expectedType)), got \(error)", file: file, line: line)
                }
                XCTAssertTrue(actualType == expectedType, "Expected \(expectedType), got \(actualType)", file: file, line: line)
                XCTAssertEqual(context.codingPath.map(\.stringValue), ["v"], file: file, line: line)
            }
        }

        // Valid non-string scalars decoded as String, Date, URL, and UUID throw typeMismatch(String.self).
        for (text, wireType) in [("42", "int"), ("true", "bool"), ("1.5", "float")] {
            let props = propNode(text, type: wireType)
            assertTypeMismatch(String.self, expectedType: String.self, props: props)
            assertTypeMismatch(Date.self, expectedType: String.self, props: props)
            assertTypeMismatch(URL.self, expectedType: String.self, props: props)
            assertTypeMismatch(UUID.self, expectedType: String.self, props: props)
        }

        // Decimal from valid int succeeds; Decimal from valid string throws typeMismatch(Decimal.self).
        XCTAssertEqual(try propNode("42", type: "int").decode(Box<Decimal>.self).v, Decimal(42))
        assertTypeMismatch(Decimal.self, expectedType: Decimal.self, props: propNode("42", type: "string"))

        // Float from valid string/bool throws typeMismatch(Float.self).
        assertTypeMismatch(Float.self, expectedType: Float.self, props: propNode("1.5", type: "string"))
        assertTypeMismatch(Float.self, expectedType: Float.self, props: propNode("true", type: "bool"))

        // Non-Int FixedWidthInteger from exact float, out-of-range/fractional float, and valid string.
        XCTAssertEqual(try propNode("12.0", type: "float").decode(Box<UInt8>.self).v, 12)
        XCTAssertEqual(try propNode("12.0", type: "float").decode(Box<Int64>.self).v, 12)
        for badFloat in ["256.0", "3.5"] {
            XCTAssertThrowsError(try propNode(badFloat, type: "float").decode(Box<UInt8>.self)) { error in
                guard case let DecodingError.dataCorrupted(context) = error else {
                    return XCTFail("Expected dataCorrupted for \(badFloat), got \(error)")
                }
                XCTAssertEqual(context.codingPath.map(\.stringValue), ["v"])
            }
        }
        assertTypeMismatch(UInt8.self, expectedType: UInt8.self, props: propNode("12", type: "string"))
        assertTypeMismatch(Int64.self, expectedType: Int64.self, props: propNode("12", type: "string"))
    }
}
