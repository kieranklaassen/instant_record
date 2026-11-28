import XCTest

final class AccountsProof: ProofCase {
    private func choose(_ name: String) {
        tap(app.navigationBars.buttons["Accounts"])
        tap(app.buttons[name])
        see("Account \(name.lowercased())")
    }

    func testEachAccountHasItsOwnRecords() {
        launch(["-reset", "YES"])
        see("Edition one")
        tap(tab("Catalog"))
        see("Only for Anna")
        XCTAssertFalse(containing("Only for Ben").exists)
        choose("Ben")
        see("Only for Ben")
        gone("Only for Anna")
        choose("Anna")
        see("Only for Anna")
        gone("Only for Ben")
    }

    func testAnAccountIsThereOfflineAndItsWriteStaysItsOwn() {
        launch(["-reset", "YES"])
        see("Edition one")
        tap(tab("Catalog"))
        see("Only for Anna")
        choose("Ben")
        see("Only for Ben")
        ask("server-down")
        tap(app.navigationBars.buttons["Add tea"])
        see("Tea of ben")
        choose("Anna")
        see("Only for Anna")
        gone("Tea of ben")
        ask("server-up")
        choose("Ben")
        see("Tea of ben")
        ask("holds Tea of ben of owner ben")
    }

    func testAPageIsTheOtherAccountsAfterASwitch() {
        launch(["-reset", "YES"])
        see("Edition one")
        see("Only for Anna")
        tap(tab("Catalog"))
        see("Account anna")
        choose("Ben")
        see("Only for Ben")
        tap(tab("Shop"))
        see("Edition one")
        see("Only for Ben")
        gone("Only for Anna")
    }
}
