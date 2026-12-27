import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import InstantRecordNative

final class DropAndDialogModifiersTests: XCTestCase {
    // MARK: - on-drop Parser Parity

    func testOnDropSpecMatchesRubyVocabularyValidation() {
        XCTAssertEqual(
            DropAndDialogModifiers.onDropSpec("dropped"),
            DropAndDialogModifiers.OnDropSpec(targetedLocal: nil, action: "dropped")
        )
        XCTAssertEqual(
            DropAndDialogModifiers.onDropSpec("local:set status dropped"),
            DropAndDialogModifiers.OnDropSpec(targetedLocal: nil, action: "local:set status dropped")
        )
        XCTAssertEqual(
            DropAndDialogModifiers.onDropSpec("$targeted; dropped"),
            DropAndDialogModifiers.OnDropSpec(targetedLocal: "targeted", action: "dropped")
        )
        XCTAssertEqual(
            DropAndDialogModifiers.onDropSpec("$drop_over ; local:set dropped yes"),
            DropAndDialogModifiers.OnDropSpec(targetedLocal: "drop_over", action: "local:set dropped yes")
        )

        let invalid = [
            "",
            "   ",
            "\t",
            "\u{00A0}",
            " dropped",
            "dropped ",
            "\u{00A0}dropped",
            "dropped\u{00A0}",
            "dropped\u{2003}",
            "drop\nped",
            "drop\rped",
            "drop\u{000B}ped",
            "drop\u{000C}ped",
            "drop\u{0085}ped",
            "drop\u{2028}ped",
            "drop\u{2029}ped",
            "$",
            "$targeted",
            "$targeted;",
            "$targeted;   ",
            "$targeted; \u{00A0}",
            "$; dropped",
            "$ ; dropped",
            "$bad name; dropped",
            "$bad\u{00A0}name; dropped",
            "$targeted; a; b",
            "; dropped",
            "a; b",
            "dropped;",
        ]
        for raw in invalid {
            XCTAssertNil(DropAndDialogModifiers.onDropSpec(raw), "expected onDropSpec to reject \(raw.debugDescription)")
        }
    }

    func testOnDropStylePlanResolvesLastValidEntry() {
        let entries: [(name: String, value: String)] = [
            ("padding", "8"),
            ("on-drop", "first_drop"),
            ("on-drop", "$hovering; second_drop"),
            ("on-drop", "$bad;"),
        ]
        let plan = DropAndDialogModifiers.OnDropStylePlan.resolve(from: entries)
        XCTAssertEqual(
            plan,
            DropAndDialogModifiers.OnDropStylePlan(
                spec: DropAndDialogModifiers.OnDropSpec(targetedLocal: "hovering", action: "second_drop"),
                anchorIndex: 2
            )
        )

        XCTAssertNil(DropAndDialogModifiers.OnDropStylePlan.resolve(from: [("on-drop", ""), ("on-drop", "$broken")]))
    }

    // MARK: - on-drop Plain-Text Async Delivery

    func testOnDropValuesEncodesPayloadMatchingDropAndPasteShape() {
        let spec = DropAndDialogModifiers.OnDropSpec(targetedLocal: nil, action: "dropped")
        XCTAssertNil(spec.values(items: []))
        XCTAssertEqual(
            spec.values(items: ["https://example.com/a", "Line \"2\""]),
            [
                "text": "https://example.com/a",
                "items": #"["https://example.com/a","Line \"2\""]"#,
                "count": "2",
            ]
        )
    }

    @MainActor
    func testOnDropRejectsNonPlainTextProvidersWithoutCallingPerform() {
        let spec = DropAndDialogModifiers.OnDropSpec(targetedLocal: nil, action: "dropped")
        var performed = false

        let emptyAccepted = spec.handle(providers: []) { _, _ in performed = true }
        XCTAssertFalse(emptyAccepted)
        XCTAssertFalse(performed)

        let jsonProvider = NSItemProvider()
        jsonProvider.registerDataRepresentation(forTypeIdentifier: UTType.json.identifier, visibility: .all) { completion in
            completion(Data("{}".utf8), nil)
            return nil
        }
        let nonTextAccepted = spec.handle(providers: [jsonProvider]) { _, _ in performed = true }
        XCTAssertFalse(nonTextAccepted)
        XCTAssertFalse(performed)

        let urlProvider = NSItemProvider()
        urlProvider.registerDataRepresentation(forTypeIdentifier: UTType.url.identifier, visibility: .all) { completion in
            completion(Data("https://example.com".utf8), nil)
            return nil
        }
        let urlAccepted = spec.handle(providers: [urlProvider]) { _, _ in performed = true }
        XCTAssertFalse(urlAccepted)
        XCTAssertFalse(performed)
    }

    @MainActor
    func testOnDropDecodesUTF16PlainTextWithAndWithoutBOMAndExternalPlainText() throws {
        let spec = DropAndDialogModifiers.OnDropSpec(targetedLocal: nil, action: "dropped_utf16")

        let utf16NoBOM = NSItemProvider()
        let noBOMData = try XCTUnwrap("Café no BOM".data(using: .utf16LittleEndian))
        utf16NoBOM.registerDataRepresentation(forTypeIdentifier: UTType.utf16PlainText.identifier, visibility: .all) { completion in
            completion(noBOMData, nil)
            return nil
        }

        let utf16WithBOM = NSItemProvider()
        let withBOMData = try XCTUnwrap("Hello BOM 🌍".data(using: .utf16))
        utf16WithBOM.registerDataRepresentation(forTypeIdentifier: UTType.utf16PlainText.identifier, visibility: .all) { completion in
            completion(withBOMData, nil)
            return nil
        }

        let utf16External = NSItemProvider()
        let externalData = try XCTUnwrap("External UTF-16".data(using: .utf16))
        utf16External.registerDataRepresentation(forTypeIdentifier: UTType.utf16ExternalPlainText.identifier, visibility: .all) { completion in
            completion(externalData, nil)
            return nil
        }

        let delivered = expectation(description: "UTF-16 plain text providers decoded in order")
        var receivedAction: String?
        var receivedPayload: [String: String]?

        let accepted = spec.handle(providers: [utf16NoBOM, utf16WithBOM, utf16External]) { action, payload in
            receivedAction = action
            receivedPayload = payload
            delivered.fulfill()
        }

        XCTAssertTrue(accepted)
        wait(for: [delivered], timeout: 2.0)
        XCTAssertEqual(receivedAction, "dropped_utf16")
        XCTAssertEqual(
            receivedPayload,
            [
                "text": "Café no BOM",
                "items": #"["Café no BOM","Hello BOM 🌍","External UTF-16"]"#,
                "count": "3",
            ]
        )
    }

    private final class LockedBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Value

        init(_ initial: Value) {
            self.storage = initial
        }

        func withValue<T>(_ body: (inout Value) -> T) -> T {
            lock.withLock { body(&storage) }
        }
    }

    private final class AsyncSignal: @unchecked Sendable {
        private let lock = NSLock()
        private var signaled = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func signal() {
            let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                signaled = true
                let list = waiters
                waiters = []
                return list
            }
            for waiter in ready { waiter.resume() }
        }

        func wait() async {
            await withCheckedContinuation { continuation in
                let alreadySignaled = lock.withLock { () -> Bool in
                    if signaled { return true }
                    waiters.append(continuation)
                    return false
                }
                if alreadySignaled { continuation.resume() }
            }
        }
    }

    private final class ControllableTextProvider: @unchecked Sendable {
        let provider = NSItemProvider()
        let started = AsyncSignal()
        let cancelled = AsyncSignal()
        private let lock = NSLock()
        private var storedProgress: Progress?
        private var cancelHandlerInvoked = false
        private var completionHandler: ((Data?, (any Error)?) -> Void)?

        init() {
            provider.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { [weak self] completion in
                let progress = Progress(totalUnitCount: 1)
                progress.cancellationHandler = { [weak self] in
                    guard let self else { return }
                    self.lock.withLock {
                        self.cancelHandlerInvoked = true
                    }
                    self.cancelled.signal()
                }
                self?.lock.withLock {
                    self?.storedProgress = progress
                    self?.completionHandler = completion
                }
                self?.started.signal()
                return progress
            }
        }

        var isProgressCancelled: Bool {
            lock.withLock { storedProgress?.isCancelled ?? false }
        }

        var didInvokeCancelHandler: Bool {
            lock.withLock { cancelHandlerInvoked }
        }

        func finish(text: String) {
            let handler = lock.withLock { () -> ((Data?, (any Error)?) -> Void)? in
                let current = completionHandler
                completionHandler = nil
                return current
            }
            handler?(Data(text.utf8), nil)
        }
    }

    @MainActor
    private func makeHost(engine: FakeEngine = FakeEngine(), views: Screens = Screens()) -> AppHost {
        AppHost(
            engine: engine,
            root: Route("editor"),
            views: views,
            store: { _ in AppHost.Store(database: "", endpoint: "") },
            exchange: { _ in "200\n" },
            clock: ManualClock(),
            reachability: ManualReachability()
        )
    }

    @MainActor
    private func drainMainActor() async {
        await Task { @MainActor in }.value
        await Task { @MainActor in }.value
    }

    func testTextDropCollectorIgnoresDuplicateCallbacksForSameIndex() {
        let deliveries = LockedBox<[[String]]>([])
        let collector = DropAndDialogModifiers.TextDropCollector(count: 2) { items in
            deliveries.withValue { $0.append(items) }
        }

        collector.record("first", at: 0)
        collector.record("duplicate-first", at: 0)
        collector.record(nil, at: 0)

        XCTAssertTrue(deliveries.withValue { $0.isEmpty }, "duplicate callbacks for index 0 must not fire completion before index 1 settles")

        collector.record("second", at: 1)
        collector.record("late-second", at: 1)

        XCTAssertEqual(deliveries.withValue { $0 }, [["first", "second"]])
    }

    @MainActor
    func testOnDropDeliversPlainTextItemsInOrderOnMainActor() {
        let spec = DropAndDialogModifiers.OnDropSpec(targetedLocal: "drop_over", action: "dropped_text")

        // First provider finishes after the second to verify original ordering is preserved.
        let delayedFirst = NSItemProvider()
        delayedFirst.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { completion in
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.04) {
                completion(Data("First café".utf8), nil)
            }
            return nil
        }

        // Second provider mirrors `on-drag`'s NSItemProvider(object: NSString).
        let fastSecond = NSItemProvider(object: "Second item" as NSString)

        // Third provider does not conform to plainText and must be ignored.
        let ignoredBinary = NSItemProvider()
        ignoredBinary.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(Data([0x89, 0x50]), nil)
            return nil
        }

        let delivered = expectation(description: "plain text drop delivered on MainActor")
        var receivedAction: String?
        var receivedPayload: [String: String]?
        var deliveredOnMain = false

        let accepted = spec.handle(providers: [delayedFirst, ignoredBinary, fastSecond]) { action, payload in
            deliveredOnMain = Thread.isMainThread
            receivedAction = action
            receivedPayload = payload
            delivered.fulfill()
        }

        XCTAssertTrue(accepted)
        wait(for: [delivered], timeout: 2.0)
        XCTAssertTrue(deliveredOnMain)
        XCTAssertEqual(receivedAction, "dropped_text")
        XCTAssertEqual(
            receivedPayload,
            [
                "text": "First café",
                "items": #"["First café","Second item"]"#,
                "count": "2",
            ]
        )
    }

    @MainActor
    func testOnDropIgnoresProvidersThatFailOrReturnInvalidUTF8() {
        let spec = DropAndDialogModifiers.OnDropSpec(targetedLocal: nil, action: "dropped")

        let invalidUTF8 = NSItemProvider()
        invalidUTF8.registerDataRepresentation(forTypeIdentifier: UTType.plainText.identifier, visibility: .all) { completion in
            completion(Data([0xFF, 0xFE]), nil)
            return nil
        }
        let validText = NSItemProvider(object: "Survivor" as NSString)

        let delivered = expectation(description: "valid provider still delivers")
        var received: [String: String]?

        let accepted = spec.handle(providers: [invalidUTF8, validText]) { _, payload in
            received = payload
            delivered.fulfill()
        }

        XCTAssertTrue(accepted)
        wait(for: [delivered], timeout: 2.0)
        XCTAssertEqual(received, ["text": "Survivor", "items": #"["Survivor"]"#, "count": "1"])
    }

    func testTextDropCollectorCancelCancelsProgressesAndSuppressesLateCompletion() async {
        let deliveries = LockedBox<[[String]]>([])
        let collector = DropAndDialogModifiers.TextDropCollector(count: 2) { items in
            deliveries.withValue { $0.append(items) }
        }

        let firstCancelled = AsyncSignal()
        let firstProgress = Progress(totalUnitCount: 1)
        firstProgress.cancellationHandler = { firstCancelled.signal() }

        let secondCancelled = AsyncSignal()
        let secondProgress = Progress(totalUnitCount: 1)
        secondProgress.cancellationHandler = { secondCancelled.signal() }

        collector.register(firstProgress)
        collector.register(secondProgress)
        collector.record("first", at: 0)

        XCTAssertTrue(collector.cancel(), "Cancelling an active collector must return true")
        XCTAssertTrue(collector.isCancelled)
        XCTAssertFalse(collector.cancel(), "Repeated cancel must return false")
        XCTAssertTrue(firstProgress.isCancelled)
        XCTAssertTrue(secondProgress.isCancelled)
        await firstCancelled.wait()
        await secondCancelled.wait()

        // Progress registered after cancellation must be cancelled immediately.
        let lateProgress = Progress(totalUnitCount: 1)
        collector.register(lateProgress)
        XCTAssertTrue(lateProgress.isCancelled)

        // Settling remaining indices after cancellation must not invoke completion.
        collector.record("second", at: 1)
        XCTAssertTrue(deliveries.withValue { $0.isEmpty })
    }

    @MainActor
    func testTextDropCollectorCancelSuppressesQueuedMainActorDeliveryTask() async {
        let deliveries = LockedBox<[[String]]>([])
        let collector = DropAndDialogModifiers.TextDropCollector(count: 1, mainActorCompletion: { items in
            deliveries.withValue { $0.append(items) }
        })

        // Record on MainActor enqueues the MainActor delivery task; cancelling before yielding aborts it.
        collector.record("queued-before-cancel", at: 0)
        XCTAssertTrue(collector.cancel(), "Cancelling while MainActor delivery is queued must return true")
        XCTAssertFalse(collector.cancel())

        await drainMainActor()
        XCTAssertTrue(deliveries.withValue { $0.isEmpty }, "Cancelled queued MainActor delivery must not fire")
    }

    @MainActor
    func testLoadPlainTextItemsCancellableCancelsProgressAndSuppressesLateCompletion() async throws {
        // Non-plain-text providers return nil without creating a handle.
        let nonTextProvider = NSItemProvider()
        nonTextProvider.registerDataRepresentation(forTypeIdentifier: UTType.json.identifier, visibility: .all) { completion in
            completion(Data("{}".utf8), nil)
            return nil
        }
        XCTAssertNil(DropAndDialogModifiers.loadPlainTextItemsCancellable(from: [nonTextProvider]) { _ in })

        let controllable = ControllableTextProvider()
        let delivered = LockedBox<[[String]]>([])
        let handle = try XCTUnwrap(
            DropAndDialogModifiers.loadPlainTextItemsCancellable(from: [controllable.provider]) { items in
                delivered.withValue { $0.append(items) }
            }
        )

        await controllable.started.wait()
        XCTAssertTrue(handle.cancel())
        XCTAssertTrue(handle.isCancelled)
        XCTAssertFalse(handle.cancel())
        await controllable.cancelled.wait()
        XCTAssertTrue(controllable.isProgressCancelled, "Cancelling handle must cancel NSItemProvider Progress")
        XCTAssertTrue(controllable.didInvokeCancelHandler)

        // Simulate a non-cooperative provider completing after cancellation.
        controllable.finish(text: "stale-after-cancel")
        await drainMainActor()
        XCTAssertTrue(delivered.withValue { $0.isEmpty }, "Cancelled drop handle must suppress late completion")
    }

    @MainActor
    func testDropControllerCancelsOnReplacementDisappearAndDeinit() async throws {
        let spec = try XCTUnwrap(DropAndDialogModifiers.onDropSpec("$hover; dropped_text"))
        let controller = DropAndDialogModifiers.DropController()
        let delivered = LockedBox<[(String, [String: String])]>([])

        // 1. Replacement cancels previous provider Progress and suppresses stale delivery.
        let first = ControllableTextProvider()
        XCTAssertTrue(
            controller.handle(spec: spec, providers: [first.provider]) { action, payload in
                delivered.withValue { $0.append((action, payload)) }
            }
        )
        await first.started.wait()

        let secondDone = AsyncSignal()
        let secondProvider = NSItemProvider(object: "Fresh drop" as NSString)
        XCTAssertTrue(
            controller.handle(spec: spec, providers: [secondProvider]) { action, payload in
                delivered.withValue { $0.append((action, payload)) }
                secondDone.signal()
            }
        )
        await first.cancelled.wait()
        XCTAssertTrue(first.isProgressCancelled, "New drop must cancel superseded provider Progress")
        await secondDone.wait()

        // Non-cooperative first provider finishes late: must not overwrite or fire again.
        first.finish(text: "Stale drop")
        await drainMainActor()

        let afterReplace = delivered.withValue { $0 }
        XCTAssertEqual(afterReplace.count, 1)
        XCTAssertEqual(afterReplace.first?.0, "dropped_text")
        XCTAssertEqual(afterReplace.first?.1["text"], "Fresh drop")
        XCTAssertFalse(controller.cancel(), "Controller must be idle once latest drop completes")

        // 2. Disappear (`controller.cancel()`) cancels Progress and suppresses late completion.
        delivered.withValue { $0.removeAll() }
        let disappearProvider = ControllableTextProvider()
        XCTAssertTrue(
            controller.handle(spec: spec, providers: [disappearProvider.provider]) { action, payload in
                delivered.withValue { $0.append((action, payload)) }
            }
        )
        await disappearProvider.started.wait()

        XCTAssertTrue(controller.cancel())
        XCTAssertFalse(controller.cancel())
        await disappearProvider.cancelled.wait()
        XCTAssertTrue(disappearProvider.isProgressCancelled)

        disappearProvider.finish(text: "After disappear")
        await drainMainActor()
        XCTAssertTrue(delivered.withValue { $0.isEmpty })

        // 3. Teardown (`deinit`) cancels active Progress outside locks without retaining controller.
        weak var weakScoped: DropAndDialogModifiers.DropController?
        let deinitProvider = ControllableTextProvider()
        do {
            let scoped = DropAndDialogModifiers.DropController()
            weakScoped = scoped
            XCTAssertTrue(
                scoped.handle(spec: spec, providers: [deinitProvider.provider]) { action, payload in
                    delivered.withValue { $0.append((action, payload)) }
                }
            )
            await deinitProvider.started.wait()
        }

        XCTAssertNil(weakScoped, "In-flight drop load must not retain DropController")
        await deinitProvider.cancelled.wait()
        XCTAssertTrue(deinitProvider.isProgressCancelled, "Deinit must cancel active NSItemProvider Progress")

        deinitProvider.finish(text: "After deinit")
        await drainMainActor()
        XCTAssertTrue(delivered.withValue { $0.isEmpty })
    }

    @MainActor
    func testOnDropActionDelivererAndControllerDoNotRetainAppHost() async throws {
        // Live AppHost receives delivered drop actions.
        let liveEngine = FakeEngine()
        let liveHost = makeHost(engine: liveEngine)
        liveHost.locals.of(liveHost.root).declare("dropped_flag ")
        let liveSpec = try XCTUnwrap(DropAndDialogModifiers.onDropSpec("local:set dropped_flag yes"))
        let liveDeliver = DropAndDialogModifiers.actionDeliverer(route: liveHost.root, host: liveHost, args: [:])
        let liveDone = AsyncSignal()
        let liveController = DropAndDialogModifiers.DropController()
        XCTAssertTrue(
            liveController.handle(spec: liveSpec, providers: [NSItemProvider(object: "hello" as NSString)]) { action, payload in
                liveDeliver(action, payload)
                liveDone.signal()
            }
        )
        await liveDone.wait()
        XCTAssertEqual(liveHost.locals.of(liveHost.root).box("dropped_flag").value, "yes")

        // In-flight drop holding actionDeliverer must not retain AppHost.
        let engine = FakeEngine()
        weak var weakHost: AppHost?
        let spec = try XCTUnwrap(DropAndDialogModifiers.onDropSpec("dropped"))
        let controller = DropAndDialogModifiers.DropController()
        let controllable = ControllableTextProvider()
        let orphanDelivered = AsyncSignal()
        do {
            let host = makeHost(engine: engine)
            weakHost = host
            let deliver = DropAndDialogModifiers.actionDeliverer(route: host.root, host: host, args: ["source": "drop"])
            XCTAssertTrue(
                controller.handle(spec: spec, providers: [controllable.provider]) { action, payload in
                    deliver(action, payload)
                    orphanDelivered.signal()
                }
            )
            await controllable.started.wait()
        }

        XCTAssertNil(weakHost, "In-flight OnDrop load and actionDeliverer must not retain AppHost")

        controllable.finish(text: "orphan-drop")
        await orphanDelivered.wait()
        XCTAssertTrue(engine.calls.isEmpty, "Deallocated AppHost must not receive late OnDrop action")
    }

    @MainActor
    func testTextDropCollectorClaimsDeliveryAtomicallyAndSkipsAlreadySettledProgress() async {
        // 1. Calling cancel() from inside MainActor completion must return false because delivery was claimed atomically.
        let cancelDuringDelivery = LockedBox<Bool?>(nil)
        let delivered = AsyncSignal()
        let collectorBox = LockedBox<DropAndDialogModifiers.TextDropCollector?>(nil)
        let collector = DropAndDialogModifiers.TextDropCollector(count: 1, mainActorCompletion: { _ in
            let cancelled = collectorBox.withValue { $0 }?.cancel()
            cancelDuringDelivery.withValue { $0 = cancelled }
            delivered.signal()
        })
        collectorBox.withValue { $0 = collector }

        collector.record("hello", at: 0)
        await delivered.wait()
        XCTAssertEqual(cancelDuringDelivery.withValue { $0 }, false, "cancel() after delivery is claimed must report false")

        // 2. Registering a Progress for an already-settled provider index must not retain or cancel it later.
        let multi = DropAndDialogModifiers.TextDropCollector(count: 2) { _ in }
        let settledProgress = Progress(totalUnitCount: 1)
        let pendingProgress = Progress(totalUnitCount: 1)

        multi.record("sync-first", at: 0)
        multi.register(settledProgress, at: 0)
        multi.register(pendingProgress, at: 1)

        XCTAssertTrue(multi.cancel())
        XCTAssertFalse(settledProgress.isCancelled, "Already-settled provider Progress must not be cancelled")
        XCTAssertTrue(pendingProgress.isCancelled, "Pending provider Progress must be cancelled")
    }

    @MainActor
    func testTextDropCollectorHandlesZeroAndNegativeCountsWithoutTrappingOrLeaking() async {
        final class LifetimeToken: @unchecked Sendable {}

        for invalidCount in [0, -1, Int.min] {
            let syncDeliveries = LockedBox<[[String]]>([])
            weak var weakSyncToken: LifetimeToken?
            let syncCollector: DropAndDialogModifiers.TextDropCollector
            do {
                let token = LifetimeToken()
                weakSyncToken = token
                syncCollector = DropAndDialogModifiers.TextDropCollector(count: invalidCount) { items in
                    _ = token
                    syncDeliveries.withValue { $0.append(items) }
                }
            }
            XCTAssertNil(weakSyncToken, "Non-positive count (\(invalidCount)) sync collector must release completion closure immediately")
            syncCollector.record("ignored", at: 0)
            syncCollector.record("ignored", at: -1)
            let preCancelProgress = Progress(totalUnitCount: 1)
            syncCollector.register(preCancelProgress, at: 0)
            XCTAssertFalse(preCancelProgress.isCancelled)
            XCTAssertFalse(syncCollector.cancel())
            XCTAssertTrue(syncCollector.isCancelled)
            let postCancelProgress = Progress(totalUnitCount: 1)
            syncCollector.register(postCancelProgress, at: 0)
            XCTAssertTrue(postCancelProgress.isCancelled)
            XCTAssertTrue(syncDeliveries.withValue { $0.isEmpty })

            let mainDeliveries = LockedBox<[[String]]>([])
            weak var weakMainToken: LifetimeToken?
            let mainCollector: DropAndDialogModifiers.TextDropCollector
            do {
                let token = LifetimeToken()
                weakMainToken = token
                mainCollector = DropAndDialogModifiers.TextDropCollector(count: invalidCount, mainActorCompletion: { items in
                    _ = token
                    mainDeliveries.withValue { $0.append(items) }
                })
            }
            XCTAssertNil(weakMainToken, "Non-positive count (\(invalidCount)) main-actor collector must release completion closure immediately")
            mainCollector.record("ignored", at: 0)
            mainCollector.record("ignored", at: -1)
            XCTAssertFalse(mainCollector.cancel())
            await drainMainActor()
            XCTAssertTrue(mainDeliveries.withValue { $0.isEmpty })
        }
    }

    // MARK: - file-dialog-directory Parser Parity

    func testFileDialogDirectoryMapsSafeEnumValuesAndRejectsArbitraryPaths() {
        XCTAssertEqual(DropAndDialogModifiers.fileDialogDirectory("documents"), .documents)
        XCTAssertEqual(DropAndDialogModifiers.fileDialogDirectory("documents")?.url, .documentsDirectory)
        XCTAssertEqual(DropAndDialogModifiers.fileDialogDirectory("caches"), .caches)
        XCTAssertEqual(DropAndDialogModifiers.fileDialogDirectory("caches")?.url, .cachesDirectory)
        XCTAssertEqual(DropAndDialogModifiers.fileDialogDirectory("temporary"), .temporary)
        XCTAssertEqual(DropAndDialogModifiers.fileDialogDirectory("temporary")?.url, .temporaryDirectory)

        let invalid = [
            "",
            "   ",
            "Documents",
            " documents",
            "documents ",
            "\u{00A0}documents",
            "documents\u{00A0}",
            "/tmp",
            "../documents",
            "desktop",
            "home",
        ]
        for raw in invalid {
            XCTAssertNil(DropAndDialogModifiers.fileDialogDirectory(raw), "expected fileDialogDirectory to reject \(raw.debugDescription)")
        }
    }

    // MARK: - dismissal-confirmation Parser Parity

    func testDismissalConfirmationSpecMatchesRubyVocabularyValidation() {
        XCTAssertEqual(
            DropAndDialogModifiers.dismissalConfirmationSpec("Discard changes?; $dirty; Discard; discard_draft"),
            DropAndDialogModifiers.DismissalConfirmationSpec(
                title: "Discard changes?",
                presented: "dirty",
                confirmLabel: "Discard",
                action: "discard_draft"
            )
        )
        XCTAssertEqual(
            DropAndDialogModifiers.dismissalConfirmationSpec("Leave? ; $unsaved ; Leave ; local:set unsaved false"),
            DropAndDialogModifiers.DismissalConfirmationSpec(
                title: "Leave?",
                presented: "unsaved",
                confirmLabel: "Leave",
                action: "local:set unsaved false"
            )
        )

        let invalid = [
            "",
            "   ",
            " Discard?; $dirty; Discard; act",
            "Discard?; $dirty; Discard; act ",
            "\u{00A0}Discard?; $dirty; Discard; act",
            "Discard?; $dirty; Discard; act\u{00A0}",
            "Discard?; $dirty; Discard; act\u{2003}",
            "Discard?\nNow; $dirty; Discard; act",
            "Discard?; $dirty\r; Discard; act",
            "Discard?; $dirty\u{000B}; Discard; act",
            "Discard?; $dirty\u{000C}; Discard; act",
            "Discard?; $dirty\u{0085}; Discard; act",
            "Discard?; $dirty\u{2028}; Discard; act",
            "Discard?; $dirty\u{2029}; Discard; act",
            "Discard?",
            "Discard?; $dirty",
            "Discard?; $dirty; Discard",
            "Discard?; $dirty; Discard; act; extra",
            "; $dirty; Discard; act",
            "   ; $dirty; Discard; act",
            "\u{00A0}; $dirty; Discard; act",
            "Discard?; dirty; Discard; act",
            "Discard?; $; Discard; act",
            "Discard?; $ ; Discard; act",
            "Discard?; $bad name; Discard; act",
            "Discard?; $bad\u{00A0}name; Discard; act",
            "Discard?; $dirty; ; act",
            "Discard?; $dirty; \u{00A0}; act",
            "Discard?; $dirty; Discard;",
            "Discard?; $dirty; Discard;   ",
            "Discard?; $dirty; Discard; \u{00A0}",
        ]
        for raw in invalid {
            XCTAssertNil(
                DropAndDialogModifiers.dismissalConfirmationSpec(raw),
                "expected dismissalConfirmationSpec to reject \(raw.debugDescription)"
            )
        }
    }

    func testDismissalConfirmationStylePlanResolvesLastValidEntry() {
        let entries: [(name: String, value: String)] = [
            ("dismissal-confirmation", "First?; $a; Yes; first"),
            ("dismissal-confirmation", "Second?; $b; Discard; second"),
            ("dismissal-confirmation", "Broken; missing_dollar; Discard; act"),
        ]
        let plan = DropAndDialogModifiers.DismissalConfirmationStylePlan.resolve(from: entries)
        XCTAssertEqual(
            plan,
            DropAndDialogModifiers.DismissalConfirmationStylePlan(
                spec: DropAndDialogModifiers.DismissalConfirmationSpec(
                    title: "Second?",
                    presented: "b",
                    confirmLabel: "Discard",
                    action: "second"
                ),
                anchorIndex: 1
            )
        )
        XCTAssertNil(DropAndDialogModifiers.DismissalConfirmationStylePlan.resolve(from: [("dismissal-confirmation", "invalid")]))
    }

    // MARK: - Fast-Path Exclusions & Structural Identity

    @MainActor
    func testModifiersAreExcludedFromBoxAndTypographyFastPaths() {
        for style in [
            "on-drop dropped",
            "file-dialog-directory documents",
            "dismissal-confirmation Discard?; $dirty; Discard; discard",
        ] {
            let parsed = ParsedStyle.of(style)
            XCTAssertNil(parsed.boxSpec, "\(style) must not match StyledBox fast path")
            XCTAssertNil(parsed.typographySpec, "\(style) must not match StyledTypography fast path")
        }
    }

    #if os(macOS)
    private final class StateProbeBox {
        var tokens: [UUID] = []
        var appearCount = 0
    }

    private struct StatefulProbeView: View {
        @State private var token = UUID()
        let box: StateProbeBox

        var body: some View {
            let _ = record()
            Text("Probe \(token.uuidString.prefix(4))")
                .onAppear { box.appearCount += 1 }
        }

        private func record() {
            if box.tokens.last != token {
                box.tokens.append(token)
            }
        }
    }

    @MainActor
    func testDismissalConfirmationAndOnDropPreserveChildStateAcrossLocalToggles() throws {
        let box = StateProbeBox()
        var views = Screens()
        views.register("DialogStateProbe") { _, _ in StatefulProbeView(box: box) }
        let host = makeHost(views: views)
        host.locals.of(host.root).declare("dirty false\ndrop_over false")

        let node = Node(
            kind: "stack",
            id: "editor-root",
            text: "",
            action: "",
            params: [:],
            args: [:],
            props: [
                "with": """
                on-drop $drop_over; dropped_text
                file-dialog-directory documents
                dismissal-confirmation Discard draft?; $dirty; Discard; discard_draft
                """,
            ],
            children: [
                Node(kind: "swift", id: "", text: "DialogStateProbe", action: "", params: [:], args: [:], props: [:], children: []),
            ]
        )

        let hosting = NSHostingView(rootView: NodeView(node: node, route: host.root, host: host).frame(width: 240, height: 120))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.orderOut(nil) }

        func pump() {
            for _ in 0..<3 {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                hosting.layoutSubtreeIfNeeded()
            }
        }

        pump()
        let initialToken = try XCTUnwrap(box.tokens.first, "state probe should mount")
        XCTAssertEqual(box.appearCount, 1)

        // Toggling dismissal-confirmation's $dirty local must not reset child @State.
        host.write("true", to: "dirty", on: host.root, moving: false)
        pump()
        XCTAssertEqual(box.tokens, [initialToken], "enabling dismissal-confirmation must preserve child @State")

        host.write("false", to: "dirty", on: host.root, moving: false)
        pump()
        XCTAssertEqual(box.tokens, [initialToken], "disabling dismissal-confirmation must preserve child @State")

        // Toggling on-drop's $drop_over local must not reset child @State.
        host.write("true", to: "drop_over", on: host.root, moving: false)
        pump()
        XCTAssertEqual(box.tokens, [initialToken], "toggling on-drop targeted local must preserve child @State")
        XCTAssertEqual(box.appearCount, 1)
    }

    @MainActor
    func testDismissalConfirmationTracksLocalStateBoxAcrossLiveWrites() throws {
        let host = makeHost()
        host.locals.of(host.root).declare("dirty false")
        // Seed host.typed to ensure DismissalConfirmationStep reads LocalState.Box directly
        // rather than short-circuiting through unobserved host.typed.
        host.typed[host.root] = ["dirty": "false"]

        let spec = try XCTUnwrap(DropAndDialogModifiers.dismissalConfirmationSpec("Discard draft?; $dirty; Discard; discard_draft"))
        let step = DismissalConfirmationStep(spec: spec, route: host.root, host: host, args: [:])

        let changeCount = LockedBox(0)

        let initial = withObservationTracking {
            step.shouldPresent
        } onChange: {
            changeCount.withValue { $0 += 1 }
        }
        XCTAssertFalse(initial)
        XCTAssertEqual(changeCount.withValue { $0 }, 0)

        host.write("true", to: "dirty", on: host.root, moving: false)
        XCTAssertEqual(changeCount.withValue { $0 }, 1, "writing true must trigger @Observable LocalState.Box tracking")

        let afterTrue = withObservationTracking {
            step.shouldPresent
        } onChange: {
            changeCount.withValue { $0 += 1 }
        }
        XCTAssertTrue(afterTrue)

        host.write("false", to: "dirty", on: host.root, moving: false)
        XCTAssertEqual(changeCount.withValue { $0 }, 2, "writing false must trigger @Observable LocalState.Box tracking")
        XCTAssertFalse(step.shouldPresent)
    }
    #endif
}
