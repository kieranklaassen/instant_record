import XCTest

/// The other demos' flows, tapped through in the simulator. See SimulatorTests.
///
/// They share one database on the server, so each test looks only for what it
/// wrote itself or what the seeds hold.
final class DemosUITests: SimulatorTests {
    /// Open one demo from the first screen.
    private func launch(_ demo: String, titled title: String) {
        open()
        visit(demo, titled: title)
    }

    private func visit(_ demo: String, titled title: String) {
        // At the largest text the row may be below the screen, and not made yet.
        XCTAssertTrue(app.cells.firstMatch.waitForExistence(timeout: 20), "the list of demos is not there")
        reveal(row(demo))
        row(demo).tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5), "\(title) did not open")
    }

    private func back() { app.navigationBars.buttons.firstMatch.tap() }
    private func text(_ words: String) -> XCUIElement { app.staticTexts[words].firstMatch }
    private func text(containing words: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// Type into the field named `name`, and tap the button that takes it.
    private func write(_ words: String, in name: String, then button: String) {
        let box = row(name)
        XCTAssertTrue(box.waitForExistence(timeout: 5), "there is no field named \(name)")
        box.tap()
        box.typeText(words)
        app.buttons[button].firstMatch.tap()
    }

    private func issue(_ title: String, done: Bool = false) -> XCUIElement { app.buttons["\(title), \(done ? "done" : "open")"].firstMatch }

    func testEveryDemoOpensFromTheFirstScreenAndLeadsBack() {
        open()
        XCTAssertTrue(app.navigationBars["InstantRecord"].waitForExistence(timeout: 20))
        ask("shot demos")

        for (demo, title, held) in [("todo", "Todo", "Fix the header, open"), ("chat", "Chat", "#general"), ("assistant", "Assistant", "What syncs first?"), ("auth", "Auth", "Welcome")] {
            visit(demo, titled: title)
            eventually("\(title) does not show what the server has", within: 20) {
                self.app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", held)).firstMatch.exists
            }
            ask("shot \(demo)")
            back()
        }
        XCTAssertTrue(app.navigationBars["InstantRecord"].waitForExistence(timeout: 5))
    }

    func testTheInboxOpensAsATeammateAndLeadsBack() {
        open()
        openInbox("Maya, Support")
        XCTAssertTrue(app.navigationBars["Support"].waitForExistence(timeout: 10))
        XCTAssertTrue(row("ui-60").waitForExistence(timeout: 20))

        app.buttons["Demos"].tap()

        XCTAssertTrue(app.navigationBars["InstantRecord"].waitForExistence(timeout: 5))
        XCTAssertTrue(row("todo").exists)
    }

    func testAnIssueAddedOfflineGoesOutWhenTheServerReturns() {
        launch("todo", titled: "Todo")
        XCTAssertTrue(issue("Fix the header").waitForExistence(timeout: 20))
        ask("server-down")

        write("Buy oat milk", in: "title", then: "Add")

        XCTAssertTrue(issue("Buy oat milk").waitForExistence(timeout: 5))
        eventually("it does not say it is offline", within: 20) { self.status.exists && self.status.label.contains("Offline") }
        ask("server-up")
        eventually("the issue did not go out by itself", within: 40) { !self.status.exists }
        XCTAssertTrue(issue("Buy oat milk").exists)
    }

    func testAnIssueIsTickedOpenedAgainAndDeleted() {
        launch("todo", titled: "Todo")
        write("Sweep the floor", in: "title", then: "Add")
        XCTAssertTrue(issue("Sweep the floor").waitForExistence(timeout: 5))

        issue("Sweep the floor").tap()
        XCTAssertTrue(issue("Sweep the floor", done: true).waitForExistence(timeout: 5))
        issue("Sweep the floor", done: true).tap()
        XCTAssertTrue(issue("Sweep the floor").waitForExistence(timeout: 5))
        issue("Sweep the floor").swipeLeft()
        app.buttons["Delete"].firstMatch.tap()

        eventually("the issue is still there") { !self.issue("Sweep the floor").exists }
    }

    func testARefusedTitleIsChangedAndSentAgain() {
        launch("todo", titled: "Todo")
        write("reject me", in: "title", then: "Add")

        XCTAssertTrue(app.buttons["Amend"].waitForExistence(timeout: 20), "the server's refusal is not shown")
        XCTAssertFalse(issue("reject me").exists)
        XCTAssertTrue(text(containing: "is not allowed by the server").exists)
        ask("shot todo-refused")
        app.buttons["Amend"].tap()
        let title = row("amend-title")
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        // The tap that gives the field the keyboard leaves the caret before
        // the title. A second, past its end, puts the caret after it.
        title.tap()
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        title.typeText(" not")
        app.buttons["Send"].firstMatch.tap()

        XCTAssertTrue(issue("reject me not").waitForExistence(timeout: 10))
        eventually("it still says the title was not accepted") { !self.app.buttons["Amend"].exists && !self.status.exists }
        XCTAssertTrue(issue("reject me not").exists)
    }

    func testOlderMessagesLoadOnTheWayUpAndTheReaderKeepsTheirPlace() {
        launch("chat", titled: "Chat")
        XCTAssertTrue(text("#general").waitForExistence(timeout: 20))
        text("#general").tap()
        XCTAssertTrue(text(containing: "Alignment is not optional").waitForExistence(timeout: 10), "it did not open at its newest message")
        XCTAssertTrue(text(containing: "Alignment is not optional").isHittable)

        // The newest fifty are the welcome and, under it, numbers 150 to 102.
        // A row is kept a little way off screen too, so on screen is asked for.
        let oldest = row("backfill-channel-general-00102")
        for _ in 0..<40 where !(oldest.exists && oldest.isHittable) { app.swipeDown() }
        XCTAssertTrue(oldest.isHittable, "the oldest message the phone was sent is not on screen")
        XCTAssertTrue(row("backfill-channel-general-00101").waitForExistence(timeout: 10), "no older page came")
        sleep(1)
        XCTAssertTrue(oldest.isHittable, "the page that came above took the reader away from what they were reading")

        for _ in 0..<60 where !row("backfill-channel-general-00001").exists { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(row("backfill-channel-general-00001").waitForExistence(timeout: 5), "the first message did not load")
        eventually("it still looks for older ones") { !self.row("more").exists }
    }

    /// Someone who has read further up and then sends a message is taken down
    /// to it. #random, which no other test reads, so its pages stay as seeded.
    func testAMessageSentFromFurtherUpIsBroughtIntoView() {
        launch("chat", titled: "Chat")
        XCTAssertTrue(text("#random").waitForExistence(timeout: 20))
        text("#random").tap()
        let newest = text(containing: "Randomness, but on a grid.")
        XCTAssertTrue(newest.waitForExistence(timeout: 10), "it did not open at its newest message")
        for _ in 0..<4 where newest.exists && newest.isHittable { app.swipeDown() }
        XCTAssertFalse(newest.exists && newest.isHittable, "the newest message is still on screen")

        write("Level, but on a grid", in: "body", then: "Send")
        let mine = text("Level, but on a grid")
        eventually("what was sent is not on screen") { mine.exists && mine.isHittable }
    }

    /// The page above #history's newest fifty is all replies, which show in
    /// no list: the spinner stays in view, and asks for the page after it.
    func testAPageOfRepliesAloneIsFollowedByTheNextPage() {
        launch("chat", titled: "Chat")
        XCTAssertTrue(text("#history").waitForExistence(timeout: 20))
        text("#history").tap()
        XCTAssertTrue(text("Back to the poster, 50.").waitForExistence(timeout: 10))

        let more = row("more")
        for _ in 0..<20 where !(more.exists && more.isHittable) { app.swipeDown(velocity: .fast) }
        XCTAssertTrue(row("history-parent").waitForExistence(timeout: 20), "the page after the replies was not asked for")
        XCTAssertTrue(text("60 replies").waitForExistence(timeout: 5))
        eventually("it still looks for older ones") { !self.row("more").exists }
    }

    func testAMessageIsAnsweredAndItsThreadTakesAReply() {
        launch("chat", titled: "Chat")
        XCTAssertTrue(text("Max Baseline").waitForExistence(timeout: 20))
        text("Max Baseline").tap()
        XCTAssertTrue(app.navigationBars["Max Baseline"].waitForExistence(timeout: 5))

        let before = spoken("Max Baseline")
        write("Is the grid level?", in: "body", then: "Send")
        let mine = text("Is the grid level?")
        XCTAssertTrue(mine.waitForExistence(timeout: 5))
        eventually("Max did not answer", within: 30) { self.spoken("Max Baseline") > before }
        ask("shot chat-conversation")

        mine.tap()
        XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 5))
        let answers = spoken("Max Baseline")
        write("Asking for a friend", in: "body", then: "Send")
        XCTAssertTrue(text("Asking for a friend").waitForExistence(timeout: 5))
        eventually("the reply did not go out", within: 20) { !self.text("Waiting to send").exists }
        // A reply in a thread is answered in the thread.
        eventually("Max did not answer in the thread", within: 30) { self.spoken("Max Baseline") > answers }
        ask("shot chat-thread")
        back()
        XCTAssertTrue(text("2 replies").waitForExistence(timeout: 5))
    }

    /// How many messages on show have this name over them.
    private func spoken(_ name: String) -> Int { app.staticTexts.matching(NSPredicate(format: "label == %@", name)).count }

    func testAQuestionIsAnsweredByRails() {
        launch("assistant", titled: "Assistant")
        app.buttons["New chat"].tap()
        XCTAssertTrue(app.navigationBars["New chat"].waitForExistence(timeout: 5))
        app.buttons["Explain offline sync"].tap()

        XCTAssertTrue(app.navigationBars["Explain offline sync"].waitForExistence(timeout: 5))
        eventually("Rails did not answer", within: 30) { !self.text("Waiting for Rails…").exists && !self.text("Waiting to send").exists }
        ask("shot assistant-chat")
        back()
        XCTAssertTrue(text("Explain offline sync").waitForExistence(timeout: 5), "the chat was not kept")
    }

    /// One phone, three people and no restart: and a reply that waits in an
    /// inbox, which is nobody's session's, is not lost on the way.
    func testEachPersonsNotesComeAndGoAndAnUnsentReplyStays() {
        open()
        openInbox("Maya, Support")
        XCTAssertTrue(row("ui-60").waitForExistence(timeout: 20))
        // A row below the screen is not made until it is scrolled to.
        reveal(row("ui-52"))
        ask("server-down")
        row("ui-52").tap()
        write("Back on Monday", in: "body", then: "Send")
        XCTAssertTrue(text("Back on Monday").waitForExistence(timeout: 5))
        back()
        app.buttons["Demos"].tap()
        ask("server-up")

        visit("auth", titled: "Auth")
        XCTAssertTrue(text("Signed out.").waitForExistence(timeout: 10))
        signIn("Ada, admin")
        XCTAssertTrue(text("Signed in as Ada.").waitForExistence(timeout: 10))
        reveal(text("Ada's draft"))
        XCTAssertFalse(text("Ben's gift list").exists)
        ask("shot auth-ada")

        for _ in 0..<6 { app.swipeDown(velocity: .fast) }
        signIn("Ben, member")
        XCTAssertTrue(text("Signed in as Ben.").waitForExistence(timeout: 10))
        reveal(text("Ben's gift list"))
        for note in ["Ada's draft", "Payroll runs on the 28th"] { XCTAssertFalse(text(note).exists, note) }

        for _ in 0..<6 { app.swipeDown(velocity: .fast) }
        app.buttons["Sign out"].tap()
        XCTAssertTrue(text("Signed out.").waitForExistence(timeout: 10))
        eventually("a note of someone who signed out is still here") { !self.text("Ben's gift list").exists && !self.text("Team lunch is Thursday").exists }
        reveal(text("Welcome"))

        back()
        openInbox("Maya, Support")
        XCTAssertTrue(row("ui-60").waitForExistence(timeout: 10))
        reveal(row("ui-52"))
        row("ui-52").tap()
        XCTAssertTrue(text("Back on Monday").waitForExistence(timeout: 5), "the reply is gone")
        eventually("the reply did not go out", within: 30) { !self.status.exists }
        XCTAssertTrue(text("Back on Monday").exists)
    }

    func testSomeoneSignedInStillIsWhenTheAppIsOpenedAgain() {
        launch("auth", titled: "Auth")
        signIn("Cleo, member")
        XCTAssertTrue(text("Signed in as Cleo.").waitForExistence(timeout: 10))
        reveal(text("Cleo's reminder"))

        app.terminate()
        app.launchArguments = []
        app.launch()
        visit("auth", titled: "Auth")

        XCTAssertTrue(text("Signed in as Cleo.").waitForExistence(timeout: 10))
        // Asked again, the server agrees: it would have said signed out by now.
        sleep(3)
        XCTAssertTrue(text("Signed in as Cleo.").exists)
        reveal(text("Cleo's reminder"))
    }

    private func signIn(_ person: String) {
        let button = app.buttons[person]
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        reveal(button)
        button.tap()
    }

    /// Run by ui-test.sh on its own, in the dark and at the largest text size.
    func testEveryDemoCanBeReachedHoweverItIsShown() {
        open()
        for (demo, title, control) in [("todo", "Todo", "Add"), ("chat", "Chat", "#general"), ("assistant", "Assistant", "New chat"), ("auth", "Auth", "Ada, admin")] {
            visit(demo, titled: title)
            let element = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", control)).firstMatch
            // A control below the screen is not made until it is scrolled to:
            // at this size Auth's "Ada, admin" is three screens down.
            if !element.waitForExistence(timeout: 20) { reveal(element) }
            XCTAssertTrue(element.exists, "\(title): \(control)")
            reveal(element)
            ask("shot \(demo)-largest")
            back()
        }
        reveal(app.buttons["Open as…"])
    }
}
