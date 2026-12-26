import AppKit
import XCTest
@testable import Perch

/// The card giving way under a sideways swipe, with real windows far off-screen.
@MainActor
final class ShelfCardPullTests: XCTestCase {
    private let home = NSRect(x: -20_000, y: -20_000, width: 240, height: 160)
    private var panel: ShelfPanel!
    private var windows: ShelfWindowController!
    private var pull: ShelfCardPull!
    private var restingFrames: [NSRect?] = []

    override func setUp() async throws {
        panel = ShelfPanel(contentRect: home)
        windows = ShelfWindowController(panel: panel)
        windows.reveal(animated: false, targetFrame: home, edge: .left)
        pull = ShelfCardPull(windowController: windows)
        restingFrames = []
        pull.onChange = { [unowned self] in self.restingFrames.append($0) }
    }

    override func tearDown() async throws {
        panel.close()
    }

    func testTheCardFollowsAndGoesBackExactly() async throws {
        pull.pull(by: 20)
        pull.pull(by: 35)
        XCTAssertEqual(panel.frame, home.offsetBy(dx: 35, dy: 0))
        XCTAssertEqual(pull.restingFrame, home)

        pull.letGo()
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(panel.frame, home)
        XCTAssertNil(pull.restingFrame)
        XCTAssertEqual(restingFrames, [home, nil])
    }

    /// A file landing, a new size or the handle opening mid-swipe.
    func testACardResizedWhileItIsPulledKeepsItsNewSize() async throws {
        let taller = NSRect(x: -20_000, y: -20_080, width: 260, height: 240)
        for letsGoFirst in [false, true] {
            windows.resize(to: home, animated: false)
            pull.pull(by: 35)
            if letsGoFirst { pull.letGo() }
            windows.resize(to: taller)
            XCTAssertNil(pull.restingFrame)
            pull.letGo()
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(panel.frame, taller, "let go first: \(letsGoFirst)")
        }
    }

    func testAHiddenCardIsNoLongerPulled() {
        pull.pull(by: 35)
        windows.hide(animated: false)
        XCTAssertNil(pull.restingFrame)

        let elsewhere = home.offsetBy(dx: 500, dy: 100)
        windows.reveal(animated: false, targetFrame: elsewhere, edge: .left)
        pull.pull(by: 10)
        XCTAssertEqual(pull.restingFrame, elsewhere)
        pull.end()
        XCTAssertEqual(panel.frame, elsewhere)
    }

    func testACardOnItsWayToANewSizeIsNotPulled() {
        windows.resize(to: home.insetBy(dx: 20, dy: 20))
        pull.pull(by: 35)
        XCTAssertNil(pull.restingFrame)
    }
}
