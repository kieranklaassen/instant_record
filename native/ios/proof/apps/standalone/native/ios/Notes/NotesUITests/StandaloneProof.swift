import XCTest

/// The app as --standalone writes it, with a model that is not Syncable.
final class StandaloneProof: ProofCase {
    private func start() {
        launch(server: nowhere)
        XCTAssertTrue(app.navigationBars["Notes"].waitForExistence(timeout: 30))
    }

    func testARowIsWrittenAndIsThereAfterAKill() {
        start()
        tap(app.buttons["Add one"])
        see("Note 1")
        app.terminate()
        start()
        see("Note 1")
    }

    func testAFormsWordsAreKept() {
        start()
        let field = app.descendants(matching: .any).matching(identifier: "body").firstMatch
        tap(field)
        field.typeText("Typed words")
        tap(app.buttons["Keep"])
        see("Typed words")
        app.terminate()
        start()
        see("Typed words")
    }

    func testItSpeaksOfNoServer() {
        start()
        sleep(5)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "sync-status").firstMatch.exists)
    }

    func testAModelThatIsNotSyncableKeepsNoOutbox() throws {
        try XCTSkipIf(environment["SIGNAL"] == nil, "Reads the simulator's disk")
        start()
        tap(app.buttons["Add one"])
        see("Note")
        ask("outbox")
    }
}
