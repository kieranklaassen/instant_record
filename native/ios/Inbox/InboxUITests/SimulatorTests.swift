import XCTest

/// What the app's flows in the simulator share. Run them with
/// native/ios/ui-test.sh, which seeds the server they expect
/// (demo/db/seeds/native_ui.rb) and does what a test cannot do from inside
/// the simulator: stop the server, start it, delete a message behind the
/// app's back. A test asks for that by writing a line to the SIGNAL file and
/// waiting for the file to go.
///
/// Every test starts the app as one that was never used.
class SimulatorTests: XCTestCase {
    let app = XCUIApplication()
    let environment = ProcessInfo.processInfo.environment
    var server: String { environment["SERVER"] ?? "http://localhost:3000" }

    override func setUp() {
        continueAfterFailure = false
    }

    override func tearDown() {
        // A test that took the server down and then failed must not leave it down for the next.
        ask("server-up")
        ask("shot " + name.split(separator: " ").last!.dropLast())
    }

    func open(_ arguments: [String] = []) {
        app.launchArguments = ["-server", server, "-token", environment["TOKEN"] ?? "", "-reset", "YES"] + arguments
        app.launch()
    }

    /// A row of a list, by the id of the record it shows.
    func row(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// The line that says the app is offline, or that something waits.
    var status: XCUIElement { app.descendants(matching: .any).matching(identifier: "sync-status").firstMatch }

    /// Have the script outside the simulator do something, and wait until it has.
    func ask(_ request: String) {
        guard let signal = environment["SIGNAL"] else { return }
        FileManager.default.createFile(atPath: signal, contents: Data(request.utf8))
        let limit = Date().addingTimeInterval(60)
        while FileManager.default.fileExists(atPath: signal), Date() < limit { usleep(100_000) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: signal), "the script outside the simulator did not do: \(request)")
    }

    func eventually(_ message: String, within seconds: TimeInterval = 15, _ holds: @escaping () -> Bool) {
        let limit = Date().addingTimeInterval(seconds)
        while !holds(), Date() < limit { usleep(200_000) }
        XCTAssertTrue(holds(), message)
    }

    /// From the list of demos, someone's inbox: "Maya, Support".
    func openInbox(_ name: String) {
        let menu = app.buttons["Open as…"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "the list of demos is not there")
        reveal(menu)
        menu.tap()
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
        app.buttons[name].tap()
    }

    /// Scroll down until it can be touched. A row with a sliver of itself on
    /// screen counts as hittable, and a tap, at its middle, lands under the
    /// screen's edge. A row taller than the screen is never all of it on it.
    func reveal(_ element: XCUIElement) {
        let screen = app.windows.firstMatch.frame
        func onScreen() -> Bool { screen.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) }
        for _ in 0..<12 where !(element.exists && element.isHittable && onScreen()) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.isHittable, "\(element) cannot be reached")
    }
}
