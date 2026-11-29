import XCTest

/// What every proof shares. A test that needs something done outside the
/// simulator writes a file in the SIGNAL folder, and the runner answers in
/// another beside it: "done", or why it could not.
class ProofCase: XCTestCase {
    let app = XCUIApplication()
    let environment = ProcessInfo.processInfo.environment
    var server: String { environment["SERVER"] ?? "" }
    /// Where nothing answers.
    let nowhere = "http://localhost:9"

    override func setUp() {
        continueAfterFailure = false
        executionTimeAllowance = 300
    }

    override func tearDown() {
        if environment["SIGNAL"] != nil { ask("server-up") }
    }

    func launch(_ arguments: [String] = [], server: String? = nil) {
        app.launchArguments = ["-server", server ?? self.server, "-dev", "NO"] + arguments
        app.launch()
    }

    func text(_ words: String) -> XCUIElement { app.staticTexts[words].firstMatch }
    func containing(_ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    @discardableResult
    func see(_ words: String, within seconds: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let found = containing(words)
        XCTAssertTrue(found.waitForExistence(timeout: seconds), "Did not see: \(words)", file: file, line: line)
        return found
    }

    func gone(_ words: String, within seconds: TimeInterval = 15, file: StaticString = #filePath, line: UInt = #line) {
        let limit = Date().addingTimeInterval(seconds)
        while containing(words).exists, Date() < limit { usleep(200_000) }
        XCTAssertFalse(containing(words).exists, "Still seen: \(words)", file: file, line: line)
    }

    func tap(_ element: XCUIElement, within seconds: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: seconds), "Not there to tap: \(element)", file: file, line: line)
        element.tap()
    }

    /// Scroll until it can be tapped. The drag is above where a keyboard lies,
    /// which on an iPhone Duo is half the screen.
    func reach(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<24 where !(element.exists && element.isHittable) { drag(from: 0.45, to: 0.15) }
        XCTAssertTrue(element.exists && element.isHittable, "Not reached: \(element)", file: file, line: line)
    }

    func drag(from start: CGFloat, to end: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: start))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: end)))
    }

    func tab(_ title: String) -> XCUIElement { app.tabBars.buttons[title].firstMatch }

    /// Have the runner do something outside the simulator, and wait until it has.
    func ask(_ request: String, within seconds: TimeInterval = 120, file: StaticString = #filePath, line: UInt = #line) {
        guard let folder = environment["SIGNAL"] else { return XCTFail("This run has no signal folder", file: file, line: line) }
        let name = URL(fileURLWithPath: folder).appendingPathComponent(UUID().uuidString)
        let asked = name.appendingPathExtension("ask"), said = name.appendingPathExtension("said")
        XCTAssertNoThrow(try Data(request.utf8).write(to: asked, options: .atomic), file: file, line: line)
        let limit = Date().addingTimeInterval(seconds)
        while !FileManager.default.fileExists(atPath: said.path), Date() < limit { usleep(100_000) }
        guard let answer = try? String(contentsOf: said, encoding: .utf8) else {
            return XCTFail("The runner did not do: \(request)", file: file, line: line)
        }
        XCTAssertEqual(answer, "done", "The runner could not do \(request)", file: file, line: line)
    }
}
