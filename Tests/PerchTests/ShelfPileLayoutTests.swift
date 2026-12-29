import AppKit
import XCTest
@testable import Perch

final class ShelfPileLayoutTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private let card = NSRect(x: 12, y: 400, width: 200, height: 160)

    private func layout(
        _ count: Int,
        card: NSRect? = nil,
        side: ShelfPileLayout.Side = .center,
        scrolled: CGFloat = 0
    ) -> ShelfPileLayout {
        ShelfPileLayout(count: count, card: card ?? self.card, cornerRadius: 18, screen: screen, side: side, scrolled: scrolled)
    }

    /// One layer per shelf, up to as many as still look like a pile.
    func testUpToFiveShelvesShowAnEdgeEachNarrowerAndThinnerThanTheLast() {
        for count in 1...30 {
            let pile = layout(count)
            XCTAssertEqual(pile.tucked.count, count)
            let layers = Array(pile.tucked.prefix(5))
            for (outer, inner) in zip([card] + layers, layers) {
                XCTAssertLessThan(inner.width, outer.width)
                XCTAssertLessThanOrEqual(inner.minY, outer.minY - 4, "\(count) shelves")
                XCTAssertEqual(inner.midX, card.midX, accuracy: 0.01)
            }
            for hidden in pile.tucked.dropFirst(5) { XCTAssertEqual(hidden, layers.last) }
        }
        XCTAssertEqual(layout(9).tucked.prefix(5).map(\.minY), [392, 385, 379, 374, 370])
    }

    func testTheRestingWindowHugsTheEdges() {
        XCTAssertEqual(layout(1).restingWindow, NSRect(x: 12, y: 392, width: 200, height: 8 + 18))
        XCTAssertEqual(layout(4).restingWindow, NSRect(x: 12, y: 374, width: 200, height: 26 + 18))
        XCTAssertTrue(layout(0).restingWindow.isEmpty)
    }

    func testASpreadPileListsEveryShelfBelowTheCard() {
        let pile = layout(4)
        XCTAssertLessThan(pile.spreadWindow.maxY, card.minY)
        XCTAssertLessThan(pile.spread[0].maxY, card.minY)
        for (upper, lower) in zip(pile.spread, pile.spread.dropFirst()) {
            XCTAssertEqual(upper.minY - lower.maxY, ShelfPileLayout.gap)
        }
        XCTAssertTrue(pile.spread.allSatisfy { pile.spreadWindow.contains($0) })
    }

    func testANarrowCardStillSpreadsWideEnoughToReadAndStaysOnItsSide() {
        let empty = NSRect(x: 12, y: 400, width: 80, height: 64)
        XCTAssertEqual(layout(2, card: empty, side: .left).spread[0].minX, 12)
        XCTAssertGreaterThanOrEqual(layout(2, card: empty, side: .left).spread[0].width, 200)

        let right = NSRect(x: 1348, y: 400, width: 80, height: 64)
        XCTAssertEqual(layout(2, card: right, side: .right).spread[0].maxX, right.maxX)
        let nearTheEdge = layout(2, card: right, side: .center).spread[0]
        XCTAssertLessThanOrEqual(nearTheEdge.maxX, screen.maxX)
    }

    func testWithoutRoomBelowTheListOpensBesideTheCard() {
        let left = NSRect(x: 12, y: 40, width: 200, height: 700)
        let right = NSRect(x: 1228, y: 40, width: 200, height: 700)
        let middleLeft = NSRect(x: 500, y: 20, width: 200, height: 160)
        let middleRight = NSRect(x: 800, y: 20, width: 200, height: 160)
        let cases: [(NSRect, ShelfPileLayout.Side, Bool)] = [
            (left, .left, true), (right, .right, false), (middleLeft, .center, true), (middleRight, .center, false)
        ]
        for (card, side, opensRight) in cases {
            for count in [2, 4, 10] {
                let list = layout(count, card: card, side: side).spreadWindow
                XCTAssertTrue(screen.contains(list))
                XCTAssertFalse(list.intersects(card))
                XCTAssertEqual(opensRight ? list.minX - card.maxX : card.minX - list.maxX, 8)
                XCTAssertEqual(list.minY, card.minY, "level with the card's bottom, where it was clicked")
                XCTAssertEqual(layout(count, card: card, side: side).maxScroll, 0)
            }
        }
    }

    func testACardStopsHighEnoughForTheEdgesUnderIt() {
        for count in 0...12 {
            let y = ShelfPileLayout.lowestCard(above: screen.minY, margin: 8, shelves: count)
            let pile = layout(count, card: NSRect(x: 12, y: y, width: 200, height: 100))
            for edge in pile.tucked { XCTAssertGreaterThan(edge.minY, screen.minY) }
        }
        XCTAssertEqual(ShelfPileLayout.lowestCard(above: 100, margin: 8, shelves: 0), 108)
    }

    /// Only the layers under the card are limited. The list is for seeing them all.
    func testTheListShowsEveryShelfTheScreenHasRoomFor() {
        for count in [7, 10, 15] {
            let pile = layout(count)
            XCTAssertEqual(pile.maxScroll, 0, "\(count) shelves")
            XCTAssertTrue(pile.spread.allSatisfy(pile.spreadWindow.contains))
            XCTAssertTrue(screen.contains(pile.spreadWindow))
            XCTAssertFalse(pile.spreadWindow.intersects(card))
        }
        let short = NSRect(x: 12, y: 800, width: 200, height: 60)
        XCTAssertLessThan(layout(10, card: short).spreadWindow.maxY, short.minY)
        // Too many to end level with the card's bottom, so they start at the top instead.
        XCTAssertEqual(layout(15).spreadWindow.maxY, screen.maxY - 8)
    }

    func testAShelfHasRoomForItsNameAndBothActions() {
        let shelf = layout(1, card: NSRect(x: 12, y: 400, width: 80, height: 80)).spread[0]
        let pencil = ShelfPileLayout.pencil(in: shelf), trash = ShelfPileLayout.trash(in: shelf)
        XCTAssertEqual(pencil.maxX, trash.minX)
        XCTAssertEqual(trash.maxX, shelf.maxX)
        XCTAssertGreaterThan(pencil.minX - shelf.minX - ShelfPileLayout.nameInset(previews: 3), 80)
    }

    func testAListTallerThanTheScreenScrollsToItsLastShelf() {
        let top = layout(40)
        XCTAssertGreaterThan(top.maxScroll, 0)
        XCTAssertTrue(screen.contains(top.spreadWindow))
        XCTAssertLessThan(top.spread.last!.minY, top.spreadWindow.minY)

        let end = layout(40, scrolled: 9_999)
        XCTAssertGreaterThanOrEqual(end.spread.last!.minY, end.spreadWindow.minY)
        XCTAssertLessThanOrEqual(end.spread.last!.maxY, end.spreadWindow.maxY)
    }

    func testSwipingGoesRoundInALoopThroughTheDefaultShelf() {
        let one = UUID(), two = UUID()
        func entries(_ ids: [UUID?], open: UUID?) -> [ShelfPileEntry] {
            ids.map { ShelfPileEntry(shelfID: $0, name: "", itemCount: 0, previews: [], isOpen: $0 == open) }
        }
        // With something on the default shelf, and with it empty and left out of the pile.
        for ids in [[nil, one, two], [one, two]] as [[UUID?]] {
            XCTAssertTrue(entries(ids, open: one).canSwipe(startsNew: false))
            XCTAssertEqual(entries(ids, open: one).stop(swiping: 1, startsNew: false), .shelf(two))
            XCTAssertEqual(entries(ids, open: two).stop(swiping: 1, startsNew: false), .shelf(nil), "all the way one way is the default shelf")
            XCTAssertEqual(entries(ids, open: two).stop(swiping: -1, startsNew: false), .shelf(one))
            XCTAssertEqual(entries(ids, open: one).stop(swiping: -1, startsNew: false), .shelf(nil), "and so is all the way back")
        }
        let home = entries([nil, one, two], open: nil)
        XCTAssertEqual(home.stop(swiping: 1, startsNew: false), .shelf(one))
        XCTAssertEqual(home.stop(swiping: -1, startsNew: false), .shelf(two), "back the way you came")
    }

    func testANewShelfComesAfterTheLastOne() {
        let one = UUID(), two = UUID()
        func entries(open: UUID?, _ ids: [UUID?]) -> [ShelfPileEntry] {
            ids.map { ShelfPileEntry(shelfID: $0, name: "", itemCount: 1, previews: [], isOpen: $0 == open) }
        }
        let all: [UUID?] = [nil, one, two]
        XCTAssertEqual(entries(open: two, all).stop(swiping: 1, startsNew: true), .newShelf)
        XCTAssertEqual(entries(open: nil, all).stop(swiping: -1, startsNew: true), .newShelf)
        XCTAssertEqual(entries(open: nil, all).stop(swiping: 1, startsNew: true), .shelf(one))
        XCTAssertEqual(entries(open: one, all).stop(swiping: -1, startsNew: true), .shelf(nil))
        XCTAssertTrue(entries(open: nil, [nil]).canSwipe(startsNew: true), "the very first saved shelf")
        XCTAssertEqual(entries(open: nil, [nil]).stop(swiping: 1, startsNew: true), .newShelf)
        XCTAssertTrue(entries(open: nil, [nil]).hint(swiping: 1, startsNew: true).isNew)
    }

    func testThereIsNothingToSwipeToWithoutSavedShelves() {
        XCTAssertFalse([ShelfPileEntry]().canSwipe(startsNew: false))
        XCTAssertFalse([ShelfPileEntry(shelfID: nil, name: "", itemCount: 3, previews: [], isOpen: true)].canSwipe(startsNew: false))
        XCTAssertTrue([ShelfPileEntry(shelfID: UUID(), name: "", itemCount: 3, previews: [], isOpen: true)].canSwipe(startsNew: false))
    }
}
