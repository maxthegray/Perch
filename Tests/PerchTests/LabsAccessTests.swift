import XCTest
@testable import Perch

final class LabsAccessTests: XCTestCase {
    func testLockTurnsEveryFeatureOffAndHidesLabs() {
        let defaults = UserDefaults.standard
        let keys = LabsAccess.featureKeys + [PerchSettings.labsUnlocked, PerchSettings.showsSmartPerch]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        for key in keys { defaults.set(true, forKey: key) }

        LabsAccess.lock()

        XCTAssertFalse(LabsAccess.isUnlocked)
        XCTAssertFalse(defaults.bool(forKey: PerchSettings.showsSmartPerch))
        XCTAssertEqual(Updater.allowedChannels(), [], "regular Perch gets regular updates")
        for key in LabsAccess.featureKeys {
            XCTAssertFalse(defaults.bool(forKey: key), key)
        }
    }

    func testFiveClicksOpenLabsAndTenBringUpSmartPerchToo() {
        XCTAssertNil(LabsAccess.Door(clicks: 4))
        XCTAssertEqual(LabsAccess.Door(clicks: 5), .labs)
        XCTAssertEqual(LabsAccess.Door(clicks: 9), .labs)
        XCTAssertEqual(LabsAccess.Door(clicks: 10), .smartPerch)
        XCTAssertEqual(LabsAccess.Door(clicks: 14), .smartPerch)
    }

    func testOnlyTheTenClickDoorShowsSmartPerch() throws {
        let suite = "LabsAccessTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        LabsAccess.open(.labs, in: defaults)
        XCTAssertTrue(defaults.bool(forKey: PerchSettings.labsUnlocked))
        XCTAssertFalse(defaults.bool(forKey: PerchSettings.showsSmartPerch))

        LabsAccess.open(.smartPerch, in: defaults)
        XCTAssertTrue(defaults.bool(forKey: PerchSettings.showsSmartPerch))
        XCTAssertFalse(defaults.bool(forKey: PerchSettings.smartPerchEnabled))
    }
}
