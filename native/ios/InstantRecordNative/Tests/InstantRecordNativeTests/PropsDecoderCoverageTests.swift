import Foundation
import XCTest
@testable import InstantRecordNative

final class PropsDecoderCoverageTests: XCTestCase {
    private struct AllPrimitives: Equatable {
        let b: Bool, s: String, d: Double, f: Float, i: Int
        let i8: Int8, i16: Int16, i32: Int32, i64: Int64
        let u: UInt, u8: UInt8, u16: UInt16, u32: UInt32, u64: UInt64
    }

    private func prop(_ name: String, _ type: String, _ text: String) -> Node {
        makeNode("prop", text: text, props: ["name": name, "type": type])
    }

    private func scalar(_ type: String, _ text: String) -> Node {
        makeNode("prop", text: text, props: ["type": type])
    }

    func testPropsKeyedContainerDecodeIfPresentPrimitiveScalarOverloads() throws {
        struct OptionalPrimitives: Decodable, Equatable {
            let b: Bool?, s: String?, d: Double?, f: Float?, i: Int?
            let i8: Int8?, i16: Int16?, i32: Int32?, i64: Int64?
            let u: UInt?, u8: UInt8?, u16: UInt16?, u32: UInt32?, u64: UInt64?
        }
        struct Wrapper: Decodable { let nested: OptionalPrimitives }

        let allPresent = makeNode("swift", text: "AllOptionalPresent", children: [
            prop("b", "bool", "true"), prop("s", "string", "hello"),
            prop("d", "float", "2.5"), prop("f", "float", "1.25"), prop("i", "int", "-42"),
            prop("i8", "int", "-128"), prop("i16", "int", "-32768"),
            prop("i32", "int", "-2147483648"), prop("i64", "int", "-9223372036854775808"),
            prop("u", "int", "42"), prop("u8", "int", "255"), prop("u16", "int", "65535"),
            prop("u32", "int", "4294967295"), prop("u64", "int", "9223372036854775807"),
        ])
        XCTAssertEqual(
            try Props(allPresent).decode(OptionalPrimitives.self),
            OptionalPrimitives(
                b: true, s: "hello", d: 2.5, f: 1.25, i: -42,
                i8: .min, i16: .min, i32: .min, i64: .min,
                u: 42, u8: .max, u16: .max, u32: .max, u64: UInt64(Int.max)
            )
        )

        let allAbsent = try Props(makeNode("swift", text: "Empty")).decode(OptionalPrimitives.self)
        XCTAssertEqual(
            allAbsent,
            OptionalPrimitives(
                b: nil, s: nil, d: nil, f: nil, i: nil,
                i8: nil, i16: nil, i32: nil, i64: nil,
                u: nil, u8: nil, u16: nil, u32: nil, u64: nil
            )
        )

        let mismatchCases: [(String, String, String, Any.Type)] = [
            ("b", "string", "true", Bool.self), ("s", "int", "7", String.self),
            ("d", "string", "2.5", Double.self), ("f", "bool", "false", Float.self),
            ("i", "string", "1", Int.self), ("i8", "string", "1", Int8.self),
            ("i16", "string", "1", Int16.self), ("i32", "string", "1", Int32.self),
            ("i64", "string", "1", Int64.self), ("u", "string", "1", UInt.self),
            ("u8", "string", "1", UInt8.self), ("u16", "string", "1", UInt16.self),
            ("u32", "string", "1", UInt32.self), ("u64", "string", "1", UInt64.self),
        ]
        for (field, wireType, text, expectedType) in mismatchCases {
            let props = Props(makeNode("swift", text: "Mismatch", children: [
                makeNode("record", props: ["name": "nested"], children: [prop(field, wireType, text)]),
            ]))
            XCTAssertThrowsError(try props.decode(Wrapper.self), "Expected typeMismatch for \(field)") { error in
                guard case let DecodingError.typeMismatch(actualType, context) = error else {
                    return XCTFail("Expected typeMismatch for \(field), got \(error)")
                }
                XCTAssertTrue(actualType == expectedType, "Expected \(expectedType) for \(field), got \(actualType)")
                XCTAssertEqual(context.codingPath.map(\.stringValue), ["nested", field])
            }
        }

        let invalidValueCases: [(String, String, String, String)] = [
            ("b", "bool", "maybe", "bool"), ("s", "int", "oops", "int"),
            ("d", "float", "nan", "float"), ("f", "float", "inf", "float"),
            ("i", "int", "ten", "int"), ("i8", "int", "bad", "int"),
            ("i16", "int", "bad", "int"), ("i32", "int", "bad", "int"),
            ("i64", "int", "bad", "int"), ("u", "int", "bad", "int"),
            ("u8", "int", "bad", "int"), ("u16", "int", "bad", "int"),
            ("u32", "int", "bad", "int"), ("u64", "int", "bad", "int"),
        ]
        for (field, wireType, text, expected) in invalidValueCases {
            let props = Props(makeNode("swift", text: "Invalid", children: [
                makeNode("record", props: ["name": "nested"], children: [prop(field, wireType, text)]),
            ]))
            XCTAssertThrowsError(try props.decode(Wrapper.self), "Expected invalidValue for \(field)") { error in
                XCTAssertEqual(
                    error as? PropsDecodingError,
                    PropsDecodingError.invalidValue(name: "nested.\(field)", expected: expected, actual: text)
                )
            }
        }

        let objectForOptional = Props(makeNode("swift", text: "ObjectForOpt", children: [
            makeNode("record", props: ["name": "nested"], children: [
                makeNode("record", props: ["name": "i"], children: [prop("x", "int", "1")]),
            ]),
        ]))
        XCTAssertThrowsError(try objectForOptional.decode(Wrapper.self)) { error in
            guard case let DecodingError.typeMismatch(actualType, context) = error else {
                return XCTFail("Expected typeMismatch(Int.self), got \(error)")
            }
            XCTAssertTrue(actualType == Int.self, "Expected Int.self, got \(actualType)")
            XCTAssertEqual(context.codingPath.map(\.stringValue), ["nested", "i"])
        }
    }

    func testPropsSingleValueContainerConcreteAndGenericPrimitiveOverloads() throws {
        struct GenericSingle<T: Decodable>: Decodable {
            let value: T
            init(from decoder: any Decoder) throws {
                let single = try decoder.singleValueContainer()
                XCTAssertFalse(single.decodeNil())
                value = try single.decode(T.self)
            }
        }

        struct GenericPayload: Decodable {
            let b: GenericSingle<Bool>, s: GenericSingle<String>
            let d: GenericSingle<Double>, f: GenericSingle<Float>, i: GenericSingle<Int>
            let date: GenericSingle<Date>, url: GenericSingle<URL>
            let uuid: GenericSingle<UUID>, dec: GenericSingle<Decimal>, data: GenericSingle<Data>
        }

        struct ConcreteSingles: Decodable {
            enum CodingKeys: String, CodingKey {
                case b, s, d, f, i, i8, i16, i32, i64, u, u8, u16, u32, u64
            }
            let values: AllPrimitives

            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)
                values = AllPrimitives(
                    b: try keyed.superDecoder(forKey: .b).singleValueContainer().decode(Bool.self),
                    s: try keyed.superDecoder(forKey: .s).singleValueContainer().decode(String.self),
                    d: try keyed.superDecoder(forKey: .d).singleValueContainer().decode(Double.self),
                    f: try keyed.superDecoder(forKey: .f).singleValueContainer().decode(Float.self),
                    i: try keyed.superDecoder(forKey: .i).singleValueContainer().decode(Int.self),
                    i8: try keyed.superDecoder(forKey: .i8).singleValueContainer().decode(Int8.self),
                    i16: try keyed.superDecoder(forKey: .i16).singleValueContainer().decode(Int16.self),
                    i32: try keyed.superDecoder(forKey: .i32).singleValueContainer().decode(Int32.self),
                    i64: try keyed.superDecoder(forKey: .i64).singleValueContainer().decode(Int64.self),
                    u: try keyed.superDecoder(forKey: .u).singleValueContainer().decode(UInt.self),
                    u8: try keyed.superDecoder(forKey: .u8).singleValueContainer().decode(UInt8.self),
                    u16: try keyed.superDecoder(forKey: .u16).singleValueContainer().decode(UInt16.self),
                    u32: try keyed.superDecoder(forKey: .u32).singleValueContainer().decode(UInt32.self),
                    u64: try keyed.superDecoder(forKey: .u64).singleValueContainer().decode(UInt64.self)
                )
            }
        }

        let uuidStr = "550E8400-E29B-41D4-A716-446655440000"
        let props = Props(makeNode("swift", text: "Singles", children: [
            prop("b", "bool", "false"), prop("s", "string", "ok"),
            prop("d", "float", "6.25"), prop("f", "float", "3.5"), prop("i", "int", "-7"),
            prop("i8", "int", "127"), prop("i16", "int", "32767"),
            prop("i32", "int", "2147483647"), prop("i64", "int", "9223372036854775807"),
            prop("u", "int", "9"), prop("u8", "int", "250"), prop("u16", "int", "65000"),
            prop("u32", "int", "4000000000"), prop("u64", "int", "9000000000000000000"),
            prop("date", "date", "2026-11-19T06:21:00Z"),
            prop("url", "string", "https://example.com/single"),
            prop("uuid", "string", uuidStr), prop("dec", "float", "12.5"),
            prop("data", "string", Data("hi".utf8).base64EncodedString()),
        ]))

        let generic = try props.decode(GenericPayload.self)
        XCTAssertEqual(generic.b.value, false)
        XCTAssertEqual(generic.s.value, "ok")
        XCTAssertEqual(generic.d.value, 6.25)
        XCTAssertEqual(generic.f.value, 3.5)
        XCTAssertEqual(generic.i.value, -7)
        XCTAssertEqual(generic.date.value, Moment.date("2026-11-19T06:21:00Z"))
        XCTAssertEqual(generic.url.value, URL(string: "https://example.com/single"))
        XCTAssertEqual(generic.uuid.value, UUID(uuidString: uuidStr))
        XCTAssertEqual(generic.dec.value, Decimal(string: "12.5"))
        XCTAssertEqual(generic.data.value, Data("hi".utf8))

        XCTAssertEqual(
            try props.decode(ConcreteSingles.self).values,
            AllPrimitives(
                b: false, s: "ok", d: 6.25, f: 3.5, i: -7,
                i8: 127, i16: 32767, i32: 2_147_483_647, i64: Int64.max,
                u: 9, u8: 250, u16: 65000, u32: 4_000_000_000, u64: 9_000_000_000_000_000_000
            )
        )

        struct BadGenericSingle: Decodable { let bad: GenericSingle<Int> }
        let badGeneric = Props(makeNode("swift", text: "BadSingle", children: [prop("bad", "int", "nope")]))
        XCTAssertThrowsError(try badGeneric.decode(BadGenericSingle.self)) { error in
            XCTAssertEqual(error as? PropsDecodingError, .invalidValue(name: "bad", expected: "int", actual: "nope"))
        }

        struct ConcreteErrorProbe: Decodable {
            enum CodingKeys: String, CodingKey { case obj, badBool }
            let objMismatch: Bool
            let badBoolError: PropsDecodingError?

            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)
                do {
                    _ = try keyed.superDecoder(forKey: .obj).singleValueContainer().decode(Int.self)
                    objMismatch = false
                } catch DecodingError.typeMismatch(let expected, let context) {
                    objMismatch = (expected == Int.self && context.codingPath.map(\.stringValue) == ["obj"])
                }
                do {
                    _ = try keyed.superDecoder(forKey: .badBool).singleValueContainer().decode(Bool.self)
                    badBoolError = nil
                } catch let error as PropsDecodingError {
                    badBoolError = error
                }
            }
        }
        let concreteErrProps = Props(makeNode("swift", text: "SingleErr", children: [
            makeNode("record", props: ["name": "obj"], children: [prop("x", "int", "1")]),
            prop("badBool", "bool", "maybe"),
        ]))
        let errProbe = try concreteErrProps.decode(ConcreteErrorProbe.self)
        XCTAssertTrue(errProbe.objMismatch)
        XCTAssertEqual(errProbe.badBoolError, .invalidValue(name: "badBool", expected: "bool", actual: "maybe"))
    }

    func testPropsUnkeyedContainerConcretePrimitiveOverloadsAndIndexPreservationOnError() throws {
        struct UnkeyedPrimitives: Decodable {
            enum CodingKeys: String, CodingKey { case items, badBool, badInt }

            let values: AllPrimitives
            let indexStayedOnTypeMismatch: Bool
            let indexStayedOnOverflow: Bool
            let badBoolError: PropsDecodingError?
            let badBoolIndexAfterError: Int
            let badIntError: PropsDecodingError?
            let badIntIndexAfterError: Int

            init(from decoder: any Decoder) throws {
                let keyed = try decoder.container(keyedBy: CodingKeys.self)
                var items = try keyed.nestedUnkeyedContainer(forKey: .items)

                var mismatchPreserved = false
                do {
                    _ = try items.decode(Int.self)
                } catch DecodingError.typeMismatch(let expected, let context) {
                    mismatchPreserved = (expected == Int.self && context.codingPath.map(\.stringValue) == ["items", "Index 0"] && items.currentIndex == 0)
                }
                indexStayedOnTypeMismatch = mismatchPreserved

                let b = try items.decode(Bool.self)
                XCTAssertEqual(items.currentIndex, 1)
                let s = try items.decode(String.self)
                let d = try items.decode(Double.self)
                let f = try items.decode(Float.self)
                let i = try items.decode(Int.self)
                XCTAssertEqual(items.currentIndex, 5)

                var overflowPreserved = false
                do {
                    _ = try items.decode(UInt8.self)
                } catch DecodingError.dataCorrupted(let context) {
                    overflowPreserved = (context.codingPath.map(\.stringValue) == ["items", "Index 5"] && items.currentIndex == 5)
                }
                indexStayedOnOverflow = overflowPreserved

                values = AllPrimitives(
                    b: b, s: s, d: d, f: f, i: i,
                    i8: try items.decode(Int8.self), i16: try items.decode(Int16.self),
                    i32: try items.decode(Int32.self), i64: try items.decode(Int64.self),
                    u: try items.decode(UInt.self), u8: try items.decode(UInt8.self),
                    u16: try items.decode(UInt16.self), u32: try items.decode(UInt32.self),
                    u64: try items.decode(UInt64.self)
                )
                XCTAssertEqual(items.currentIndex, 14)
                XCTAssertTrue(items.isAtEnd)

                var badBoolList = try keyed.nestedUnkeyedContainer(forKey: .badBool)
                _ = try badBoolList.decode(String.self)
                do { _ = try badBoolList.decode(Bool.self); badBoolError = nil } catch let e as PropsDecodingError { badBoolError = e }
                badBoolIndexAfterError = badBoolList.currentIndex

                var badIntList = try keyed.nestedUnkeyedContainer(forKey: .badInt)
                do { _ = try badIntList.decode(UInt16.self); badIntError = nil } catch let e as PropsDecodingError { badIntError = e }
                badIntIndexAfterError = badIntList.currentIndex
            }
        }

        let props = Props(makeNode("swift", text: "UnkeyedPrimitives", children: [
            makeNode("props", props: ["name": "items"], children: [
                scalar("bool", "true"), scalar("string", "hello"), scalar("float", "4.5"),
                scalar("float", "2.25"), scalar("int", "-99"), scalar("int", "-12"),
                scalar("int", "-300"), scalar("int", "-70000"), scalar("int", "-5000000000"),
                scalar("int", "11"), scalar("int", "200"), scalar("int", "40000"),
                scalar("int", "3000000000"), scalar("int", "8000000000000000000"),
            ]),
            makeNode("props", props: ["name": "badBool"], children: [scalar("string", "first"), scalar("bool", "nah")]),
            makeNode("props", props: ["name": "badInt"], children: [scalar("int", "nan")]),
        ]))

        let decoded = try props.decode(UnkeyedPrimitives.self)
        XCTAssertEqual(
            decoded.values,
            AllPrimitives(
                b: true, s: "hello", d: 4.5, f: 2.25, i: -99,
                i8: -12, i16: -300, i32: -70_000, i64: -5_000_000_000,
                u: 11, u8: 200, u16: 40_000, u32: 3_000_000_000, u64: 8_000_000_000_000_000_000
            )
        )
        XCTAssertTrue(decoded.indexStayedOnTypeMismatch)
        XCTAssertTrue(decoded.indexStayedOnOverflow)
        XCTAssertEqual(decoded.badBoolError, .invalidValue(name: "badBool[1]", expected: "bool", actual: "nah"))
        XCTAssertEqual(decoded.badBoolIndexAfterError, 1)
        XCTAssertEqual(decoded.badIntError, .invalidValue(name: "badInt[0]", expected: "int", actual: "nan"))
        XCTAssertEqual(decoded.badIntIndexAfterError, 0)
    }

    func testPropsKeyedContainerContainsAcrossMapsAndMissingGenericKeyNotFound() throws {
        struct ContainsProbe: Decodable {
            enum CodingKeys: String, CodingKey { case scalar, nestedObject, recordList, scalarList, absent }
            let results: [Bool]

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                results = [
                    container.contains(.scalar),
                    container.contains(.nestedObject),
                    container.contains(.recordList),
                    container.contains(.scalarList),
                    container.contains(.absent),
                ]
            }
        }

        let props = Props(makeNode("swift", text: "Contains", children: [
            prop("scalar", "string", "v"),
            makeNode("record", props: ["name": "nestedObject"], children: [prop("label", "string", "ok")]),
            makeNode("props", props: ["name": "recordList"], children: [makeNode("record", children: [prop("id", "string", "r1")])]),
            makeNode("props", props: ["name": "scalarList"], children: [scalar("string", "tag")]),
        ]))
        XCTAssertEqual(try props.decode(ContainsProbe.self).results, [true, true, true, true, false])

        struct MissingDate: Decodable { let createdAt: Date }
        struct MissingURL: Decodable { let homepage: URL }
        struct MissingUUID: Decodable { let id: UUID }
        struct MissingNested: Decodable {
            struct Child: Decodable { let label: String }
            let child: Child
        }

        let empty = Props(makeNode("swift", text: "Empty"))
        func assertMissing<T: Decodable>(_ type: T.Type, key expectedKey: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertThrowsError(try empty.decode(type), file: file, line: line) { error in
                guard case let DecodingError.keyNotFound(key, context) = error else {
                    return XCTFail("Expected keyNotFound(\(expectedKey)), got \(error)", file: file, line: line)
                }
                XCTAssertEqual(key.stringValue, expectedKey, file: file, line: line)
                XCTAssertTrue(context.codingPath.isEmpty, file: file, line: line)
            }
        }
        assertMissing(MissingDate.self, key: "createdAt")
        assertMissing(MissingURL.self, key: "homepage")
        assertMissing(MissingUUID.self, key: "id")
        assertMissing(MissingNested.self, key: "child")
    }

    func testPropsDecodeDoubleAndBoolScalarListsAndDoubleTypeMismatch() throws {
        struct ScalarLists: Decodable, Equatable {
            let weights: [Double]
            let flags: [Bool]
        }

        let listProps = Props(makeNode("swift", text: "ScalarLists", children: [
            makeNode("props", props: ["name": "weights"], children: [scalar("float", "1.5"), scalar("int", "4"), scalar("float", "-0.25")]),
            makeNode("props", props: ["name": "flags"], children: [scalar("bool", "true"), scalar("bool", "false")]),
        ]))
        XCTAssertEqual(try listProps.decode(ScalarLists.self), ScalarLists(weights: [1.5, 4.0, -0.25], flags: [true, false]))

        struct DoubleBox: Decodable { let v: Double }
        for (text, wireType) in [("3.14", "string"), ("true", "bool")] {
            let props = Props(makeNode("swift", text: "DoubleMismatch", children: [prop("v", wireType, text)]))
            XCTAssertThrowsError(try props.decode(DoubleBox.self)) { error in
                guard case let DecodingError.typeMismatch(expectedType, context) = error else {
                    return XCTFail("Expected typeMismatch(Double.self) for \(wireType), got \(error)")
                }
                XCTAssertTrue(expectedType == Double.self, "Expected Double.self, got \(expectedType)")
                XCTAssertEqual(context.codingPath.map(\.stringValue), ["v"])
            }
        }
    }

    func testPropsDecodeFallbackStringHandlingForEmptyAndUnrecognizedWireTypes() throws {
        struct FallbackPayload: Decodable, Equatable {
            let emptyType: String
            let customTag: String
            let tags: [String]
        }

        let props = Props(makeNode("swift", text: "FallbackTypes", children: [
            prop("emptyType", "", "plain-empty"),
            prop("customTag", "custom_tag", "tagged-value"),
            makeNode("props", props: ["name": "tags"], children: [scalar("", "a"), scalar("custom_tag", "b")]),
        ]))

        let json = try props.jsonObject()
        let decoded = try props.decode(FallbackPayload.self)

        XCTAssertEqual(json["emptyType"] as? String, "plain-empty")
        XCTAssertEqual(json["customTag"] as? String, "tagged-value")
        XCTAssertEqual(json["tags"] as? [String], ["a", "b"])
        XCTAssertEqual(decoded.emptyType, json["emptyType"] as? String)
        XCTAssertEqual(decoded.customTag, json["customTag"] as? String)
        XCTAssertEqual(decoded.tags, json["tags"] as? [String])
    }

    func testPropsDecodeScalarOnlySpecialTypesRejectNonValueNodesWithAccuratePaths() throws {
        struct Inner<T: Decodable>: Decodable { let value: T }
        struct NestedWrapper<T: Decodable>: Decodable { let nested: Inner<T> }
        struct OptionalInner<T: Decodable>: Decodable { let value: T? }
        struct OptionalWrapper<T: Decodable>: Decodable { let nested: OptionalInner<T> }
        struct ListBox<T: Decodable>: Decodable { let items: [T] }

        let nonValueNodes: [(String, Node, String)] = [
            ("object", makeNode("record", props: ["name": "value"], children: [prop("x", "string", "1")]), "object"),
            ("recordList", makeNode("props", props: ["name": "value"], children: [makeNode("record", children: [prop("x", "string", "1")])]), "array"),
            ("scalarList", makeNode("props", props: ["name": "value"], children: [scalar("string", "1")]), "array"),
        ]

        func assertTypeMismatch<Root: Decodable>(
            _ rootType: Root.Type,
            expectedType: Any.Type,
            props: Props,
            expectedPath: [String],
            expectedFound: String,
            contextLabel: String,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            XCTAssertThrowsError(try props.decode(rootType), "Expected typeMismatch for \(contextLabel)", file: file, line: line) { error in
                guard case let DecodingError.typeMismatch(actualType, context) = error else {
                    return XCTFail("Expected typeMismatch(\(expectedType)) for \(contextLabel), got \(error)", file: file, line: line)
                }
                XCTAssertTrue(actualType == expectedType, "Expected \(expectedType) for \(contextLabel), got \(actualType)", file: file, line: line)
                XCTAssertEqual(context.codingPath.map(\.stringValue), expectedPath, file: file, line: line)
                XCTAssertTrue(context.debugDescription.contains("found \(expectedFound) instead"), context.debugDescription, file: file, line: line)
            }
        }

        for (kind, node, expectedFound) in nonValueNodes {
            let props = Props(makeNode("swift", text: "NonValue-\(kind)", children: [
                makeNode("record", props: ["name": "nested"], children: [node]),
            ]))
            assertTypeMismatch(NestedWrapper<Date>.self, expectedType: Date.self, props: props, expectedPath: ["nested", "value"], expectedFound: expectedFound, contextLabel: "Date/\(kind)")
            assertTypeMismatch(NestedWrapper<URL>.self, expectedType: URL.self, props: props, expectedPath: ["nested", "value"], expectedFound: expectedFound, contextLabel: "URL/\(kind)")
            assertTypeMismatch(NestedWrapper<Decimal>.self, expectedType: Decimal.self, props: props, expectedPath: ["nested", "value"], expectedFound: expectedFound, contextLabel: "Decimal/\(kind)")
            assertTypeMismatch(OptionalWrapper<Date>.self, expectedType: Date.self, props: props, expectedPath: ["nested", "value"], expectedFound: expectedFound, contextLabel: "Date?/\(kind)")
            assertTypeMismatch(OptionalWrapper<URL>.self, expectedType: URL.self, props: props, expectedPath: ["nested", "value"], expectedFound: expectedFound, contextLabel: "URL?/\(kind)")
            assertTypeMismatch(OptionalWrapper<Decimal>.self, expectedType: Decimal.self, props: props, expectedPath: ["nested", "value"], expectedFound: expectedFound, contextLabel: "Decimal?/\(kind)")
        }

        let recordListProps = Props(makeNode("swift", text: "RecordListScalarOnly", children: [
            makeNode("props", props: ["name": "items"], children: [
                makeNode("record", children: [prop("x", "string", "1")]),
            ]),
        ]))
        assertTypeMismatch(ListBox<Date>.self, expectedType: Date.self, props: recordListProps, expectedPath: ["items", "Index 0"], expectedFound: "object", contextLabel: "[Date]/recordList")
        assertTypeMismatch(ListBox<URL>.self, expectedType: URL.self, props: recordListProps, expectedPath: ["items", "Index 0"], expectedFound: "object", contextLabel: "[URL]/recordList")
        assertTypeMismatch(ListBox<Decimal>.self, expectedType: Decimal.self, props: recordListProps, expectedPath: ["items", "Index 0"], expectedFound: "object", contextLabel: "[Decimal]/recordList")
    }
}
