import AppKit
import XCTest
@testable import Perch

/// Clicking the shelf's name opens the list of shelves; double-clicking renames.
@MainActor
final class ShelfTitleClickTests: XCTestCase {
    func testClickingTheNormalShelfsNameOpensTheMenuAtOnce() throws {
        let card = Card(title: ShelfTitle(name: "Normal Shelf", canRename: false))
        defer { card.close() }

        card.press(at: card.nameCenter)

        XCTAssertEqual(card.menusOpened, 1)
        XCTAssertEqual(card.renames, 0)
    }

    func testClickingASavedShelfsNameOpensTheMenuOnceNoSecondClickComes() throws {
        let card = Card(title: ShelfTitle(name: "Taxes", canRename: true))
        defer { card.close() }

        card.press(at: card.nameCenter)
        XCTAssertEqual(card.menusOpened, 0)
        card.wait()

        XCTAssertEqual(card.menusOpened, 1)
        XCTAssertEqual(card.renames, 0)
    }

    func testDoubleClickingASavedShelfsNameRenamesWithoutTheMenu() throws {
        let card = Card(title: ShelfTitle(name: "Taxes", canRename: true))
        defer { card.close() }

        card.press(at: card.nameCenter)
        card.press(at: card.nameCenter, clickCount: 2)
        card.wait()

        XCTAssertEqual(card.menusOpened, 0)
        XCTAssertEqual(card.renames, 1)
    }

    func testTheArrowOpensTheMenuAtOnce() throws {
        let card = Card(title: ShelfTitle(name: "Taxes", canRename: true))
        defer { card.close() }

        card.press(at: NSPoint(x: card.nameRect.maxX - 8, y: card.nameRect.midY))

        XCTAssertEqual(card.menusOpened, 1)
    }

    func testClicksOnTheNameNeverCountTowardPuttingTheShelfAway() throws {
        let card = Card(title: ShelfTitle(name: "Normal Shelf", canRename: false))
        defer { card.close() }

        for count in 1...3 { card.press(at: card.nameCenter, clickCount: count) }

        XCTAssertEqual(card.putAways, 0)
    }

    func testClickingAnywhereElseOnTheCardFinishesARename() throws {
        let spots = [
            NSPoint(x: 4, y: 10), NSPoint(x: 236, y: 10), NSPoint(x: 120, y: 90),
            NSPoint(x: 4, y: 156), NSPoint(x: 236, y: 156)
        ]
        for spot in spots {
            let card = Card(title: ShelfTitle(name: "Taxes", canRename: true))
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
        let card = Card(title: ShelfTitle(name: "Taxes", canRename: true), isFloating: true)
        defer { card.close() }
        _ = try card.beginRename()

        card.press(at: NSPoint(x: 120, y: 90))
        XCTAssertEqual(card.dismissals, 0)

        card.press(at: NSPoint(x: 120, y: 90))
        XCTAssertEqual(card.dismissals, 1)
    }

    func testClickingInsideTheFieldKeepsRenaming() throws {
        let card = Card(title: ShelfTitle(name: "Taxes", canRename: true))
        defer { card.close() }
        let field = try card.beginRename()

        XCTAssertTrue(card.hitView(at: card.nameCenter)?.isDescendant(of: field) == true)
        XCTAssertNotNil(field.superview)
        XCTAssertTrue(card.newNames.isEmpty)
    }

    func testTheRestOfTheCardDoesNotOpenTheMenu() throws {
        for title in [nil, ShelfTitle(name: "Normal Shelf", canRename: false)] {
            let card = Card(title: title)
            defer { card.close() }

            card.press(at: title == nil ? card.nameCenter : NSPoint(x: 4, y: card.nameRect.midY))
            card.press(at: NSPoint(x: 120, y: 90))
            card.wait()

            XCTAssertEqual(card.menusOpened, 0)
        }
    }
}

@MainActor
private final class Card {
    private let hostView: ShelfHostView
    private let panel: ShelfPanel
    let nameRect: NSRect
    private(set) var menusOpened = 0
    private(set) var renames = 0
    private(set) var putAways = 0
    private(set) var newNames: [String] = []
    private(set) var dismissals = 0

    var nameCenter: NSPoint { NSPoint(x: nameRect.midX - 6, y: nameRect.midY) }

    init(title: ShelfTitle?, isFloating: Bool = false) {
        let holding = HoldingDirectory(
            root: FileManager.default.temporaryDirectory
                .appendingPathComponent("ShelfTitleClickTests-\(UUID().uuidString)", isDirectory: true)
        )
        hostView = ShelfHostView(
            store: ItemStore(holding: holding),
            themeStore: ThemeStore(),
            ledger: ProvenanceLedger(holding: holding),
            arrivals: RecentArrivals(),
            smartNames: SmartNameStore(),
            routeSuggestions: RouteSuggestionStore()
        )
        panel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: 240, height: 160))
        nameRect = RowMetrics.shelfTitleRect(name: title?.name ?? "Normal Shelf", cardWidth: 240, top: 0)
        hostView.interaction.shelfTitle = title
        hostView.setFreeMode(isFloating)
        hostView.onDismissEmptyFree = { [unowned self] in self.dismissals += 1 }
        hostView.makeShelfSwitcherMenu = { NSMenu() }
        hostView.presentMenu = { [unowned self] _, _ in self.menusOpened += 1 }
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
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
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
    }

    func beginRename() throws -> NSTextField {
        XCTAssertTrue(hostView.beginShelfRename())
        return try XCTUnwrap(hostView.subviews.compactMap { $0 as? NSTextField }.first)
    }

    func hitView(at point: NSPoint) -> NSView? {
        panel.contentView?.hitTest(NSPoint(x: point.x, y: panel.frame.height - point.y))
    }

    func wait() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    }

    func close() {
        panel.close()
    }
}
