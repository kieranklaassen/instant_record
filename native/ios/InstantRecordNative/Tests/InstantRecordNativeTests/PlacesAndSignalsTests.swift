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
}
