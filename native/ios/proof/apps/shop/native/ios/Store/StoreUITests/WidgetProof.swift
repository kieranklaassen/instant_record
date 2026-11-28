import XCTest

final class WidgetProof: ProofCase {
    func testASnapshotForEachSizeIsOnDiskAndFollowsTheData() {
        launch()
        see("Green tea")
        tap(tab("Catalog"))
        see("Account anna")
        // Drawn within two seconds of a change, and as the app leaves the front.
        XCUIDevice.shared.press(.home)
        ask("widgets")
        app.activate()
        tap(app.navigationBars.buttons["Add tea"])
        see("Tea of anna")
        XCUIDevice.shared.press(.home)
        ask("widgets-changed")
    }
}
