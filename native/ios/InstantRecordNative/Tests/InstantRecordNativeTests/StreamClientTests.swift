import Foundation
import XCTest
@testable import InstantRecordNative

final class StreamClientTests: XCTestCase {
    private static let second: UInt64 = 1_000_000_000

    func testDeliversMultipleEventsWithLFLineEndings() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/lf.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[(event: String, store: AppHost.Store)]>([])
        let done = expectation(description: "two LF events delivered")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\nevent: change\ndata: {\"n\":1}\n\nid: 2\nevent: change\ndata: {\"n\":2}\n\n")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, eventStore in
                delivered.withLock { $0.append((event, eventStore)) }
            },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let items = delivered.current
        XCTAssertEqual(
            [
                "id: 1\nevent: change\ndata: {\"n\":1}\n\n",
                "id: 2\nevent: change\ndata: {\"n\":2}\n\n",
            ],
            items.map(\.event)
        )
        XCTAssertEqual([store, store], items.map(\.store))
    }

    func testDeliversMultipleEventsWithCRLFLineEndings() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/crlf.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[String]>([])
        let done = expectation(description: "two CRLF events delivered")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\r\nevent: change\r\ndata: {\"n\":1}\r\n\r\nid: 2\r\nevent: change\r\ndata: {\"n\":2}\r\n\r\n")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [
                "id: 1\nevent: change\ndata: {\"n\":1}\n\n",
                "id: 2\nevent: change\ndata: {\"n\":2}\n\n",
            ],
            delivered.current
        )
    }

    func testHandlesCRLineEndingsIgnoresEmptyFramesAndDiscardsIncompleteTrailingEvent() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/cr.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[String]>([])
        let done = expectation(description: "CR stream finished")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("\r\n\r\n\n\nid: 1\rdata: {\"n\":1}\r\r\r\n\r\nid: 2\r\ndata: {\"n\":2}\n\r\nid: 3\ndata: {\"partial\":")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [
                "id: 1\ndata: {\"n\":1}\n\n",
                "id: 2\ndata: {\"n\":2}\n\n",
            ],
            delivered.current
        )
    }

    func testForwardsStoreHeadersAndTransportPrepareHeadersOnOutgoingGetRequest() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(
            database: "/tmp/headers.sqlite3",
            endpoint: "http://\(host)/instant_record",
            headers: [
                "X-Instant-Record-Partition": "mailbox_id:support",
                "X-Custom-Tenant": "acme",
            ]
        )
        let captured = Locked<URLRequest?>(nil)
        let done = expectation(description: "request captured")

        StreamStubURLProtocol.register(id: host) { request, stub in
            captured.withLock { $0 = request }
            stub.sendResponse(statusCode: 200)
            stub.finish()
        }

        let transport = Transport(prepare: {
            $0.setValue("Bearer token-123", forHTTPHeaderField: "Authorization")
        })
        let client = StreamClient(
            transport: transport,
            address: { ("\(store.endpoint)/events?after=42", store) },
            feed: { _, _ in },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let request = captured.current
        XCTAssertEqual("GET", request?.httpMethod)
        XCTAssertEqual("http://\(host)/instant_record/events?after=42", request?.url?.absoluteString)
        XCTAssertEqual("mailbox_id:support", request?.value(forHTTPHeaderField: "X-Instant-Record-Partition"))
        XCTAssertEqual("acme", request?.value(forHTTPHeaderField: "X-Custom-Tenant"))
        XCTAssertEqual("Bearer token-123", request?.value(forHTTPHeaderField: "Authorization"))
    }

    func testPassesExactStoreCapturedWithEachRequestToFeed() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let firstStore = AppHost.Store(database: "/tmp/first.sqlite3", endpoint: "http://\(host)/first", headers: ["X-Store": "first"])
        let secondStore = AppHost.Store(database: "/tmp/second.sqlite3", endpoint: "http://\(host)/second", headers: ["X-Store": "second"])
        let currentStore = Locked<AppHost.Store>(firstStore)
        let delivered = Locked<[(event: String, store: AppHost.Store)]>([])
        let done = expectation(description: "two stores delivered")

        StreamStubURLProtocol.register(id: host) { request, stub in
            stub.sendResponse(statusCode: 200)
            if request.url?.path.hasPrefix("/first") == true {
                // Switch the active store before the first request's bytes arrive.
                currentStore.withLock { $0 = secondStore }
                stub.send("id: 1\ndata: {\"from\":\"first\"}\n\n")
            } else {
                stub.send("id: 2\ndata: {\"from\":\"second\"}\n\n")
            }
            stub.finish()
        }

        let sleepCount = Locked(0)
        let client = StreamClient(
            transport: Transport(),
            address: {
                let store = currentStore.current
                return ("\(store.endpoint)/events?after=0", store)
            },
            feed: { event, store in
                delivered.withLock { $0.append((event, store)) }
            },
            session: makeSession(),
            sleep: { _ in
                let count = sleepCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count >= 2 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let items = delivered.current
        XCTAssertEqual(2, items.count)
        XCTAssertEqual("id: 1\ndata: {\"from\":\"first\"}\n\n", items[0].event)
        XCTAssertEqual(firstStore, items[0].store)
        XCTAssertEqual("id: 2\ndata: {\"from\":\"second\"}\n\n", items[1].event)
        XCTAssertEqual(secondStore, items[1].store)
    }

    func testBackoffResetsToFiveSecondsAfterAcceptedConnectionDropsMidStream() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/reset.sqlite3", endpoint: "http://\(host)/instant_record")
        let attempts = Locked(0)
        let sleeps = Locked<[UInt64]>([])
        let delivered = Locked<[String]>([])
        let dropGate = Locked<(@Sendable () -> Void)?>(nil)
        let done = expectation(description: "backoff reset observed after mid-stream drop")

        StreamStubURLProtocol.register(id: host) { _, stub in
            let attempt = attempts.withLock { value -> Int in
                value += 1
                return value
            }
            switch attempt {
            case 1, 2:
                // Build backoff up to 20s (sleeps 5s then 10s).
                stub.fail(URLError(.cannotConnectToHost))
            case 3:
                // Accept 200, deliver one event, then drop mid-stream once feed has run.
                stub.sendResponse(statusCode: 200)
                dropGate.withLock { $0 = { stub.fail(URLError(.networkConnectionLost)) } }
                stub.send("id: 7\ndata: {\"live\":true}\n\n")
            default:
                stub.fail(URLError(.cannotConnectToHost))
            }
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
                let trigger = dropGate.withLock { gate -> (@Sendable () -> Void)? in
                    let action = gate
                    gate = nil
                    return action
                }
                trigger?()
            },
            session: makeSession(),
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 4 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(["id: 7\ndata: {\"live\":true}\n\n"], delivered.current)
        XCTAssertEqual(
            [5 * Self.second, 10 * Self.second, 5 * Self.second, 10 * Self.second],
            sleeps.current
        )
    }

    func testExponentialBackoffCapsAtSixtySecondsOnRepeatedFailures() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/backoff.sqlite3", endpoint: "http://\(host)/instant_record")
        let sleeps = Locked<[UInt64]>([])
        let done = expectation(description: "six backoff sleeps recorded")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.fail(URLError(.timedOut))
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { _, _ in XCTFail("failed requests must not feed events") },
            session: makeSession(),
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 6 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertEqual(
            [
                5 * Self.second,
                10 * Self.second,
                20 * Self.second,
                40 * Self.second,
                60 * Self.second,
                60 * Self.second,
            ],
            sleeps.current
        )
    }

    func testNon2xxStatusTriggersBackoffWithoutFeedingBody() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/non2xx.sqlite3", endpoint: "http://\(host)/instant_record")
        let sleeps = Locked<[UInt64]>([])
        let fed = Locked<[String]>([])
        let done = expectation(description: "non-2xx backoff recorded")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 503)
            stub.send("id: 99\ndata: {\"should_not_feed\":true}\n\n")
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                fed.withLock { $0.append(event) }
            },
            session: makeSession(),
            sleep: { nanoseconds in
                let count = sleeps.withLock { list -> Int in
                    list.append(nanoseconds)
                    return list.count
                }
                if count >= 2 {
                    done.fulfill()
                    try await Self.waitForCancellation()
                }
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        XCTAssertTrue(fed.current.isEmpty)
        XCTAssertEqual([5 * Self.second, 10 * Self.second], sleeps.current)
    }

    func testStartIsIdempotentAndStopCancelsCleanlyWithoutFurtherDeliveries() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/lifecycle.sqlite3", endpoint: "http://\(host)/instant_record")
        let requestCount = Locked(0)
        let delivered = Locked<[String]>([])
        let activeStub = Locked<StreamStubHandle?>(nil)
        let firstDelivered = expectation(description: "first live event delivered")
        let cancelled = expectation(description: "in-flight stream cancelled by stop")

        StreamStubURLProtocol.register(id: host) { _, stub in
            requestCount.withLock { $0 += 1 }
            activeStub.withLock { $0 = stub }
            stub.whenStopped { cancelled.fulfill() }
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"first\":true}\n\n")
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                let count = delivered.withLock { list -> Int in
                    list.append(event)
                    return list.count
                }
                if count == 1 {
                    firstDelivered.fulfill()
                }
            },
            session: makeSession(),
            sleep: { _ in try await Self.waitForCancellation() }
        )

        client.start()
        client.start()
        client.start()

        await fulfillment(of: [firstDelivered], timeout: 5)
        XCTAssertEqual(1, requestCount.current)

        client.stop()
        await fulfillment(of: [cancelled], timeout: 5)

        // Any bytes arriving after stop must never be delivered.
        activeStub.current?.send("id: 2\ndata: {\"after_stop\":true}\n\n")
        activeStub.current?.finish()
        await Task.yield()

        XCTAssertEqual(["id: 1\ndata: {\"first\":true}\n\n"], delivered.current)
        XCTAssertEqual(1, requestCount.current)
    }

    func testDeinitInvalidatesSessionWhileStopKeepsSessionReusable() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/deinit.sqlite3", endpoint: "http://\(host)/instant_record")
        let invalidated = Locked(false)
        let invalidatedExpectation = expectation(description: "URLSession invalidated on deinit")
        let firstRun = expectation(description: "first start delivered")
        let secondRun = expectation(description: "second start after stop delivered")
        let delivered = Locked<[String]>([])

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"ok\":true}\n\n")
            stub.finish()
        }

        let spy = SessionInvalidationSpy {
            invalidated.withLock { $0 = true }
            invalidatedExpectation.fulfill()
        }
        let session = makeSession(delegate: spy)

        let holder = LifetimeBox(
            StreamClient(
                transport: Transport(),
                address: { ("\(store.endpoint)/events?after=0", store) },
                feed: { event, _ in
                    let count = delivered.withLock { list -> Int in
                        list.append(event)
                        return list.count
                    }
                    if count == 1 { firstRun.fulfill() }
                    if count == 2 { secondRun.fulfill() }
                },
                session: session,
                sleep: { _ in try await Self.waitForCancellation() }
            )
        )

        holder.value?.start()
        await fulfillment(of: [firstRun], timeout: 5)
        holder.value?.stop()
        XCTAssertNotNil(holder.weakValue)
        XCTAssertFalse(invalidated.current, "stop() must keep the URLSession alive for a later start()")

        holder.value?.start()
        await fulfillment(of: [secondRun], timeout: 5)
        holder.value?.stop()
        XCTAssertNotNil(holder.weakValue)
        XCTAssertFalse(invalidated.current)

        holder.release()
        XCTAssertNil(holder.weakValue, "StreamClient should deallocate immediately once released")
        await fulfillment(of: [invalidatedExpectation], timeout: 5)
        XCTAssertTrue(invalidated.current)
    }

    func testDeinitWhileRunningCancelsInFlightStreamAndInvalidatesSession() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/deinit-running.sqlite3", endpoint: "http://\(host)/instant_record")
        let liveEventDelivered = expectation(description: "live stream delivered initial event and stayed open")
        let cancelled = expectation(description: "in-flight stream cancelled on deinit")
        let invalidated = expectation(description: "URLSession invalidated on deinit")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.whenStopped { cancelled.fulfill() }
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"live\":true}\n\n")
        }

        let spy = SessionInvalidationSpy { invalidated.fulfill() }
        let delivered = Locked(0)
        let holder = LifetimeBox(
            StreamClient(
                transport: Transport(),
                address: { ("\(store.endpoint)/events?after=0", store) },
                feed: { _, _ in
                    let count = delivered.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 1 { liveEventDelivered.fulfill() }
                },
                session: makeSession(delegate: spy),
                sleep: { _ in try await Self.waitForCancellation() }
            )
        )

        holder.value?.start()
        await fulfillment(of: [liveEventDelivered], timeout: 5)
        XCTAssertNotNil(holder.weakValue, "StreamClient must remain alive until explicitly released")

        holder.release()
        XCTAssertNil(holder.weakValue, "StreamClient should deallocate immediately once released")
        await fulfillment(of: [cancelled, invalidated], timeout: 5)
    }

    func testExchangeRejectsNewlineAddressAndFiltersUnsafeHeadersWhileKeepingValidAndEmptyHeaders() async {
        XCTAssertNil(StreamClient.exchange(address: "", headers: [:]))
        XCTAssertNil(StreamClient.exchange(address: "http://example.test/events\nX-Evil: 1", headers: [:]))
        XCTAssertNil(StreamClient.exchange(address: "http://example.test/events\rX-Evil: 1", headers: [:]))
        XCTAssertNil(StreamClient.exchange(address: "http://example.test/events\r\nAuthorization: Bearer evil", headers: [:]))
        XCTAssertNil(StreamClient.exchange(address: "http://example.test/events\0tail", headers: [:]))
        XCTAssertEqual(
            StreamClient.exchange(
                address: "http://example.test/events?after=0",
                headers: [
                    "X-Instant-Record-Partition": "team:1",
                    "X-Empty": "",
                    "X-CRLF": "ok\r\nAuthorization: Bearer evil",
                    "X-LF": "line1\nline2",
                    "X-NUL": "a\0b",
                    "Bad Name": "value",
                    "": "value",
                ]
            ),
            "GET http://example.test/events?after=0\nX-Empty: \nX-Instant-Record-Partition: team:1\n\n"
        )

        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(
            database: "/tmp/sanitized-headers.sqlite3",
            endpoint: "http://\(host)/instant_record",
            headers: [
                "X-Instant-Record-Partition": "mailbox:ops",
                "X-Empty": "",
                "X-Injected": "ok\r\nAuthorization: Bearer evil",
                "Bad Header": "ignored",
            ]
        )
        let captured = Locked<URLRequest?>(nil)
        let done = expectation(description: "sanitized request captured")

        StreamStubURLProtocol.register(id: host) { request, stub in
            captured.withLock { $0 = request }
            stub.sendResponse(statusCode: 200)
            stub.finish()
        }

        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { _, _ in },
            session: makeSession(),
            sleep: { _ in
                done.fulfill()
                try await Self.waitForCancellation()
            }
        )
        defer { client.stop() }

        client.start()
        await fulfillment(of: [done], timeout: 5)
        client.stop()

        let request = captured.current
        XCTAssertEqual("mailbox:ops", request?.value(forHTTPHeaderField: "X-Instant-Record-Partition"))
        XCTAssertEqual("", request?.value(forHTTPHeaderField: "X-Empty"))
        XCTAssertNil(request?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request?.value(forHTTPHeaderField: "X-Injected"))
        XCTAssertNil(request?.value(forHTTPHeaderField: "Bad Header"))
    }

    func testStopCalledInsideFeedPreventsFurtherEventsAndPostStreamSleep() async {
        let host = uniqueHost()
        defer { StreamStubURLProtocol.unregister(id: host) }

        let store = AppHost.Store(database: "/tmp/reentrant-stop.sqlite3", endpoint: "http://\(host)/instant_record")
        let delivered = Locked<[String]>([])
        let sleepCalls = Locked(0)
        let firstFed = expectation(description: "first event fed and stop invoked")

        StreamStubURLProtocol.register(id: host) { _, stub in
            stub.sendResponse(statusCode: 200)
            stub.send("id: 1\ndata: {\"n\":1}\n\nid: 2\ndata: {\"n\":2}\n\n")
            stub.finish()
        }

        let clientBox = Locked<StreamClient?>(nil)
        let client = StreamClient(
            transport: Transport(),
            address: { ("\(store.endpoint)/events?after=0", store) },
            feed: { event, _ in
                delivered.withLock { $0.append(event) }
                clientBox.current?.stop()
                firstFed.fulfill()
            },
            session: makeSession(),
            sleep: { _ in
                sleepCalls.withLock { $0 += 1 }
                try await Self.waitForCancellation()
            }
        )
        clientBox.withLock { $0 = client }
        defer {
            client.stop()
            clientBox.withLock { $0 = nil }
        }

        client.start()
        await fulfillment(of: [firstFed], timeout: 5)
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(["id: 1\ndata: {\"n\":1}\n\n"], delivered.current)
        XCTAssertEqual(0, sleepCalls.current)
    }

    func testConcurrentStartAndStopCallsAreThreadSafe() async {
        final class Box: @unchecked Sendable {
            let client: StreamClient
            init(_ client: StreamClient) { self.client = client }
        }
        let client = StreamClient(
            transport: Transport(),
            address: { nil },
            feed: { _, _ in },
            session: makeSession(),
            sleep: { _ in try await Self.waitForCancellation() }
        )
        let box = Box(client)
        defer { client.stop() }

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask {
                    if i.isMultiple(of: 2) {
                        box.client.start()
                    } else {
                        box.client.stop()
                    }
                }
            }
        }
        client.stop()
    }

    // MARK: - Helpers

    private func uniqueHost() -> String {
        "stream-\(UUID().uuidString.lowercased()).example"
    }

    private func makeSession(delegate: URLSessionDelegate? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamStubURLProtocol.self]
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private static func waitForCancellation() async throws {
        try await Task.sleep(nanoseconds: 10 * second)
    }
}

private final class LifetimeBox<Value: AnyObject> {
    var value: Value?
    weak var weakValue: Value?

    init(_ value: Value) {
        self.value = value
        self.weakValue = value
    }

    func release() {
        value = nil
    }
}

private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&value) }
    }

    var current: Value {
        lock.withLock { value }
    }
}

private final class SessionInvalidationSpy: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let onInvalidate: @Sendable () -> Void

    init(onInvalidate: @escaping @Sendable () -> Void) {
        self.onInvalidate = onInvalidate
    }

    func urlSession(_ session: URLSession, didBecomeInvalidWithError error: Error?) {
        onInvalidate()
    }
}

private final class StreamStubHandle: @unchecked Sendable {
    private let lock = NSLock()
    private weak var proto: StreamStubURLProtocol?
    private var stopped = false
    private var onStop: (@Sendable () -> Void)?

    func attach(_ proto: StreamStubURLProtocol) {
        lock.withLock { self.proto = proto }
    }

    private var activeProtocol: StreamStubURLProtocol? {
        lock.withLock { stopped ? nil : proto }
    }

    func whenStopped(_ action: @escaping @Sendable () -> Void) {
        let alreadyStopped: Bool = lock.withLock {
            if stopped { return true }
            onStop = action
            return false
        }
        if alreadyStopped { action() }
    }

    func sendResponse(statusCode: Int, headers: [String: String] = ["Content-Type": "text/event-stream"]) {
        guard let proto = activeProtocol, let url = proto.request.url,
              let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
    }

    func send(_ text: String) {
        guard let proto = activeProtocol else { return }
        proto.client?.urlProtocol(proto, didLoad: Data(text.utf8))
    }

    func finish() {
        guard let proto = activeProtocol else { return }
        proto.client?.urlProtocolDidFinishLoading(proto)
    }

    func fail(_ error: Error = URLError(.networkConnectionLost)) {
        guard let proto = activeProtocol else { return }
        proto.client?.urlProtocol(proto, didFailWithError: error)
    }

    func stop() {
        let callback: (@Sendable () -> Void)? = lock.withLock {
            stopped = true
            proto = nil
            let cb = onStop
            onStop = nil
            return cb
        }
        callback?()
    }
}

private final class StreamStubURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest, StreamStubHandle) -> Void

    private static let handlers = Locked<[String: Handler]>([:])

    static func register(id: String, handler: @escaping Handler) {
        handlers.withLock { $0[id] = handler }
    }

    static func unregister(id: String) {
        handlers.withLock { _ = $0.removeValue(forKey: id) }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    private let handle = StreamStubHandle()

    override func startLoading() {
        handle.attach(self)
        guard let host = request.url?.host else {
            handle.fail(URLError(.badURL))
            return
        }
        guard let handler = Self.handlers.withLock({ $0[host] }) else {
            handle.fail(URLError(.cannotFindHost))
            return
        }
        handler(request, handle)
    }

    override func stopLoading() {
        handle.stop()
    }
}
