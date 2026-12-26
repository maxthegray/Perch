import Foundation
import XCTest
@testable import Perch

final class WhatsNewExperienceTests: XCTestCase {
    // MARK: - Ordering versions

    func testVersionsCompareByNumberNotByText() {
        // The string comparison every version scheme gets wrong exactly once.
        XCTAssertTrue(SemanticVersion("1.10.0")! > SemanticVersion("1.9.0")!)
        XCTAssertTrue(SemanticVersion("2.0.0")! > SemanticVersion("1.99.99")!)
        XCTAssertEqual(SemanticVersion("1.0.0"), SemanticVersion("1.0.0"))
    }

    func testSomethingThatIsNotAVersionIsRefused() {
        // An unbundled build reports "Development"; guessing a version from it would show
        // or hide notes at random.
        XCTAssertNil(SemanticVersion("Development"))
        XCTAssertNil(SemanticVersion("1.0"))
        XCTAssertNil(SemanticVersion(""))
        XCTAssertNil(SemanticVersion("1.0.0-beta"))
        XCTAssertNil(SemanticVersion("1.0.0-beta.0"))
        XCTAssertNil(SemanticVersion("1.0.0-beta.x"))
        XCTAssertNil(SemanticVersion("1.0.0-rc.1"))
        XCTAssertNil(SemanticVersion("1.0-beta.1"))
    }

    func testABetaComesBeforeTheVersionItLeadsTo() {
        let versions = ["1.12.6", "1.13.0-beta.1", "1.13.0-beta.2", "1.13.0", "1.13.1-beta.1"]
        XCTAssertEqual(versions.reversed().compactMap(SemanticVersion.init).sorted().map(\.description), versions)
    }

    /// The notes for a version are shown once, when it is finished.
    func testABetaSavesTheNotesForTheFinishedVersion() {
        let notes = [note("1.13.0", announces: true)]
        XCTAssertEqual(
            WhatsNewExperience.decide(
                currentVersion: SemanticVersion("1.13.0-beta.1")!,
                lastSeenVersion: SemanticVersion("1.12.6")!, notes: notes
            ),
            .none
        )
        XCTAssertEqual(
            WhatsNewExperience.decide(
                currentVersion: SemanticVersion("1.13.0")!,
                lastSeenVersion: SemanticVersion("1.13.0-beta.1")!, notes: notes
            ),
            .show(notes)
        )
    }

    func testABetaNoteIsOnlyForPeopleOnABeta() {
        let beta = note("1.13.0-beta.1", announces: true)
        func shown(on version: String) -> WhatsNewExperience.Decision {
            WhatsNewExperience.decide(
                currentVersion: SemanticVersion(version)!,
                lastSeenVersion: SemanticVersion("1.12.7")!, notes: [beta]
            )
        }
        XCTAssertEqual(shown(on: "1.13.0-beta.1"), .show([beta]))
        XCTAssertEqual(shown(on: "1.13.0-beta.2"), .show([beta]), "someone who joined late")
        XCTAssertEqual(shown(on: "1.13.0"), .none)
    }

    // MARK: - Deciding what to show

    func testAnUpdateShowsTheNotesForTheVersionItLandedOn() {
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.1.0")!,
            lastSeenVersion: SemanticVersion("1.0.0")!,
            notes: [note("1.1.0", announces: true), note("1.0.0")]
        )
        XCTAssertEqual(decision, .show([note("1.1.0", announces: true)]))
    }

    func testSkippingReleasesShowsEverythingThatWasMissed() {
        // Someone who updates once a month should still learn what arrived in between.
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.3.0")!,
            lastSeenVersion: SemanticVersion("1.0.0")!,
            notes: [note("1.3.0", announces: true), note("1.2.0", announces: true),
                    note("1.1.0", announces: true), note("1.0.0")]
        )
        XCTAssertEqual(decision, .show([note("1.3.0", announces: true),
                                       note("1.2.0", announces: true),
                                       note("1.1.0", announces: true)]))
    }

    func testNotesNewerThanTheRunningVersionAreNotLeaked() {
        // The bundle can legitimately carry an entry for a version this build is not, if
        // notes are written before the release is cut.
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.1.0")!,
            lastSeenVersion: SemanticVersion("1.0.0")!,
            notes: [note("1.2.0", announces: true), note("1.1.0", announces: true)]
        )
        XCTAssertEqual(decision, .show([note("1.1.0", announces: true)]))
    }

    func testRelaunchingTheSameVersionSaysNothing() {
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.1.0")!,
            lastSeenVersion: SemanticVersion("1.1.0")!,
            notes: [note("1.1.0", announces: true)]
        )
        XCTAssertEqual(decision, .none)
    }

    func testDowngradingSaysNothing() {
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.0.0")!,
            lastSeenVersion: SemanticVersion("1.1.0")!,
            notes: [note("1.1.0", announces: true), note("1.0.0")]
        )
        XCTAssertEqual(decision, .none)
    }

    func testAnInstallThatPredatesTheWindowHearsOnlyAboutTheVersionItIsOn() {
        // No stamp means no way to know what it has already seen. Showing the whole
        // history to a long-time user would be a wall of things they lived through.
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.1.0")!,
            lastSeenVersion: nil,
            notes: [note("1.1.0", announces: true), note("1.0.0")]
        )
        XCTAssertEqual(decision, .show([note("1.1.0", announces: true)]))
    }

    func testAReleaseWithNoNotesShowsNothing() {
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.1.0")!,
            lastSeenVersion: SemanticVersion("1.0.0")!,
            notes: [note("1.0.0")]
        )
        XCTAssertEqual(decision, .none)
    }

    // MARK: - Staying quiet

    func testAnOrdinaryReleaseOpensNoWindowAtAll() {
        // The default. A fix does not earn an interruption; its notes still ship in the
        // appcast and on the release page for anyone who goes looking.
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.1.1")!,
            lastSeenVersion: SemanticVersion("1.1.0")!,
            notes: [note("1.1.1"), note("1.1.0")]
        )
        XCTAssertEqual(decision, .none)
    }

    func testCatchingUpSkipsTheQuietReleasesAndKeepsTheNotableOne() {
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.3.0")!,
            lastSeenVersion: SemanticVersion("1.0.0")!,
            notes: [note("1.3.0"), note("1.2.0", announces: true), note("1.1.0")]
        )
        XCTAssertEqual(decision, .show([note("1.2.0", announces: true)]))
    }

    func testAFreshStampedInstallOnAQuietReleaseSaysNothing() {
        // No last-seen stamp and the version it landed on is an ordinary release.
        let decision = WhatsNewExperience.decide(
            currentVersion: SemanticVersion("1.1.1")!,
            lastSeenVersion: nil,
            notes: [note("1.1.1"), note("1.1.0", announces: true)]
        )
        XCTAssertEqual(decision, .none)
    }

    // MARK: - The bundled file

    func testTheShippedNotesParseAndAreOrderedNewestFirst() {
        // Guards the file every release edits by hand.
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // PerchTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repository root
            .appendingPathComponent("Resources/ReleaseNotes.json")
        let data = try? Data(contentsOf: url)
        XCTAssertNotNil(data, "Resources/ReleaseNotes.json should exist")
        guard let data else { return }

        let notes = try? ReleaseNotes.decode(data)
        XCTAssertNotNil(notes, "Resources/ReleaseNotes.json should decode")
        guard let notes else { return }

        XCTAssertFalse(notes.isEmpty)
        XCTAssertEqual(notes, notes.sorted { $0.version > $1.version })
        for note in notes {
            XCTAssertFalse(
                note.highlights.isEmpty,
                "\(note.version) should say at least one thing"
            )
        }
    }

    private func note(
        _ version: String,
        announces: Bool? = nil
    ) -> ReleaseNote {
        ReleaseNote(
            version: SemanticVersion(version)!,
            headline: nil,
            highlights: [
                ReleaseHighlight(symbol: "star", title: "Something", detail: "Happened.")
            ],
            showsWhatsNew: announces
        )
    }
}
