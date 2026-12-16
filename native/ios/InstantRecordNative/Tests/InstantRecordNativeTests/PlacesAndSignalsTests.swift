import Foundation
import XCTest
@testable import InstantRecordNative

final class PlacesAndSignalsTests: XCTestCase {
    // MARK: - Places (Route helpers)

    func testRouteViewCreatesSwiftRouteWithParams() {
        let plain = Route.view("MapView")
        XCTAssertEqual(plain.screen, "swift:MapView")
        XCTAssertEqual(plain.params, [:])
        XCTAssertEqual(plain.viewName, "MapView")
        XCTAssertNil(plain.pagePath)
        XCTAssertFalse(plain.isScreen)

        let withParams = Route.view("OrderMap", ["id": "42", "zoom": "high"])
        XCTAssertEqual(withParams.screen, "swift:OrderMap")
        XCTAssertEqual(withParams.params, ["id": "42", "zoom": "high"])
        XCTAssertEqual(withParams.viewName, "OrderMap")
        XCTAssertNil(withParams.pagePath)
        XCTAssertFalse(withParams.isScreen)
    }

    func testRoutePageCreatesPageRoute() {
        let route = Route.page("/orders/1")
        XCTAssertEqual(route.screen, "page:/orders/1")
        XCTAssertEqual(route.params, [:])
        XCTAssertEqual(route.pagePath, "/orders/1")
        XCTAssertNil(route.viewName)
        XCTAssertFalse(route.isScreen)
    }

    func testPlainRouteIsScreenAndPrefixEdgeCases() {
        let screen = Route("thread", ["id": "m1"])
        XCTAssertNil(screen.viewName)
        XCTAssertNil(screen.pagePath)
        XCTAssertTrue(screen.isScreen)

        let emptyView = Route.view("")
        XCTAssertEqual(emptyView.viewName, "")
        XCTAssertNil(emptyView.pagePath)
        XCTAssertFalse(emptyView.isScreen)

        let emptyPage = Route.page("")
        XCTAssertEqual(emptyPage.pagePath, "")
        XCTAssertNil(emptyPage.viewName)
        XCTAssertFalse(emptyPage.isScreen)

        XCTAssertEqual(Route.view("Module:Detail").viewName, "Module:Detail")
        XCTAssertEqual(Route.page("/items/a:b").pagePath, "/items/a:b")

        let other = Route("other:thing")
        XCTAssertNil(other.viewName)
        XCTAssertNil(other.pagePath)
        XCTAssertTrue(other.isScreen)
    }

    // MARK: - PageSignals JSON decoding

    func testPageSignalsDecodesFullPayloadWithNestedMenuNavbarFabAndToast() throws {
        let json = """
        {
          "url": "https://app.test/orders",
          "drawn": true,
          "tabs": true,
          "form": false,
          "navbar": {
            "title": "Orders",
            "pullToRefresh": true,
            "buttons": [
              {
                "title": "Filter",
                "icon": "line.3.horizontal.decrease",
                "leading": true,
                "inTitle": true,
                "items": [
                  { "title": "Open", "href": "/orders?state=open", "selected": true },
                  { "title": "Archive All", "click": "#archive-all", "destructive": true, "replace": true }
                ]
              },
              {
                "title": "Share",
                "icon": "square.and.arrow.up",
                "share": true,
                "shareURL": "https://app.test/orders"
              }
            ],
            "segments": [
              { "title": "All", "href": "/orders", "selected": true },
              { "title": "Mine", "href": "/orders?mine=1" }
            ],
            "submit": { "title": "Save", "click": "submit_form" }
          },
          "fab": {
            "title": "New",
            "icon": "plus",
            "href": "/orders/new",
            "color": "#2563EB"
          },
          "badges": {
            "inbox": "5",
            "activity": "true",
            "archive": "0"
          },
          "toast": {
            "message": "Saved",
            "icon": "checkmark.circle"
          }
        }
        """

        let signals = try JSONDecoder().decode(PageSignals.self, from: Data(json.utf8))
        XCTAssertEqual(signals.url, "https://app.test/orders")
        XCTAssertEqual(signals.drawn, true)
        XCTAssertTrue(signals.tabs)
        XCTAssertFalse(signals.form)

        let navbar = try XCTUnwrap(signals.navbar)
        XCTAssertEqual(navbar.title, "Orders")
        XCTAssertTrue(navbar.pullToRefresh)
        XCTAssertEqual(navbar.buttons.count, 2)
        XCTAssertTrue(navbar.buttons[0].leading)
        XCTAssertTrue(navbar.buttons[0].inTitle)
        XCTAssertEqual(navbar.buttons[0].items.count, 2)
        XCTAssertEqual(navbar.buttons[0].items[0].title, "Open")
        XCTAssertEqual(navbar.buttons[0].items[0].href, "/orders?state=open")
        XCTAssertTrue(navbar.buttons[0].items[0].selected)
        XCTAssertFalse(navbar.buttons[0].items[0].destructive)
        XCTAssertEqual(navbar.buttons[0].items[1].title, "Archive All")
        XCTAssertEqual(navbar.buttons[0].items[1].click, "#archive-all")
        XCTAssertTrue(navbar.buttons[0].items[1].destructive)
        XCTAssertTrue(navbar.buttons[0].items[1].replace)

        XCTAssertTrue(navbar.buttons[1].share)
        XCTAssertEqual(navbar.buttons[1].shareURL, "https://app.test/orders")

        XCTAssertEqual(navbar.segments.map(\.title), ["All", "Mine"])
        XCTAssertEqual(navbar.submit?.title, "Save")
        XCTAssertEqual(navbar.submit?.click, "submit_form")

        XCTAssertEqual(signals.fab?.title, "New")
        XCTAssertEqual(signals.fab?.icon, "plus")
        XCTAssertEqual(signals.fab?.href, "/orders/new")
        XCTAssertEqual(signals.fab?.color, "#2563EB")

        XCTAssertEqual(signals.toast?.message, "Saved")
        XCTAssertEqual(signals.toast?.icon, "checkmark.circle")
    }

    func testPageSignalsItemDefaultsWhenFieldsAreOmitted() throws {
        let item = try JSONDecoder().decode(PageSignals.Item.self, from: Data("{}".utf8))
        XCTAssertEqual(item.title, "")
        XCTAssertEqual(item.icon, "")
        XCTAssertNil(item.href)
        XCTAssertNil(item.click)
        XCTAssertFalse(item.leading)
        XCTAssertFalse(item.inTitle)
        XCTAssertNil(item.color)
        XCTAssertFalse(item.selected)
        XCTAssertFalse(item.destructive)
        XCTAssertFalse(item.replace)
        XCTAssertFalse(item.share)
        XCTAssertNil(item.shareURL)
        XCTAssertTrue(item.items.isEmpty)

        let minimalJSON = """
        {
          "url": "https://app.test/edit",
          "tabs": false,
          "form": true,
          "badges": {},
          "toast": { "message": "Draft saved" }
        }
        """
        let signals = try JSONDecoder().decode(PageSignals.self, from: Data(minimalJSON.utf8))
        XCTAssertNil(signals.drawn)
        XCTAssertFalse(signals.tabs)
        XCTAssertTrue(signals.form)
        XCTAssertNil(signals.navbar)
        XCTAssertNil(signals.fab)
        XCTAssertEqual(signals.toast?.message, "Draft saved")
        XCTAssertNil(signals.toast?.icon)
    }

    // MARK: - PageSignals.badge(for:)

    func testPageSignalsBadgeNormalizesEmptyZeroFalseTrueAndPreservesValues() throws {
        let json = """
        {
          "url": "https://app.test/",
          "tabs": true,
          "form": false,
          "badges": {
            "empty": "",
            "zero": "0",
            "off": "false",
            "dot": "true",
            "count": "12",
            "plus": "99+",
            "word": "new"
          }
        }
        """
        let signals = try JSONDecoder().decode(PageSignals.self, from: Data(json.utf8))

        func tab(_ key: String) -> HybridConfig.Tab {
            HybridConfig.Tab(title: key, path: "/\(key)", icon: "circle", key: key, eager: false, screen: nil, view: nil)
        }

        XCTAssertNil(signals.badge(for: tab("missing")))
        XCTAssertNil(signals.badge(for: tab("empty")))
        XCTAssertNil(signals.badge(for: tab("zero")))
        XCTAssertNil(signals.badge(for: tab("off")))
        XCTAssertEqual(signals.badge(for: tab("dot")), " ")
        XCTAssertEqual(signals.badge(for: tab("count")), "12")
        XCTAssertEqual(signals.badge(for: tab("plus")), "99+")
        XCTAssertEqual(signals.badge(for: tab("word")), "new")
    }

    func testPageSignalsBadgeIgnoresEmptyTabKey() throws {
        let json = """
        {
          "url": "https://app.test/",
          "tabs": true,
          "form": false,
          "badges": {
            "": "9",
            "inbox": "3"
          }
        }
        """
        let signals = try JSONDecoder().decode(PageSignals.self, from: Data(json.utf8))
        let emptyKeyTab = HybridConfig.Tab(title: "Home", path: "/", icon: "house", key: "", eager: false, screen: nil, view: nil)
        let inboxTab = HybridConfig.Tab(title: "Inbox", path: "/inbox", icon: "tray", key: "inbox", eager: false, screen: nil, view: nil)

        XCTAssertNil(signals.badge(for: emptyKeyTab))
        XCTAssertEqual(signals.badge(for: inboxTab), "3")
    }

    func testPageSignalsTypesConformToSendable() {
        func requireSendable<T: Sendable>(_: T.Type) {}
        requireSendable(PageSignals.self)
        requireSendable(PageSignals.Item.self)
        requireSendable(PageSignals.Navbar.self)
        requireSendable(PageSignals.Toast.self)
    }

    // MARK: - tabBarShows

    func testTabBarShowsRequiresAtLeastTwoTabsAndScreenOrSignalsFlag() throws {
        let tabsOn = try JSONDecoder().decode(
            PageSignals.self,
            from: Data(#"{"url":"https://app.test/","tabs":true,"form":false,"badges":{}}"#.utf8)
        )
        let tabsOff = try JSONDecoder().decode(
            PageSignals.self,
            from: Data(#"{"url":"https://app.test/","tabs":false,"form":false,"badges":{}}"#.utf8)
        )

        XCTAssertFalse(tabBarShows(tabs: 0, screen: true, signals: tabsOn))
        XCTAssertFalse(tabBarShows(tabs: 1, screen: true, signals: tabsOn))
        XCTAssertFalse(tabBarShows(tabs: 1, screen: false, signals: tabsOn))

        XCTAssertTrue(tabBarShows(tabs: 2, screen: true, signals: nil))
        XCTAssertTrue(tabBarShows(tabs: 2, screen: true, signals: tabsOff))
        XCTAssertTrue(tabBarShows(tabs: 3, screen: true, signals: tabsOn))

        XCTAssertFalse(tabBarShows(tabs: 2, screen: false, signals: nil))
        XCTAssertFalse(tabBarShows(tabs: 2, screen: false, signals: tabsOff))
        XCTAssertTrue(tabBarShows(tabs: 2, screen: false, signals: tabsOn))
    }

    // MARK: - Opens.tellReplaced coalescing

    @MainActor
    func testOpensTellReplacedCoalescesRapidReplacementsIntoOneAnnouncement() async {
        let gate = ReplaceAnnouncementGate()
        defer { gate.reset() }
        gate.install()

        // Fire three rapid replacements; each new one cancels the prior pending task.
        Opens.tellReplaced()
        await gate.waitUntilParked(count: 1)
        Opens.tellReplaced()
        await gate.waitUntilParked(count: 2)
        Opens.tellReplaced()
        await gate.waitUntilParked(count: 3)

        XCTAssertEqual(gate.announcedCount, 0, "announcement must wait for the 300ms delay")
        XCTAssertEqual(gate.requestedDurations, [.milliseconds(300), .milliseconds(300), .milliseconds(300)])
        XCTAssertEqual(gate.cancelledCount, 2, "rapid replacements must cancel earlier pending announcements")

        await gate.releaseAndAwaitAnnouncement(target: 1)
        await gate.drainMainActor()

        XCTAssertEqual(gate.announcedCount, 1, "rapid replacements must coalesce into a single VoiceOver announcement")

        // A subsequent replacement after the previous one finished still announces once.
        Opens.tellReplaced()
        await gate.waitUntilParked(count: 4)
        await gate.releaseAndAwaitAnnouncement(target: 2)
        await gate.drainMainActor()
        XCTAssertEqual(gate.announcedCount, 2)
    }

    @MainActor
    func testOpensTellReplacedPostWaitGuardSkipsSupersededWaitThatIgnoresCancellation() async {
        @MainActor
        final class NonThrowingWaitController {
            private var parkedCount = 0
            private var continuations: [Int: CheckedContinuation<Void, Never>] = [:]
            private var parkWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
            private var resumeWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
            private var announceWaiters: [(target: Int, continuation: CheckedContinuation<Void, Never>)] = []
            private(set) var resumedNormallyCount = 0
            private(set) var announcedCount = 0

            private func notify(_ waiters: inout [(target: Int, continuation: CheckedContinuation<Void, Never>)], reached value: Int) {
                let ready = waiters.filter { value >= $0.target }.map(\.continuation)
                waiters.removeAll { value >= $0.target }
                for waiter in ready { waiter.resume() }
            }

            func park() async {
                let id = parkedCount
                parkedCount += 1
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    continuations[id] = continuation
                    notify(&parkWaiters, reached: parkedCount)
                }
                resumedNormallyCount += 1
                notify(&resumeWaiters, reached: resumedNormallyCount)
            }

            func resume(at index: Int) {
                continuations.removeValue(forKey: index)?.resume()
            }

            func waitUntilParked(count: Int) async {
                if parkedCount >= count { return }
                await withCheckedContinuation { parkWaiters.append((target: count, continuation: $0)) }
            }

            func waitUntilResumed(count: Int) async {
                if resumedNormallyCount >= count { return }
                await withCheckedContinuation { resumeWaiters.append((target: count, continuation: $0)) }
            }

            func recordAnnouncement() {
                announcedCount += 1
                notify(&announceWaiters, reached: announcedCount)
            }

            func waitForAnnouncement(target: Int) async {
                if announcedCount >= target { return }
                await withCheckedContinuation { announceWaiters.append((target: target, continuation: $0)) }
            }

            func drainMainActor() async {
                await Task { @MainActor in }.value
                await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            }

            func reset() {
                Opens.resetReplaceAnnouncementHooks()
                let pending = Array(continuations.values)
                continuations.removeAll()
                for continuation in pending { continuation.resume() }
            }
        }

        let controller = NonThrowingWaitController()
        defer { controller.reset() }
        Opens.replaceAnnouncementWait = { _ in
            await controller.park()
        }
        Opens.postReplaceAnnouncement = {
            controller.recordAnnouncement()
        }

        // First replacement parks in a wait that ignores cancellation and returns normally.
        Opens.tellReplaced()
        await controller.waitUntilParked(count: 1)

        // Superseding replacement advances the slot generation and cancels task 1.
        Opens.tellReplaced()
        await controller.waitUntilParked(count: 2)

        // Resume task 1 normally (without throwing); the post-wait guard must still skip announcing.
        controller.resume(at: 0)
        await controller.waitUntilResumed(count: 1)
        await controller.drainMainActor()
        XCTAssertEqual(controller.resumedNormallyCount, 1)
        XCTAssertEqual(
            controller.announcedCount,
            0,
            "superseded wait returning normally without throwing must be blocked by the post-wait guard"
        )

        // Resuming the superseding task 2 must announce exactly once.
        controller.resume(at: 1)
        await controller.waitForAnnouncement(target: 1)
        await controller.drainMainActor()
        XCTAssertEqual(controller.resumedNormallyCount, 2)
        XCTAssertEqual(controller.announcedCount, 1)
    }
}
