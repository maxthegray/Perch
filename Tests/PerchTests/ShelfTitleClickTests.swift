import AppKit
import XCTest
@testable import Perch

/// The shelf's name on the card: a double-click renames it, and it does nothing else.
@MainActor
final class ShelfTitleClickTests: XCTestCase {
    private let taxes = ShelfTitle(name: "Taxes", isMain: false, offersNew: false)

    func testDoubleClickingTheNameRenames() throws {
        let card = Card(title: taxes)
        defer { card.close() }

        card.press(at: card.nameCenter)
        XCTAssertEqual(card.renames, 0)
        card.press(at: card.nameCenter, clickCount: 2)

        XCTAssertEqual(card.renames, 1)
    }

    func testClicksOnTheNameNeverCountTowardPuttingTheShelfAway() throws {
        let card = Card(title: taxes, isFloating: true)
        defer { card.close() }

        for count in 1...3 { card.press(at: card.nameCenter, clickCount: count) }

        XCTAssertEqual(card.putAways, 0)
        XCTAssertEqual(card.dismissals, 0)
    }

    func testMainHasNoNameToClick() throws {
        let card = Card(title: ShelfTitle(name: "", isMain: true, offersNew: true))
        defer { card.close() }

        card.press(at: card.nameCenter)
        card.press(at: card.nameCenter, clickCount: 2)

        XCTAssertEqual(card.renames, 0)
    }

    /// The first click opened this shelf from the pile, right under the pointer.
    func testTheRestOfADoubleClickInThePileRenamesTheShelfItOpened() throws {
        for isFloating in [true, false] {
            let card = Card(title: taxes, isFloating: isFloating)
            defer { card.close() }
            card.openedFromPile()

            card.press(at: NSPoint(x: 120, y: 90), clickCount: 2)
            card.press(at: NSPoint(x: 120, y: 90), clickCount: 3)

            XCTAssertEqual(card.renames, 1)
            XCTAssertEqual(card.dismissals, 0)
            XCTAssertEqual(card.putAways, 0, "floating: \(isFloating)")
        }
    }

    /// The + leaves an empty shelf, which a stray click would dismiss.
    func testTheRestOfADoubleClickOnTheButtonDoesNothing() throws {
        for isFloating in [true, false] {
            let card = Card(title: ShelfTitle(name: "", isMain: true, offersNew: true), isFloating: isFloating)
            defer { card.close() }
            card.switchedByButton()

            for count in 2...3 { card.press(at: NSPoint(x: 120, y: 90), clickCount: count) }
            XCTAssertEqual(card.renames, 0)
            XCTAssertEqual(card.dismissals, 0)
            XCTAssertEqual(card.putAways, 0, "floating: \(isFloating)")

            card.press(at: NSPoint(x: 120, y: 90))
            XCTAssertEqual(card.dismissals, isFloating ? 1 : 0)
        }
    }

    func testClickingAnywhereElseOnTheCardFinishesARename() throws {
        let spots = [
            NSPoint(x: 2, y: 10), NSPoint(x: 238, y: 10), NSPoint(x: 120, y: 90),
            NSPoint(x: 4, y: 156), NSPoint(x: 236, y: 156)
        ]
        for spot in spots {
            let card = Card(title: taxes)
            defer { card.close() }
            let field = try card.beginRename()
            field.stringValue = "College"

            card.press(at: spot)

            XCTAssertEqual(card.newNames, ["College"], "clicked \(spot)")
            XCTAssertNil(field.superview, "clicked \(spot)")
        }
    }

    /// A click on an empty floating shelf closes it, but not the one that ends a rename.
    func testTheClickThatFinishesARenameDoesNothingElse() throws {
        let card = Card(title: taxes, isFloating: true)
        defer { card.close() }
        _ = try card.beginRename()

        card.press(at: NSPoint(x: 120, y: 90))
        XCTAssertEqual(card.dismissals, 0)

        card.press(at: NSPoint(x: 120, y: 90))
        XCTAssertEqual(card.dismissals, 1)
    }

    func testClickingInsideTheFieldKeepsRenaming() throws {
        let card = Card(title: taxes)
        defer { card.close() }
        let field = try card.beginRename()

        XCTAssertTrue(card.hitView(at: card.nameCenter)?.isDescendant(of: field) == true)
        XCTAssertNotNil(field.superview)
        XCTAssertTrue(card.newNames.isEmpty)
    }

}

@MainActor
private final class Card {
    private let hostView: ShelfHostView
    private let panel: ShelfPanel
    private let store: ItemStore
    let nameRect: NSRect
    private(set) var renames = 0
    private(set) var putAways = 0
    private(set) var newNames: [String] = []
    private(set) var dismissals = 0

    var nameCenter: NSPoint { NSPoint(x: nameRect.minX + 10, y: nameRect.midY) }

    init(title: ShelfTitle, isFloating: Bool = false) {
        let holding = HoldingDirectory(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("ShelfTitleClickTests-\(UUID().uuidString)", isDirectory: true)
        )
        store = ItemStore(holding: holding)
        hostView = ShelfHostView(
            store: store,
            themeStore: ThemeStore(),
            ledger: ProvenanceLedger(holding: holding),
            arrivals: RecentArrivals(),
            smartNames: SmartNameStore(),
            routeSuggestions: RouteSuggestionStore()
        )
        panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 160))
        nameRect = RowMetrics.shelfTitleFrame(name: title.name, cardWidth: 240, top: 0)
        hostView.interaction.shelfTitle = title
        hostView.setFreeMode(isFloating)
        hostView.onDismissEmptyFree = { [unowned self] in self.dismissals += 1 }
        hostView.onRenameShelfRequested = { [unowned self] in self.renames += 1 }
        hostView.onTripleClick = { [unowned self] in self.putAways += 1 }
        hostView.onRenameShelf = { [unowned self] in self.newNames.append($0) }
        let dropView = ShelfDropView(frame: panel.contentView!.bounds)
        dropView.addSubview(hostView)
        hostView.frame = dropView.bounds
        dropView.onUnclaimedPress = { [hostView] in hostView.unclaimedPressBegan($0) }
        panel.contentView = dropView
        // Mouse events only route to a window that is ordered in; far off-screen so
        // nothing appears on the display running the tests.
        panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
    }

    /// `point` runs from the card's top-left corner.
    func press(at point: NSPoint, clickCount: Int = 1) {
        send(.leftMouseDown, at: point, clickCount: clickCount)
        send(.leftMouseUp, at: point, clickCount: clickCount)
    }

    func send(_ type: NSEvent.EventType, at point: NSPoint, clickCount: Int = 1) {
        panel.sendEvent(NSEvent.mouseEvent(
            with: type,
            location: NSPoint(x: point.x, y: panel.frame.height - point.y),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 1
        )!)
    }

    func beginRename() throws -> NSTextField {
        XCTAssertTrue(hostView.beginShelfRename())
        return try XCTUnwrap(renameField)
    }

    var renameField: NSTextField? { hostView.subviews.compactMap { $0 as? NSTextField }.first }

    func hitView(at point: NSPoint) -> NSView? {
        panel.contentView?.hitTest(NSPoint(x: point.x, y: panel.frame.height - point.y))
    }

    func openedFromPile() { hostView.shelfChangedUnderClick(renamesOnDoubleClick: true) }

    func switchedByButton() { hostView.shelfChangedUnderClick(renamesOnDoubleClick: false) }

    func close() {
        try? FileManager.default.removeItem(at: store.holding.root)
        panel.close()
    }
}
