import AppKit
import XCTest
@testable import Perch

/// The saved shelves tucked under the card, driven with real events far off-screen.
@MainActor
final class ShelfPileTests: XCTestCase {
    func testClickingTheEdgesSpreadsThePileAndClickingAShelfOpensIt() throws {
        let pile = Pile(shelves: 3)
        defer { pile.close() }
        XCTAssertFalse(pile.controller.isSpread)

        pile.click(pile.layout.tucked[2].bottom)
        XCTAssertTrue(pile.controller.isSpread)
        XCTAssertEqual(pile.opened, [])

        pile.click(pile.layout.spread[1].center)
        XCTAssertEqual(pile.opened, [pile.ids[2]])
        XCTAssertFalse(pile.controller.isSpread)
    }

    func testEveryEdgeIsDrawnWhereItIsClicked() async throws {
        for count in [1, 3, 7] {
            let pile = Pile(shelves: count)
            defer { pile.close() }
            try await pile.fadeIn()
            for edge in pile.layout.tucked {
                XCTAssertGreaterThan(try pile.opacity(at: NSPoint(x: edge.midX, y: edge.minY + 1.5)), 0.5, "\(count) shelves")
            }
        }
    }

    func testTheEdgesShowOnlyWhileThePointerIsOnPerch() async throws {
        let pile = Pile(shelves: 2, isHovered: false)
        defer { pile.close() }
        func check(shown: Bool, _ when: String) throws {
            for edge in pile.layout.tucked {
                let opacity = try pile.opacity(at: edge.bottom)
                XCTAssertEqual(opacity > 0.5, shown, when)
                XCTAssertEqual(opacity > 0, shown, when)
            }
            XCTAssertEqual(pile.pilePanel.ignoresMouseEvents, !shown, when)
            XCTAssertEqual(pile.controller.occupiedFrames.isEmpty, !shown, when)
        }
        try await pile.fadeIn()
        try check(shown: false, "at rest")

        pile.hover(true)
        try await pile.fadeIn()
        try check(shown: true, "pointing")

        pile.hover(false)
        XCTAssertTrue(pile.pilePanel.ignoresMouseEvents)
        try await pile.fadeIn()
        try check(shown: false, "pointer gone")
    }

    func testAnOpenListStaysClickableWhateverTheCardThinksOfThePointer() throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        pile.controller.setSpread(true)
        pile.hover(false)
        XCTAssertFalse(pile.pilePanel.ignoresMouseEvents)
        XCTAssertFalse(pile.controller.occupiedFrames.isEmpty)
    }

    /// The spot a click or swipe left the pointer in only matters while it is off the card.
    func testAPointerBackOnTheCardIsNoLongerWatched() async throws {
        let pile = Pile(shelves: 1, isHovered: false)
        defer { pile.close() }
        let card = pile.card.frame
        for (point, isStillHeld) in [(card.center, false), (NSPoint(x: card.maxX + 40, y: card.midY), true)] {
            pile.controller.pointer = { point }
            pile.controller.holdPointer(at: card.insetBy(dx: -80, dy: 0), catchesScrolls: false)
            XCTAssertFalse(pile.controller.occupiedFrames.isEmpty)
            try await Task.sleep(for: .milliseconds(1_000))
            XCTAssertEqual(!pile.controller.occupiedFrames.isEmpty, isStillHeld)
        }
    }

    func testTheEdgesKeepUpWithACardThatChangesShelfAndSize() async throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        try await pile.fadeIn()

        pile.switchTo(1)
        pile.card.setFrame(NSRect(x: -20_000, y: -20_150, width: 320, height: 310), display: false)
        try await Task.sleep(for: .milliseconds(60))

        // The second one was in the pile before, narrower.
        let first = pile.layout.tucked[0], second = pile.layout.tucked[1]
        XCTAssertGreaterThan(try pile.opacity(at: NSPoint(x: second.maxX - 18, y: second.minY + 6)), 0.5)
        let above = NSPoint(x: first.midX, y: pile.card.frame.minY + 6)
        XCTAssertEqual(try pile.opacity(at: above), 0, "drawn behind the see-through card")
    }

    func testPullingTheCardAsideUncoversTheNextShelf() async throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        try await pile.fadeIn()
        let resting = pile.card.frame
        let uncovered = NSPoint(x: resting.maxX - 12, y: resting.midY)

        pile.controller.setRestingCard(resting)
        pile.card.setFrameOrigin(NSPoint(x: resting.minX - 40, y: resting.minY))
        XCTAssertEqual(pile.pilePanel.frame.minY, resting.minY - 15)
        XCTAssertEqual(pile.layout.tucked[0].midX, resting.midX)
        // A slow machine draws it a moment later.
        for _ in 0..<40 where try pile.opacity(at: uncovered) <= 0.5 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertGreaterThan(try pile.opacity(at: uncovered), 0.5)

        pile.card.setFrameOrigin(resting.origin)
        pile.controller.setRestingCard(nil)
        XCTAssertEqual(pile.pilePanel.frame, pile.layout.restingWindow)
    }

    func testMainIsInThePileWhileAnotherShelfIsOpen() throws {
        let pile = Pile(shelves: 2, open: 1)
        defer { pile.close() }

        pile.click(pile.layout.tucked[0].bottom)
        pile.click(pile.layout.spread[0].center)

        XCTAssertEqual(pile.opened, [nil])
    }

    func testClickingBetweenShelvesOnlyClosesThePile() throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        pile.controller.setSpread(true)

        let first = pile.layout.spread[0]
        pile.click(NSPoint(x: first.midX, y: first.minY - ShelfPileLayout.gap / 2))

        XCTAssertFalse(pile.controller.isSpread)
        XCTAssertEqual(pile.opened, [])
    }

    func testEscapeStopsARenameFirstAndThenClosesThePile() throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        XCTAssertFalse(pile.controller.catchesEscape)
        pile.controller.setSpread(true)
        XCTAssertTrue(pile.controller.catchesEscape)

        pile.click(ShelfPileLayout.pencil(in: pile.layout.spread[0]).center)
        pile.field?.stringValue = "Something else"
        pile.controller.pressEscape()
        XCTAssertNil(pile.field)
        XCTAssertEqual(pile.renamed.count, 0)
        XCTAssertTrue(pile.controller.isSpread)

        pile.controller.pressEscape()
        XCTAssertFalse(pile.controller.isSpread)
        XCTAssertFalse(pile.controller.catchesEscape)
    }

    func testReleasingSomewhereElseOpensNothing() throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        pile.controller.setSpread(true)

        pile.send(.leftMouseDown, at: pile.layout.spread[0].center)
        pile.send(.leftMouseUp, at: pile.layout.spread[1].center)

        XCTAssertEqual(pile.opened, [])
        XCTAssertTrue(pile.controller.isSpread)
    }

    /// The first click opens the shelf at once instead of waiting to see if a second comes.
    func testDoubleClickingAShelfOpensItAndThenRenames() throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        pile.controller.setSpread(true)
        let spot = pile.layout.spread[0].center

        pile.click(spot)
        pile.click(spot, count: 2)

        XCTAssertEqual(pile.opened, [pile.ids[1]])
        XCTAssertEqual(pile.renamesOfOpenShelf, 1)
        XCTAssertFalse(pile.controller.isSpread)
    }

    func testThePencilRenamesWithoutOpening() throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        pile.controller.setSpread(true)

        pile.click(ShelfPileLayout.pencil(in: pile.layout.spread[1]).center)
        let field = try XCTUnwrap(pile.field)
        XCTAssertTrue(pile.controller.holdsShelfOpen)
        field.stringValue = "Taxes"
        pile.click(pile.layout.spread[1].bottom)

        XCTAssertEqual(pile.renamed.map(\.0), [pile.ids[2]])
        XCTAssertEqual(pile.renamed.map(\.1), ["Taxes"])
        XCTAssertNil(pile.field)
        XCTAssertEqual(pile.opened, [], "the click only ended the rename")
    }

    func testMainHasNoPencilAndNoTrash() throws {
        for action in [ShelfPileLayout.pencil, ShelfPileLayout.trash] {
            let pile = Pile(shelves: 2, open: 1)
            defer { pile.close() }
            pile.controller.setSpread(true)

            pile.click(action(pile.layout.spread[0]).center)

            XCTAssertNil(pile.field)
            XCTAssertEqual(pile.deleted, [])
            XCTAssertEqual(pile.opened, [nil])
        }
    }

    func testTheTrashDeletesThatShelfAndTheListStays() throws {
        let pile = Pile(shelves: 3)
        defer { pile.close() }
        pile.controller.setSpread(true)
        pile.whileDeleting = {
            XCTAssertFalse(pile.controller.catchesEscape, "Escape belongs to the question")
            XCTAssertTrue(pile.controller.holdsShelfOpen)
        }

        let trash = ShelfPileLayout.trash(in: pile.layout.spread[1]).center
        pile.controller.pointer = { trash }
        pile.click(trash)
        XCTAssertEqual(pile.deleted, [pile.ids[2]])
        XCTAssertEqual(pile.opened, [])
        XCTAssertTrue(pile.controller.isSpread)
        XCTAssertTrue(pile.controller.catchesEscape)
        XCTAssertFalse(pile.controller.holdsShelfOpen)

        pile.click(trash, count: 2)
        XCTAssertEqual(pile.deleted.count, 1, "a double-click is one click")
    }

    func testAListBesideTheCardShowsNothingBelowItsEnd() async throws {
        let pile = Pile(shelves: 10)
        defer { pile.close() }
        pile.controller.screen = { $0.insetBy(dx: -600, dy: -80) }
        pile.controller.pointer = { [unowned pile] in pile.card.frame.center }
        pile.controller.setSpread(true)
        try await Task.sleep(for: .milliseconds(1_000))
        let list = pile.layout.spreadWindow
        XCTAssertGreaterThan(list.minX, pile.card.frame.maxX)
        XCTAssertGreaterThan(try pile.opacity(at: pile.layout.spread[1].center), 0.9)
        for y in stride(from: pile.pilePanel.frame.minY + 1, to: list.minY - 1, by: 6) {
            XCTAssertLessThan(try pile.opacity(at: NSPoint(x: list.midX, y: y)), 0.05)
        }
    }

    func testDeletingTheLastShelfInTheListClosesIt() throws {
        let pile = Pile(shelves: 1)
        defer { pile.close() }
        pile.controller.setSpread(true)
        pile.whileDeleting = { pile.ids.removeLast() }
        pile.click(ShelfPileLayout.trash(in: pile.layout.spread[0]).center)
        XCTAssertFalse(pile.controller.isSpread)
        XCTAssertFalse(pile.controller.catchesEscape)
    }

    /// The pointer is on the question's button, not on the list, when it is answered.
    func testTheListWaitsForThePointerToComeBackFromTheQuestion() async throws {
        let pile = Pile(shelves: 3)
        defer { pile.close() }
        pile.controller.setSpread(true)
        let trash = ShelfPileLayout.trash(in: pile.layout.spread[1]).center
        pile.controller.pointer = { NSPoint(x: 0, y: 0) }
        pile.click(trash)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(pile.controller.isSpread)
        XCTAssertTrue(pile.controller.holdsShelfOpen)

        pile.controller.pointer = { trash }
        try await Task.sleep(for: .milliseconds(150))
        pile.controller.pointer = { NSPoint(x: 0, y: 0) }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(pile.controller.isSpread)
    }

    /// Scrolling moves the shelves, not the pointer.
    func testScrollingALongListPointsAtTheShelfNowUnderThePointer() throws {
        let pile = Pile(shelves: 10)
        defer { pile.close() }
        pile.controller.screen = { $0.insetBy(dx: -600, dy: -80) }
        pile.controller.setSpread(true)
        let point = pile.layout.spread[1].center
        pile.controller.pointer = { point }
        pile.move(to: point)
        XCTAssertEqual(pile.controller.hoveredShelf, pile.ids[2])

        try pile.scroll(by: -100)
        XCTAssertEqual(pile.layout.spread[3].midY, point.y, accuracy: 1)
        XCTAssertEqual(pile.controller.hoveredShelf, pile.ids[4])
        pile.click(ShelfPileLayout.trash(in: pile.layout.spread[3]).center)
        XCTAssertEqual(pile.deleted, [pile.ids[4]])
    }

    /// Nothing of the list may show past its ends, where it is cut off.
    func testALongListFadesOutWhereThereIsMore() async throws {
        let pile = Pile(shelves: 10)
        defer { pile.close() }
        pile.controller.screen = { $0.insetBy(dx: -600, dy: -80) }
        pile.controller.pointer = { [unowned pile] in pile.card.frame.center }
        pile.controller.setSpread(true)
        try await Task.sleep(for: .milliseconds(1_000))
        let list = pile.layout.spreadWindow
        XCTAssertTrue(pile.controller.isSpread)
        let top = NSPoint(x: list.minX + 60, y: list.maxY - 2), bottom = NSPoint(x: list.minX + 60, y: list.minY + 1)
        XCTAssertGreaterThan(try pile.opacity(at: top), 0.9)
        XCTAssertLessThan(try pile.opacity(at: bottom), 0.3)

        try pile.scroll(by: -30)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertLessThan(try pile.opacity(at: top), 0.3)

        try pile.scroll(by: -9_999)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThan(try pile.opacity(at: bottom), 0.9)
    }

    func testTheButtonActsOnceHoweverOftenItIsClicked() throws {
        let pile = Pile(shelves: 1, button: .newShelf)
        defer { pile.close() }

        pile.clickButton(count: 1)
        pile.clickButton(count: 2)

        XCTAssertEqual(pile.buttons, [.newShelf])
    }

    func testTheButtonHidesWhileThePileIsSpreadOrADragIsOn() throws {
        let pile = Pile(shelves: 1, button: .main)
        defer { pile.close() }
        XCTAssertTrue(pile.controller.showsButton)

        pile.controller.setSpread(true)
        XCTAssertFalse(pile.controller.showsButton)
        pile.controller.setSpread(false)
        XCTAssertTrue(pile.controller.showsButton)

        pile.controller.setDragActive(true)
        XCTAssertFalse(pile.controller.showsButton)
    }

    /// Everything the pile covers is taken from the app underneath.
    func testNothingIsOnScreenWithoutSavedShelvesOrWhileTheCardIsHidden() throws {
        let none = Pile(shelves: 0)
        defer { none.close() }
        XCTAssertFalse(none.controller.isPileOnScreen)

        let pile = Pile(shelves: 2)
        defer { pile.close() }
        XCTAssertTrue(pile.controller.isPileOnScreen)
        pile.controller.cardPhaseDidChange(.hidden, isPeeking: false)
        XCTAssertFalse(pile.controller.isPileOnScreen)
        XCTAssertTrue(pile.controller.occupiedFrames.isEmpty)
    }

    func testThePileFollowsTheCard() throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        let before = pile.pilePanel.frame

        pile.card.setFrame(pile.card.frame.offsetBy(dx: 40, dy: 30), display: false)

        XCTAssertEqual(pile.pilePanel.frame, before.offsetBy(dx: 40, dy: 30))
    }

    func testADragPassesThroughThePile() throws {
        let pile = Pile(shelves: 2)
        defer { pile.close() }
        pile.controller.setSpread(true)

        pile.controller.setDragActive(true)

        XCTAssertFalse(pile.controller.isSpread)
        XCTAssertTrue(pile.pilePanel.ignoresMouseEvents)
        pile.controller.setDragActive(false)
        XCTAssertFalse(pile.pilePanel.ignoresMouseEvents)
    }
}

private extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
    /// Just inside the bottom edge, which is all that shows of a tucked shelf.
    var bottom: NSPoint { NSPoint(x: midX, y: minY + 3) }
}

@MainActor
private final class Pile {
    let card = ShelfPanel(contentRect: NSRect(x: -20_000, y: -20_000, width: 240, height: 160))
    let controller: ShelfPileController
    /// Main is nil, at the front.
    var ids: [UUID?]
    private var open: Int
    private(set) var opened: [UUID?] = []
    private(set) var renamed: [(UUID?, String)] = []
    private(set) var deleted: [UUID?] = []
    var whileDeleting: () -> Void = {}
    private(set) var renamesOfOpenShelf = 0
    private(set) var buttons: [ShelfTitle.Button] = []

    private var isHovered: Bool

    init(shelves: Int, open: Int = 0, button: ShelfTitle.Button? = nil, isHovered: Bool = true) {
        self.isHovered = isHovered
        ids = [nil] + (0..<shelves).map { _ in UUID() }
        self.open = open
        controller = ShelfPileController(card: card, themeStore: ThemeStore(), thumbnails: ThumbnailStore())
        controller.shelves = { [unowned self] in
            self.ids.enumerated().map { index, id in
                ShelfPileEntry(
                    shelfID: id, name: id == nil ? "" : "Shelf \(index)", itemCount: index,
                    previews: [], isOpen: index == self.open
                )
            }
        }
        controller.button = { button }
        controller.isHovered = { [unowned self] in self.isHovered }
        controller.onOpen = { [unowned self] in
            self.opened.append($0)
            self.open = self.ids.firstIndex(of: $0) ?? 0
            self.controller.reload()
        }
        controller.onRename = { [unowned self] in self.renamed.append(($0, $1)) }
        controller.onDelete = { [unowned self] in
            self.deleted.append($0)
            self.whileDeleting()
            self.controller.reload()
        }
        controller.onRenameOpenShelf = { [unowned self] in self.renamesOfOpenShelf += 1 }
        controller.onButton = { [unowned self] in self.buttons.append($0) }
        card.orderFrontRegardless()
        controller.cardPhaseDidChange(.revealed, isPeeking: false)
        controller.reload()
    }

    func hover(_ isHovered: Bool) {
        self.isHovered = isHovered
        controller.hoverDidChange()
    }

    func switchTo(_ index: Int) {
        open = index
        controller.reload()
    }

    var layout: ShelfPileLayout { controller.layout }
    var pilePanel: ShelfPanel { controller.pilePanel }
    var field: NSTextField? { controller.pileView.subviews.compactMap { $0 as? NSTextField }.first }

    func fadeIn() async throws {
        controller.pileView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
    }

    /// Of what the pile draws at a point on the screen.
    func opacity(at point: NSPoint) throws -> CGFloat {
        let view = controller.pileView
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let x = (point.x - pilePanel.frame.minX) * scale, y = (pilePanel.frame.maxY - point.y) * scale
        return try XCTUnwrap(bitmap.colorAt(x: Int(x), y: Int(y))).alphaComponent
    }

    func click(_ point: NSPoint, count: Int = 1) {
        send(.leftMouseDown, at: point, count: count)
        send(.leftMouseUp, at: point, count: count)
    }

    func send(_ type: NSEvent.EventType, at point: NSPoint, count: Int = 1) {
        send(type, at: point, count: count, to: pilePanel)
    }

    func scroll(by points: Int32) throws {
        let event = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0
        ))
        controller.pileView.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
    }

    func clickButton(count: Int) {
        let center = controller.buttonPanel.frame.center
        send(.leftMouseDown, at: center, count: count, to: controller.buttonPanel)
        send(.leftMouseUp, at: center, count: count, to: controller.buttonPanel)
    }

    func move(to point: NSPoint) { controller.pileView.onMove(point) }

    /// `point` is on the screen.
    private func send(_ type: NSEvent.EventType, at point: NSPoint, count: Int, to window: NSWindow) {
        window.sendEvent(NSEvent.mouseEvent(
            with: type,
            location: window.convertPoint(fromScreen: point),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: count,
            pressure: 1
        )!)
    }

    func close() {
        controller.close()
        card.close()
    }
}
