import AppKit
import XCTest
@testable import Perch

final class ShelfSwipeHintTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 40, width: 1440, height: 830)
    private let size = NSSize(width: 110, height: 28)

    func testItNamesTheShelfOnEachSide() {
        let one = UUID(), two = UUID()
        let entries = [
            ShelfPileEntry(shelfID: one, name: "Taxes", itemCount: 2, previews: [], isOpen: true),
            ShelfPileEntry(shelfID: two, name: "Robot", itemCount: 1, previews: [], isOpen: false)
        ]
        XCTAssertEqual(entries.hint(swiping: 1, startsNew: false), ShelfSwipeHint(name: "Robot", isEmpty: false, step: 1))
        XCTAssertEqual(
            entries.hint(swiping: -1, startsNew: false), ShelfSwipeHint(name: "", isEmpty: true, step: -1),
            "the default shelf, empty and left out of the pile"
        )
        let main = ShelfPileEntry(shelfID: nil, name: "", itemCount: 3, previews: [], isOpen: false)
        XCTAssertEqual(([main] + entries).hint(swiping: -1, startsNew: false), ShelfSwipeHint(name: "", isEmpty: false, step: -1))
    }

    func testItSitsOnTheSideTheShelfComesFrom() {
        let card = NSRect(x: 600, y: 300, width: 240, height: 300)
        let next = frame(card, step: 1), previous = frame(card, step: -1)
        XCTAssertGreaterThan(next.minX, card.maxX)
        XCTAssertLessThan(previous.maxX, card.minX)
        XCTAssertEqual(next.midY, card.midY)
        XCTAssertEqual(previous.midY, card.midY)
    }

    /// A card at the edge of the screen has only one side with room.
    func testItNeverCoversTheCardOrLeavesTheScreen() {
        for card in [
            NSRect(x: 0, y: 300, width: 240, height: 300),
            NSRect(x: 1200, y: 300, width: 240, height: 300),
            NSRect(x: 60, y: 600, width: 1320, height: 270),
            NSRect(x: 0, y: 40, width: 1440, height: 400),
            NSRect(x: 1360, y: 42, width: 80, height: 20)
        ] {
            for step in [1, -1] {
                let hint = frame(card, step: step)
                XCTAssertTrue(screen.contains(hint), "\(card) \(step): \(hint)")
                // The card moves toward the fingers while it gives way.
                let pulled = card.union(card.offsetBy(dx: -CGFloat(step) * ShelfSwipeTracker.maximumPull, dy: 0))
                XCTAssertFalse(hint.intersects(pulled), "\(card) \(step): \(hint)")
            }
        }
    }

    private func frame(_ card: NSRect, step: Int) -> NSRect {
        ShelfSwipeHint.frame(size: size, card: card, step: step, screen: screen)
    }
}
