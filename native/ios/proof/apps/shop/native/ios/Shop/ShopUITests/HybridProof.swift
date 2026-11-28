import XCTest

final class HybridProof: ProofCase {
    private func orders() {
        launch()
        see("Edition one")
        tap(tab("Orders"))
        see("Open orders")
    }

    func testTabsComeFromTheServersConfig() {
        launch()
        see("Edition one")
        for title in ["Shop", "Orders", "Catalog", "Place"] { XCTAssertTrue(tab(title).waitForExistence(timeout: 15), title) }
        tap(tab("Orders"))
        see("Open orders")
        tap(tab("Shop"))
        see("Edition one")
    }

    func testStylesAndScriptsArePresent() {
        launch()
        see("The styles are here")
        see("The script is here")
        XCTAssertFalse(text("The styles are missing").exists)
    }

    func testABarsButtonFollowsItsAddress() {
        orders()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 10))
        tap(app.navigationBars.buttons["New order"])
        see("A new order")
    }

    func testAMenusLineClicksAnElementThePageHides() {
        orders()
        tap(app.navigationBars.buttons["More"])
        tap(app.buttons["Say hello"])
        see("Hello was said")
    }

    func testAFormShowsItsToastAndBackPassesOverIt() {
        orders()
        tap(app.navigationBars.buttons["New order"])
        let field = app.webViews.textFields["Order name"].firstMatch
        tap(field)
        field.typeText("From the form")
        tap(app.navigationBars.buttons["Save order"])
        XCTAssertTrue(app.descendants(matching: .any)["hybrid-toast"].firstMatch.waitForExistence(timeout: 15), "No toast")
        see("Order From the form")
        tap(app.navigationBars.buttons["Back"])
        see("Open orders")
        XCTAssertFalse(containing("A new order").exists)
    }

    func testSegmentsChangeThePage() {
        orders()
        tap(app.segmentedControls.buttons["Done"])
        see("Done orders")
        see("Old order")
        tap(app.segmentedControls.buttons["Open"])
        see("Open orders")
    }

    func testAConfirmedDeleteAndACancelledOne() {
        orders()
        tap(app.navigationBars.buttons["New order"])
        let field = app.webViews.textFields["Order name"].firstMatch
        tap(field)
        field.typeText("Doomed")
        tap(app.navigationBars.buttons["Save order"])
        see("Order Doomed")
        tap(app.navigationBars.buttons["Delete"])
        tap(app.alerts.buttons["Cancel"])
        sleep(2)
        see("Order Doomed")
        ask("has order Doomed")
        tap(app.navigationBars.buttons["Delete"])
        tap(app.alerts.buttons["OK"])
        see("Open orders")
        gone("Doomed")
        ask("lacks Doomed")
    }

    func testALinkLeadsToAnotherPageAndBack() {
        orders()
        tap(app.webViews.links["Read reviews"].firstMatch)
        see("Reviews came from the server")
        tap(app.navigationBars.buttons["Back"])
        see("Open orders")
    }

    func testALinkOpensARubyScreenWithSwiftUIAndAPageInIt() {
        orders()
        tap(app.webViews.links["Tea as a Ruby screen"].firstMatch)
        see("Product screen of Green tea")
        see("Swift place inside")
        see("Reviews came from the server")
        tap(app.navigationBars.buttons.firstMatch)
        see("Open orders")
    }

    func testALinkOpensARubyScreenAsASheet() {
        orders()
        tap(app.webViews.links["Tea as a sheet"].firstMatch)
        see("Product screen of Green tea")
        app.swipeDown(velocity: .fast)
        gone("Product screen of Green tea")
        see("Open orders")
    }

    func testALinkOpensASwiftUIView() {
        orders()
        tap(app.webViews.links["Harbour in SwiftUI"].firstMatch)
        see("Swift place harbour")
        tap(app.navigationBars.buttons.firstMatch)
        see("Open orders")
    }

    func testARubyTabOpensAPageAViewAndASheet() {
        launch()
        see("Edition one")
        tap(tab("Catalog"))
        see("Account anna")
        tap(text("To a page"))
        see("Reviews came from the server")
        tap(app.navigationBars.buttons.firstMatch)
        tap(text("To a view"))
        see("Swift place market")
        tap(app.navigationBars.buttons.firstMatch)
        see("Account anna")
        tap(app.navigationBars.buttons["Accounts"])
        tap(app.buttons["Tea in a sheet"])
        see("Product screen of Green tea")
    }

    func testASwiftUITabIsDrawn() {
        launch()
        see("Edition one")
        tap(tab("Place"))
        see("Swift place home")
    }

    func testALostServerOffersARetry() {
        orders()
        ask("server-down")
        tap(app.webViews.links["Read reviews"].firstMatch)
        let retry = app.buttons["hybrid-retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 45), "No Retry")
        ask("server-up")
        retry.tap()
        see("Reviews came from the server")
    }
}
