import XCTest

class ReleaseCase: ProofCase {
    var arguments: [String] { ["-releaseKey", environment["RELEASE_KEY"] ?? ""] }

    /// The app on the library's own pages, then with release two taken.
    func takeRelease() {
        ask("release none")
        launch(arguments + ["-reset", "YES"])
        see("Edition one")
        see("Green tea")
        app.terminate()
        ask("release two")
        launch(arguments)
        see("Edition one")
        ask("taken two", within: 180)
    }

    func relaunch() {
        app.terminate()
        launch(arguments)
    }
}

final class ReleaseProof: ReleaseCase {
    func testASignedReleaseIsTakenAndUsedOffline() {
        takeRelease()
        relaunch()
        see("Edition two", within: 60)
        see("Green tea")
        ask("server-down")
        relaunch()
        see("Edition two", within: 60)
        see("Green tea")
        let name = "Of two \(Int.random(in: 1000...9999))"
        let field = app.webViews.textFields["Product name"].firstMatch
        tap(field)
        field.typeText(name)
        tap(app.webViews.buttons["Add product"].firstMatch)
        see(name)
        relaunch()
        see("Edition two", within: 60)
        see(name)
        ask("server-up")
        relaunch()
        ask("holds \(name)")
    }
}

final class BrokenReleaseProof: ReleaseCase {
    func testABrokenReleaseIsRefusedAndTheOneBeforeStays() {
        takeRelease()
        relaunch()
        see("Edition two", within: 60)
        ask("release broken")
        relaunch()
        see("Edition two", within: 60)
        ask("refused broken", within: 180)
        relaunch()
        see("Edition two", within: 60)
    }

    func testAReleaseSignedWithAnotherKeyIsNotTaken() {
        takeRelease()
        ask("release foreign")
        relaunch()
        see("Edition two", within: 60)
        // Long enough to fetch one list and its files.
        sleep(15)
        ask("not-taken foreign")
    }

    func testAReleaseInUseThatNeverOpensIsRolledBack() {
        takeRelease()
        // Taken and tried, and not opened by a person yet: its files go bad.
        app.terminate()
        ask("server-down")
        ask("damage two")
        for _ in 0..<4 {
            launch(arguments)
            sleep(8)
            app.terminate()
        }
        launch(arguments)
        see("Edition one", within: 60)
        ask("refused two")
    }
}
