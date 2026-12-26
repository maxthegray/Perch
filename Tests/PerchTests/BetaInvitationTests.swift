import AppKit
import XCTest
@testable import Perch

@MainActor
final class BetaInvitationTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suite = "BetaInvitationTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testPeopleAreAskedOnceAndNotOnTheirVeryFirstLaunch() {
        XCTAssertFalse(BetaInvitation.isDue(on: .welcome, defaults: defaults))
        XCTAssertTrue(BetaInvitation.isDue(on: .none, defaults: defaults))
        XCTAssertTrue(BetaInvitation.isDue(on: .adoptExistingInstall, defaults: defaults))

        BetaInvitation.answer(false, defaults: defaults)

        XCTAssertFalse(BetaInvitation.isDue(on: .none, defaults: defaults))
        XCTAssertEqual(Updater.allowedChannels(in: defaults), [])
    }

    func testABetaTesterGetsBetasAndLabsWithNothingInItSwitchedOn() {
        BetaInvitation.answer(true, defaults: defaults)

        XCTAssertEqual(Updater.allowedChannels(in: defaults), ["beta"])
        XCTAssertTrue(defaults.bool(forKey: PerchSettings.labsUnlocked))
        XCTAssertFalse(defaults.bool(forKey: PerchSettings.smartPerchEnabled))
        XCTAssertFalse(defaults.bool(forKey: PerchSettings.showsSmartPerch), "nobody should wonder what it collects")
        for key in LabsAccess.featureKeys where key != PerchSettings.takesBetaUpdates {
            XCTAssertFalse(defaults.bool(forKey: key), key)
        }
        XCTAssertFalse(BetaInvitation.isDue(on: .none, defaults: defaults))
    }

    func testSayingNoLeavesLabsHidden() {
        BetaInvitation.answer(false, defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: PerchSettings.labsUnlocked))
    }

    func testUnlockingLabsDoesNotMakeAnyoneABetaTester() {
        LabsAccess.unlock(in: defaults)
        XCTAssertTrue(defaults.bool(forKey: PerchSettings.labsUnlocked))
        XCTAssertEqual(Updater.allowedChannels(in: defaults), [])
    }

    func testSomeoneWhoAlreadyUsedTheSwitchIsNotAsked() {
        for choice in [true, false] {
            defaults.set(choice, forKey: PerchSettings.takesBetaUpdates)
            XCTAssertFalse(BetaInvitation.isDue(on: .none, defaults: defaults))
        }
    }

    func testClosingTheWindowIsANo() {
        let controller = BetaInvitationWindowController()
        var answers: [Bool] = []
        controller.onAnswer = { answers.append($0) }

        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))

        XCTAssertEqual(answers, [false])
    }
}
