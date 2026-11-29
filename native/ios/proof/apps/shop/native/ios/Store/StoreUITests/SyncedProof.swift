import XCTest

final class SyncedProof: ProofCase {
    func testAWriteMadeOfflineReachesTheServerWhenItReturns() {
        launch()
        see("Green tea")
        ask("server-down")
        let name = "Offline \(Int.random(in: 1000...9999))"
        let field = app.webViews.textFields["Product name"].firstMatch
        tap(field)
        field.typeText(name)
        tap(app.webViews.buttons["Add product"].firstMatch)
        see(name)
        ask("server-up")
        ask("holds \(name)")
    }

    func testARubyScreenSeesWhatAPageWrote() {
        launch()
        see("Green tea")
        let name = "Seen \(Int.random(in: 1000...9999))"
        let field = app.webViews.textFields["Product name"].firstMatch
        tap(field)
        field.typeText(name)
        tap(app.webViews.buttons["Add product"].firstMatch)
        see(name)
        tap(tab("Catalog"))
        see("Account anna")
        let row = containing(name)
        reach(row)
    }
}
