import XCTest

/// The app as --standalone writes it, with a model that is not Syncable.
final class StandaloneProof: ProofCase {
    private func start() {
        launch(server: nowhere)
        XCTAssertTrue(app.navigationBars["Notes"].waitForExistence(timeout: 30))
    }

    private var rows: XCUIElementQuery { app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'note-'")) }

    func testARowIsWrittenAndIsThereAfterAKill() {
        start()
        let before = rows.count
        tap(app.buttons["Add one"])
        XCTAssertTrue(app.staticTexts["Note \(before + 1)"].waitForExistence(timeout: 15))
        app.terminate()
        start()
        XCTAssertTrue(app.staticTexts["Note \(before + 1)"].waitForExistence(timeout: 15))
    }

    func testAFormsWordsAreKept() {
        start()
        let words = "Typed \(Int.random(in: 1000...9999))"
        let field = app.descendants(matching: .any).matching(identifier: "body").firstMatch
        tap(field)
        field.typeText(words)
        tap(app.buttons["Keep"])
        see(words)
        app.terminate()
        start()
        see(words)
    }

    func testItSpeaksOfNoServer() {
        start()
        sleep(5)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "sync-status").firstMatch.exists)
    }

    func testAModelThatIsNotSyncableKeepsNoOutbox() throws {
        try XCTSkipIf(environment["SIGNAL"] == nil, "Reads the simulator's disk")
        start()
        let before = rows.count
        tap(app.buttons["Add one"])
        XCTAssertTrue(app.staticTexts["Note \(before + 1)"].waitForExistence(timeout: 15))
        ask("outbox")
    }
}
