import XCTest

/// What every proof shares. A test that needs something done outside the
/// simulator writes a line to the SIGNAL file, and the runner answers by
/// taking the file away, or by writing why it could not.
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
        app.launchArguments = ["-server", server ?? self.server] + arguments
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
        guard let signal = environment["SIGNAL"] else { return XCTFail("This run has no signal file", file: file, line: line) }
        let refused = signal + ".refused"
        FileManager.default.createFile(atPath: signal, contents: Data(request.utf8))
        let limit = Date().addingTimeInterval(seconds)
        while FileManager.default.fileExists(atPath: signal), Date() < limit { usleep(100_000) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: signal), "The runner did not do: \(request)", file: file, line: line)
        if let why = try? String(contentsOfFile: refused, encoding: .utf8) {
            try? FileManager.default.removeItem(atPath: refused)
            XCTFail("The runner could not do \(request): \(why)", file: file, line: line)
        }
    }
}
