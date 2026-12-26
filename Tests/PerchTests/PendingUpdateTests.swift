import XCTest
@testable import Perch

final class PendingUpdateTests: XCTestCase {
    func testNewerFoundVersionIsOffered() {
        XCTAssertEqual(Updater.pendingUpdate(found: "1.10.0", running: "1.9.1")?.description, "1.10.0")
    }

    func testInstalledOrOlderVersionIsNotOffered() {
        XCTAssertNil(Updater.pendingUpdate(found: "1.10.0", running: "1.10.0"))
        XCTAssertNil(Updater.pendingUpdate(found: "1.9.1", running: "1.10.0"))
    }

    func testABetaIsOfferedOnlyToPeopleWhoWantThem() {
        XCTAssertEqual(
            Updater.pendingUpdate(found: "1.10.0-beta.2", running: "1.10.0-beta.1", takesBetas: true)?.description,
            "1.10.0-beta.2"
        )
        XCTAssertNil(Updater.pendingUpdate(found: "1.10.0-beta.2", running: "1.9.1", takesBetas: false))
        XCTAssertEqual(
            Updater.pendingUpdate(found: "1.10.0", running: "1.10.0-beta.2", takesBetas: false)?.description,
            "1.10.0"
        )
    }

    func testBetasAreOffUntilSomeoneAsksForThem() throws {
        let suite = "PendingUpdateTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(Updater.allowedChannels(in: defaults), [])
        defaults.set(true, forKey: PerchSettings.takesBetaUpdates)
        XCTAssertEqual(Updater.allowedChannels(in: defaults), ["beta"])
    }

    func testMissingOrUnparseableVersionsOfferNothing() {
        XCTAssertNil(Updater.pendingUpdate(found: nil, running: "1.9.1"))
        XCTAssertNil(Updater.pendingUpdate(found: "1.10.0", running: "Development"))
    }
}
