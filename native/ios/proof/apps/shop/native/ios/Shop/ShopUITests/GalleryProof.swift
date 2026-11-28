import XCTest

final class GalleryProof: ProofCase {
    private func gallery() {
        launch(["-only", "gallery"])
        see("Heard")
    }

    func testControlsInOrderCanBeScrolledTo() {
        gallery()
        for words in ["A toggle", "A stepper"] { XCTAssertTrue(containing(words).exists, words) }
        for element in [app.sliders.firstMatch, app.segmentedControls.firstMatch, containing("A day"), containing("A colour"), app.buttons["A chip"].firstMatch, app.buttons["Send words"].firstMatch,
                        containing("A label"), containing("Weight"), app.buttons["Copy me"].firstMatch, app.buttons["Ask me"].firstMatch] {
            reach(element)
        }
    }

    func testAToggleAndAStepperReachRuby() {
        gallery()
        let flag = app.switches["A toggle"].firstMatch
        XCTAssertTrue(flag.waitForExistence(timeout: 10))
        // The switch itself is at the far end of its row.
        flag.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        see("Heard flag")
        tap(app.buttons.matching(NSPredicate(format: "identifier ENDSWITH 'Increment' OR label == 'Increment'")).firstMatch)
        see("Heard count")
    }

    func testAPickerReachesRuby() {
        gallery()
        let oldest = app.segmentedControls.buttons["Oldest"].firstMatch
        reach(oldest)
        oldest.tap()
        for _ in 0..<24 where !containing("Heard sort").exists { drag(from: 0.2, to: 0.48) }
        see("Heard sort")
    }

    func testTypedWordsReachRuby() {
        gallery()
        let field = app.descendants(matching: .any).matching(identifier: "words").firstMatch
        reach(field)
        field.tap()
        field.typeText("hello")
        let send = app.buttons["Send words"].firstMatch
        if !send.isHittable { reach(send) }
        send.tap()
        for _ in 0..<24 where !containing("Heard words hello").exists { drag(from: 0.2, to: 0.48) }
        see("Heard words hello")
    }

    func testAConfirmationIsAskedAndHeard() {
        gallery()
        let button = app.buttons["Ask me"].firstMatch
        reach(button)
        button.tap()
        tap(app.buttons["Yes, do"].firstMatch)
        for _ in 0..<24 where !containing("Heard sure").exists { drag(from: 0.2, to: 0.48) }
        see("Heard sure")
    }
}
