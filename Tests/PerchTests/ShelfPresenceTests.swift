import XCTest
@testable import Perch

final class ShelfPresenceTests: XCTestCase {
    func testEveryChoiceIsRecognizedFromItsOwnSwitches() {
        for choice in ShelfPresence.allCases {
            XCTAssertEqual(ShelfPresence(choice.switches), choice)
        }
    }

    func testEachChoiceShowsLessThanTheOneBefore() {
        let often = ShelfPresence.often.switches
        let sometimes = ShelfPresence.sometimes.switches
        let onlyWhenUsed = ShelfPresence.onlyWhenUsed.switches

        XCTAssertTrue(often.opensOnTouch && often.remindsOnLongDrags)
        XCTAssertTrue(sometimes.opensOnRest)
        XCTAssertFalse(sometimes.opensOnTouch || sometimes.remindsOnLongDrags)
        XCTAssertFalse(onlyWhenUsed.opensOnTouch || onlyWhenUsed.opensOnRest || onlyWhenUsed.remindsOnLongDrags)
    }

    func testAMixNoChoiceMakesIsCustom() {
        XCTAssertNil(ShelfPresence(.init(opensOnTouch: true, opensOnRest: true, remindsOnLongDrags: false)))
        XCTAssertNil(ShelfPresence(.init(opensOnTouch: false, opensOnRest: false, remindsOnLongDrags: true)))
    }

    func testRestingMakesNoDifferenceWhenTouchingIsEnough() {
        XCTAssertEqual(
            ShelfPresence(.init(opensOnTouch: true, opensOnRest: false, remindsOnLongDrags: true)), .often
        )
    }

    func testRestingAtTheEdgeOpensTheShelfOnlyWhileThatIsOn() {
        let long = HoverRevealPolicy.restRevealDelay
        XCTAssertTrue(HoverRevealPolicy.restReveals(after: long, isOn: true))
        XCTAssertFalse(HoverRevealPolicy.restReveals(after: long / 2, isOn: true))
        XCTAssertFalse(HoverRevealPolicy.restReveals(after: long * 10, isOn: false))
    }

    func testTheCheatSheetLeavesOutRestingWhenItDoesNothing() {
        func gestures(touch: Bool, rest: Bool) -> [String] {
            GestureShortcuts.rows(
                showsGrabHandle: false, copiesByDefault: false, revealOnHover: touch, revealOnRest: rest,
                shakeToSummon: false, shelvesOnEdgeTouch: true, tripleClickHides: true
            ).map(\.gesture)
        }
        XCTAssertTrue(gestures(touch: false, rest: true).contains("Rest at edge 1.5s"))
        XCTAssertFalse(gestures(touch: false, rest: false).contains("Rest at edge 1.5s"))
        XCTAssertTrue(gestures(touch: false, rest: false).contains("At edge"))
        XCTAssertFalse(gestures(touch: true, rest: true).contains("Rest at edge 1.5s"))
    }
}

final class ShelfHotKeyTests: XCTestCase {
    private let suite = "ShelfHotKeyTests"
    private lazy var defaults = UserDefaults(suiteName: suite)!

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testStartsWithADefaultThatIsNotTheClipboards() {
        XCTAssertEqual(ShelfHotKey.stored(in: defaults), .shelfDefault)
        XCTAssertNotEqual(KeyCombo.shelfDefault, .clipboardDefault)
    }

    func testRemembersAnotherShortcutAndBeingTurnedOff() throws {
        let combo = try XCTUnwrap(KeyCombo(keyCode: 1, modifiers: [.control, .command], key: "s"))
        ShelfHotKey.store(combo, in: defaults)
        XCTAssertEqual(ShelfHotKey.stored(in: defaults), combo)
        XCTAssertEqual(KeyCombo.load(from: defaults), .clipboardDefault, "the clipboard keeps its own")

        ShelfHotKey.store(nil, in: defaults)
        XCTAssertNil(ShelfHotKey.stored(in: defaults))
    }
}
