import XCTest
@testable import Perch

/// Main is only its files. Other shelves always say where you are.
@MainActor
final class ShelfHomecomingTests: XCTestCase {
    private let main = ShelfTitle(name: "", isMain: true, offersNew: true)
    private let apps = ShelfTitle(name: "Apps", isMain: false, offersNew: true)

    func testMainNeverHasANameLine() {
        let state = RowInteractionState()
        state.shelfTitle = main
        state.isCardHovered = true

        XCTAssertFalse(state.showsShelfTitle)
        XCTAssertEqual(state.topStrip.height, 0)
    }

    func testOtherShelvesShowTheirNameWithOrWithoutThePointer() {
        let state = RowInteractionState()
        state.shelfTitle = main
        state.shelfTitle = apps

        XCTAssertTrue(state.showsShelfTitle)
        XCTAssertEqual(state.topStrip.height, RowMetrics.shelfTitleHeight)

        state.shelfTitle = nil
        XCTAssertFalse(state.showsShelfTitle)
        XCTAssertEqual(state.topStrip.height, 0)
    }

    /// Home and on to another shelf in one go, without moving the pointer.
    func testAShelfOpenedStraightFromMainHasItsButton() {
        let state = RowInteractionState()
        state.isCardHovered = true
        state.shelfTitle = apps
        state.shelfTitle = main
        XCTAssertNil(state.shelfButton(isEmpty: false))

        state.shelfTitle = apps
        XCTAssertEqual(state.shelfButton(isEmpty: false), .main)
    }

    func testTheButtonShowsOnlyUnderThePointer() {
        let state = RowInteractionState()
        XCTAssertNil(state.shelfButton(isEmpty: false))
        state.shelfTitle = main
        XCTAssertNil(state.shelfButton(isEmpty: false))

        state.isCardHovered = true
        XCTAssertEqual(state.shelfButton(isEmpty: false), .newShelf)
        XCTAssertNil(state.shelfButton(isEmpty: true), "it already is a new one")

        state.shelfTitle = apps
        XCTAssertEqual(state.shelfButton(isEmpty: true), .main)
        state.isCardHovered = false
        XCTAssertNil(state.shelfButton(isEmpty: true))
    }

    /// The click that comes home leaves the pointer on the card.
    func testComingHomeUnderThePointerStaysBareUntilItLeaves() {
        let state = RowInteractionState()
        state.shelfTitle = apps
        state.isCardHovered = true

        state.shelfTitle = main
        XCTAssertNil(state.shelfButton(isEmpty: false))

        state.isCardHovered = false
        state.isCardHovered = true
        XCTAssertEqual(state.shelfButton(isEmpty: false), .newShelf)
    }

    /// The + starts Main over without leaving it.
    func testAFreshMainStaysBareUntilThePointerLeaves() {
        let state = RowInteractionState()
        state.shelfTitle = main
        state.isCardHovered = true

        state.restOnMain()
        XCTAssertNil(state.shelfButton(isEmpty: false))
        state.isCardHovered = false
        state.isCardHovered = true
        XCTAssertEqual(state.shelfButton(isEmpty: false), .newShelf)

        state.shelfTitle = apps
        state.restOnMain()
        XCTAssertEqual(state.shelfButton(isEmpty: false), .main)
    }

    func testOnlyArrivingFromAnotherShelfIsAHomecoming() {
        let state = RowInteractionState()
        state.shelfTitle = main
        XCTAssertEqual(state.homecomings, 0)

        state.shelfTitle = apps
        state.shelfTitle?.name = "Taxes"
        XCTAssertEqual(state.homecomings, 0)

        state.shelfTitle = main
        state.shelfTitle = ShelfTitle(name: "", isMain: true, offersNew: false)
        XCTAssertEqual(state.homecomings, 1)
    }

    func testTheStripsMoveTogetherAndLandExactly() {
        let start = TopStripProgress(grabber: 0, title: 1)
        let target = TopStripProgress(grabber: 1, title: 0)

        XCTAssertEqual(start.moved(toward: target, by: 0.25), TopStripProgress(grabber: 0.25, title: 0.75))
        XCTAssertEqual(start.moved(toward: target, by: 1), target)
        XCTAssertEqual(start.moved(toward: target, by: 3), target)
        XCTAssertEqual(target.height, RowMetrics.grabberZoneHeight)
    }
}
