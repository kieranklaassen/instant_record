import Foundation
import XCTest
@testable import InstantRecordNative

final class HTTPEngineTests: XCTestCase {
    func testRenderAndActionPostToExpectedEndpointsAndReturnBodies() {
        var sent: [String] = []
        let engine = HTTPEngine(server: "http://localhost:3000/instant_record") { request in
            sent.append(request)
            if request.hasPrefix("POST http://localhost:3000/instant_record/native/render\n") {
                return "200\n{\"kind\":\"screen\"}"
            }
            return "204\n"
        }

        XCTAssertEqual(engine.call("render", "{\"screen\":\"inbox\"}"), "{\"kind\":\"screen\"}")
        XCTAssertEqual(engine.call("action", "{\"screen\":\"inbox\",\"action\":\"archive\"}"), "")
        XCTAssertEqual(engine.error(), "")
        XCTAssertEqual(
            sent,
            [
                "POST http://localhost:3000/instant_record/native/render\n{\"screen\":\"inbox\"}",
                "POST http://localhost:3000/instant_record/native/action\n{\"screen\":\"inbox\",\"action\":\"archive\"}",
            ]
        )
    }

    func testIgnoredEntriesReturnEmptyWithoutCallingExchangeOrClearingError() {
        var exchanges = 0
        let engine = HTTPEngine(server: "http://localhost:3000/instant_record") { _ in
            exchanges += 1
            return "500\nBoom"
        }

        XCTAssertEqual(engine.call("sync", "http://example.test"), "")
        XCTAssertEqual(engine.call("sync_plan", ""), "")
        XCTAssertEqual(engine.call("cursor", ""), "")
        XCTAssertEqual(engine.call("notices", "{}"), "")
        XCTAssertEqual(engine.call("request", "/"), "")
        XCTAssertEqual(exchanges, 0)

        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(engine.error(), "Boom")
        XCTAssertEqual(engine.call("sync", "http://example.test"), "")
        XCTAssertEqual(engine.error(), "Boom")
        XCTAssertEqual(exchanges, 1)
    }

    func testNormalizesSingleAndMultipleTrailingSlashesOnServer() {
        var singleSent: [String] = []
        let single = HTTPEngine(server: "http://localhost:3000/instant_record/") { request in
            singleSent.append(request)
            return "200\n{}"
        }
        XCTAssertEqual(single.call("render", "{}"), "{}")
        XCTAssertEqual(singleSent, ["POST http://localhost:3000/instant_record/native/render\n{}"])

        var multiSent: [String] = []
        let multiple = HTTPEngine(server: "http://localhost:3000/instant_record///") { request in
            multiSent.append(request)
            return Transport.offline
        }
        XCTAssertNil(multiple.call("action", "{}"))
        XCTAssertEqual(multiSent, ["POST http://localhost:3000/instant_record/native/action\n{}"])
        XCTAssertEqual(multiple.error(), "The server at http://localhost:3000/instant_record did not answer.")
    }

    func testOfflineResponseReportsUnreachableServer() {
        let engine = HTTPEngine(server: "http://localhost:3000/instant_record") { _ in Transport.offline }

        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(engine.error(), "The server at http://localhost:3000/instant_record did not answer.")
    }

    func testHTTPErrorUsesBodyWhenPresentAndFallbackMessageWhenEmpty() {
        var replies = [
            "422\nValidation failed",
            "500\n",
            "502\n   \n\t ",
            "503",
        ]
        let engine = HTTPEngine(server: "http://localhost:3000/instant_record/") { _ in
            replies.removeFirst()
        }

        XCTAssertNil(engine.call("action", "{}"))
        XCTAssertEqual(engine.error(), "Validation failed")

        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(engine.error(), "The server at http://localhost:3000/instant_record answered 500.")

        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(engine.error(), "The server at http://localhost:3000/instant_record answered 502.")

        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(engine.error(), "The server at http://localhost:3000/instant_record answered 503.")
    }

    func testSubsequentSuccessfulCallClearsPreviousError() {
        var replies = [
            Transport.offline,
            "200\n{\"kind\":\"screen\"}",
            "500\nInternal error",
            "204\n",
        ]
        let engine = HTTPEngine(server: "http://localhost:3000/instant_record") { _ in
            replies.removeFirst()
        }

        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(engine.error(), "The server at http://localhost:3000/instant_record did not answer.")

        XCTAssertEqual(engine.call("render", "{}"), "{\"kind\":\"screen\"}")
        XCTAssertEqual(engine.error(), "")

        XCTAssertNil(engine.call("action", "{}"))
        XCTAssertEqual(engine.error(), "Internal error")

        XCTAssertEqual(engine.call("action", "{}"), "")
        XCTAssertEqual(engine.error(), "")
    }

    func testEngineLifecycleDefaultsAndPublicTransportInitializer() {
        #if DEBUG
        let previousOffline = Development.offline
        Development.offline = true
        defer { Development.offline = previousOffline }
        #endif

        let engine = HTTPEngine(server: "http://example.test/instant_record/", transport: Transport(timeout: 1))
        XCTAssertFalse(engine.syncs)
        XCTAssertTrue(engine.boot(database: "/tmp/ignored.sqlite3"))
        XCTAssertTrue(engine.open(database: "/tmp/ignored.sqlite3"))
        XCTAssertEqual(engine.notice(), "")
        XCTAssertEqual(engine.error(), "")
        engine.onExchange { _ in "200\n" }

        #if DEBUG
        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(engine.error(), "The server at http://example.test/instant_record did not answer.")
        #endif
    }

    func testTrimsWhitespaceAndNewlinesAroundServerBeforeStrippingSlashes() {
        var sent: [String] = []
        let engine = HTTPEngine(server: " \n http://localhost:3000/instant_record/// \t\n ") { request in
            sent.append(request)
            return Transport.offline
        }

        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(sent, ["POST http://localhost:3000/instant_record/native/render\n{}"])
        XCTAssertEqual(engine.error(), "The server at http://localhost:3000/instant_record did not answer.")
    }

    func testEmptyOrMalformedReplyReportsUnreachableServer() {
        var replies = ["", "not-a-status\nsome body"]
        let engine = HTTPEngine(server: "http://localhost:3000/instant_record") { _ in
            replies.removeFirst()
        }

        XCTAssertNil(engine.call("render", "{}"))
        XCTAssertEqual(engine.error(), "The server at http://localhost:3000/instant_record did not answer.")

        XCTAssertNil(engine.call("action", "{}"))
        XCTAssertEqual(engine.error(), "The server at http://localhost:3000/instant_record did not answer.")
    }

    func testConcurrentCallAndErrorAccessIsThreadSafe() async {
        final class Box: @unchecked Sendable {
            let engine: HTTPEngine
            init(_ engine: HTTPEngine) { self.engine = engine }
        }
        let box = Box(HTTPEngine(server: "http://localhost:3000/instant_record") { request in
            request.contains("\"fail\"") ? "500\nBoom" : "200\n{\"ok\":true}"
        })

        let validErrors: Set<String> = ["", "Boom"]
        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<80 {
                group.addTask {
                    if i.isMultiple(of: 2) {
                        _ = box.engine.call("render", i.isMultiple(of: 4) ? "{\"fail\":true}" : "{}")
                    }
                    return validErrors.contains(box.engine.error())
                }
            }
            for await ok in group {
                XCTAssertTrue(ok)
            }
        }
    }
}
