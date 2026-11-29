import XCTest

/// The app as the generator writes it, with the compiled library, where no
/// server has ever answered.
final class CompiledProof: ProofCase {
    private func add(_ name: String) {
        let field = app.webViews.textFields["Product name"].firstMatch
        tap(field)
        field.typeText(name)
        tap(app.webViews.buttons["Add product"].firstMatch)
        see(name)
    }

    func testAPageIsDrawnWithNoServerAndItsStylesAndScriptsAreThere() {
        launch(server: nowhere)
        see("Edition one")
        see("The styles are here")
        see("The script is here")
        XCTAssertFalse(text("The styles are missing").exists)
    }

    func testAFormsWriteIsKeptThroughAKill() {
        launch(server: nowhere)
        see("Edition one")
        let name = "Kept \(Int.random(in: 1000...9999))"
        add(name)
        app.terminate()
        launch(server: nowhere)
        see("Edition one")
        see(name)
    }

    func testALinkLeadsToAnotherPageDrawnHere() {
        launch(server: nowhere)
        see("Edition one")
        let name = "Linked \(Int.random(in: 1000...9999))"
        add(name)
        tap(app.webViews.links[name].firstMatch)
        see("Product \(name)")
    }
}
