import AppKit
import XCTest
@testable import Perch

/// The saved shelves and the round button staying with the card while it bounces and goes
/// away, with real windows far off-screen.
@MainActor
final class ShelfPileMotionTests: XCTestCase {
    private let home = NSRect(x: -20_000, y: -20_000, width: 240, height: 400)
    private var panel: ShelfPanel!
    private var windows: ShelfWindowController!
    private var pile: ShelfPileController!

    override func setUp() async throws {
        panel = ShelfPanel(contentRect: home)
        panel.contentView?.wantsLayer = true
        windows = ShelfWindowController(panel: panel)
        pile = ShelfPileController(card: panel, themeStore: ThemeStore(), thumbnails: ThumbnailStore())
        pile.shelves = {
            (0..<4).map {
                ShelfPileEntry(
                    shelfID: $0 == 0 ? nil : UUID(), name: "", itemCount: 1, previews: [], isOpen: $0 == 0
                )
            }
        }
        pile.button = { .newShelf }
        pile.isHovered = { true }
        windows.onPhaseChange = { [unowned self] in self.pile.cardPhaseDidChange($0, isPeeking: $1) }
        windows.onMotion = { [unowned self] in self.pile.follow($0) }
        windows.reveal(animated: false, targetFrame: home, edge: .right)
        pile.reload()
        try await Task.sleep(for: .milliseconds(350))
    }

    override func tearDown() async throws {
        pile.close()
        panel.close()
    }

    func testEverythingUnderTheCardBouncesWithIt() async throws {
        for clicks in [1, 2] {
            var furthest: CGFloat = 0
            // A stalled machine can miss the deepest moment.
            for _ in 0..<3 where furthest <= 5 {
                windows.pressTowardPutAway(clickCount: clicks)
                furthest = try await furthestTravel()
            }
            XCTAssertGreaterThan(furthest, 5, "click \(clicks)")
        }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(pile.pilePanel.frame, pile.layout.restingWindow)
        XCTAssertEqual(pile.buttonPanel.frame.height, 38)
        XCTAssertFalse(pile.buttonPanel.ignoresMouseEvents)
    }

    func testEverythingUnderTheCardPopsAwayWithIt() async throws {
        try await assertLeavesTogether(edge: .right) {
            windows.pressTowardPutAway(clickCount: 2)
            try await Task.sleep(for: .milliseconds(60))
            windows.hide(animated: true, popping: true)
        }
    }

    func testEverythingUnderTheCardSlidesAwayWithIt() async throws {
        for edge in [ShelfEdge.left, .right, .notch] {
            try await assertLeavesTogether(edge: edge) {
                windows.hide(animated: true, slidingToEdge: true)
            }
        }
    }

    private func assertLeavesTogether(edge: ShelfEdge, _ leave: () async throws -> Void) async throws {
        var furthest: CGFloat = 0
        // A stalled machine can miss all of it.
        for _ in 0..<3 where furthest <= 30 {
            windows.reveal(animated: false, targetFrame: home, edge: edge)
            try await leave()
            furthest = try await furthestTravel()
            try await assertBackInPlaceNextTime()
        }
        XCTAssertGreaterThan(furthest, 30)
    }

    private func assertBackInPlaceNextTime() async throws {
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(panel.isVisible)
        windows.reveal(animated: false, targetFrame: home, edge: .right)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(pile.pilePanel.frame, pile.layout.restingWindow)
        XCTAssertEqual(pile.pilePanel.alphaValue, 1)
        let edge = NSPoint(x: home.midX, y: home.minY)
        XCTAssertEqual(place(of: edge, in: pile.pilePanel), edge)
        XCTAssertEqual(place(of: edge, in: pile.buttonPanel), edge)
    }

    /// How far the card's bottom edge gets, having checked that the rest goes along.
    private func furthestTravel() async throws -> CGFloat {
        let edge = NSPoint(x: home.midX, y: home.minY)
        var furthest: CGFloat = 0
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(12))
            // Out of sight, each window goes back in its own time.
            guard panel.isVisible else { break }
            let card = place(of: edge, in: panel)
            for other in [pile.pilePanel, pile.buttonPanel] {
                let place = place(of: edge, in: other)
                XCTAssertEqual(place.x, card.x, accuracy: 0.5)
                XCTAssertEqual(place.y, card.y, accuracy: 0.5)
            }
            XCTAssertTrue(pile.pilePanel.frame.contains(home), "no room to move up in")
            furthest = max(furthest, hypot(card.x - edge.x, card.y - edge.y))
        }
        return furthest
    }

    /// Where something drawn at `point` is right now, both on the screen. A view's layer moves
    /// in its window's coordinates, whichever way up the view is.
    private func place(of point: NSPoint, in window: NSWindow) -> NSPoint {
        guard let layer = window.contentView?.layer else { return point }
        XCTAssertEqual(layer.anchorPoint, .zero)
        let transform = CATransform3DGetAffineTransform((layer.presentation() ?? layer).transform)
        return window.convertPoint(toScreen: window.convertPoint(fromScreen: point).applying(transform))
    }
}
