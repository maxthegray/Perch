import AppKit
import Combine
import XCTest
@testable import Perch

@MainActor
final class SavedShelvesTests: XCTestCase {
    // MARK: New shelf and switch

    func testANewShelfPutsTheOldOneAwayAndItComesBackInOrder() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let items = try ["c.pdf", "b.pdf", "a.pdf"].map { try fixture.addItem($0) }
        let order = Array(items.map(\.id).reversed())

        fixture.shelves.newShelf()
        XCTAssertTrue(fixture.store.items.isEmpty)
        XCTAssertNil(fixture.shelves.openShelf)
        let saved = try XCTUnwrap(fixture.library.shelves().first)

        let extra = try fixture.addItem("extra.pdf")
        fixture.shelves.open(saved.id)
        XCTAssertEqual(fixture.store.items.map(\.id), order)
        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)
        for item in fixture.store.items {
            XCTAssertEqual(try Data(contentsOf: item.backingFileURLs()[0]), Data("payload".utf8))
        }

        let added = try fixture.addItem("later.pdf")
        fixture.shelves.open(nil)
        XCTAssertEqual(fixture.store.items.map(\.id), [extra.id])
        fixture.shelves.open(saved.id)
        XCTAssertEqual(fixture.store.items.map(\.id), [added.id] + order)
    }

    // MARK: Copied files

    func testACopiedFileStillPastesAfterItsShelfIsPutAway() throws {
        for keepsHistory in [false, true] {
            let fixture = try SavedShelvesFixture()
            defer { fixture.remove() }
            let clipboard = try CopiedFiles(fixture, keepsHistory: keepsHistory)
            defer { clipboard.remove() }
            let items = try [fixture.addItem("My essay é.pdf"), fixture.addItem("b.pdf")]
            clipboard.coordinator.copy(items)

            fixture.shelves.newShelf()

            XCTAssertEqual(clipboard.urls.map(\.lastPathComponent), ["My essay é.pdf", "b.pdf"])
            for url in clipboard.urls {
                XCTAssertEqual(try? Data(contentsOf: url), Data("payload".utf8), "history on: \(keepsHistory)")
            }
        }
    }

    func testACopiedFileStillPastesWhenAReturnMovesItToMain() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let clipboard = try CopiedFiles(fixture, keepsHistory: false)
        defer { clipboard.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        clipboard.coordinator.copy(fixture.store.items)

        fixture.shelves.returnAllItems()

        XCTAssertEqual(fixture.library.shelves(), [])
        XCTAssertEqual(clipboard.urls.count, 1)
        XCTAssertEqual(try Data(contentsOf: clipboard.urls[0]), Data("payload".utf8))
    }

    /// Something copied since then, in any app, is not Perch's to touch.
    func testANewShelfLeavesOtherCopiesAlone() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let clipboard = try CopiedFiles(fixture, keepsHistory: false)
        defer { clipboard.remove() }
        let item = try fixture.addItem("a.pdf")
        clipboard.coordinator.copy([item])
        clipboard.pasteboard.clearContents()
        clipboard.pasteboard.setString("newer", forType: .string)
        let changeCount = clipboard.pasteboard.changeCount

        fixture.shelves.newShelf()

        XCTAssertEqual(clipboard.pasteboard.changeCount, changeCount)
        XCTAssertEqual(clipboard.pasteboard.string(forType: .string), "newer")
    }

    func testAShelfThatCouldNotBePutAwayLeavesTheCopyAlone() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let clipboard = try CopiedFiles(fixture, keepsHistory: false)
        defer { clipboard.remove() }
        clipboard.coordinator.copy([try fixture.addItem("a.pdf")])
        fixture.shelves.moveItem = { _, _ in throw CocoaError(.fileWriteNoPermission) }

        fixture.shelves.newShelf()

        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(clipboard.urls.first)), Data("payload".utf8))
    }

    func testAPutAwayShelfIsNamedAfterItsFirstItem() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("Resume.pdf")
        try fixture.addItem("Essay.final.pdf")
        fixture.shelves.newShelf()
        try fixture.addItem("Essay.final.pdf")
        fixture.shelves.newShelf()

        XCTAssertEqual(Set(fixture.library.shelves().map(\.name)), ["Essay.final", "Essay.final 2"])
    }

    func testAShelfNameStaysShortAndIsNeverBlank() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        XCTAssertEqual(fixture.library.name(for: "  First line \nsecond"), "First line")
        XCTAssertEqual(fixture.library.name(for: String(repeating: "word ", count: 30)), "word word word word word word word word")
        XCTAssertEqual(fixture.library.name(for: " \n "), "Shelf")
        XCTAssertEqual(fixture.library.name(for: nil), "Shelf")
    }

    /// An empty list in between would hide the card.
    func testSwitchingPublishesTheNewItemsOnce() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        try fixture.addItem("b.pdf")
        let saved = try XCTUnwrap(fixture.library.shelves().first)

        var counts: [Int] = []
        let observer = fixture.store.$items.dropFirst().sink { counts.append($0.count) }
        defer { observer.cancel() }
        fixture.shelves.open(saved.id)

        XCTAssertEqual(counts, [1])
    }

    func testANewShelfPublishesTheEmptyListOnceAndStaysUp() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        try fixture.addItem("b.pdf")
        var counts: [Int] = []
        let observer = fixture.store.$items.dropFirst().sink { counts.append($0.count) }
        defer { observer.cancel() }
        var staysUp: [Bool] = []
        fixture.shelves.didSwitch = { staysUp.append($0) }

        fixture.shelves.newShelf()

        XCTAssertEqual(counts, [0])
        XCTAssertEqual(staysUp, [true])
    }

    func testANewShelfOnAnEmptyMainDoesNothing() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }

        fixture.shelves.newShelf()

        XCTAssertTrue(fixture.library.shelves().isEmpty)
    }

    /// Main may be holding something while another shelf is open.
    func testANewShelfFromAnotherOneLeavesThatAloneAndPutsMainAway() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let kept = try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let first = try XCTUnwrap(fixture.library.shelves().first)
        let loose = try fixture.addItem("loose.pdf")
        fixture.shelves.open(first.id)

        fixture.shelves.newShelf()

        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertTrue(fixture.store.items.isEmpty)
        let shelves = fixture.library.shelves()
        XCTAssertEqual(shelves.map(\.name), ["loose", "a"])
        XCTAssertEqual(
            shelves.map { ItemStore.items(in: fixture.library.holding(for: $0.id)).map(\.id) },
            [[loose.id], [kept.id]]
        )

        fixture.shelves.open(first.id)
        fixture.shelves.newShelf()
        XCTAssertEqual(fixture.library.shelves().count, 2, "nothing was on Main to put away")
        XCTAssertNil(fixture.shelves.openShelf)
    }

    func testAShelfThatCannotBeMadeLeavesMainOpenAndSaysSo() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        try Data().write(to: fixture.holding.shelvesDir)

        fixture.shelves.newShelf()

        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertEqual(fixture.store.items.map(\.id), [item.id])
        XCTAssertEqual(fixture.problems, ["Couldn’t start a new shelf"])
    }

    /// An alert stops Perch until it is answered.
    func testAFailureIsReportedOnlyOnceTheShelfHasSettled() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.moveItem = { _, _ in throw CocoaError(.fileWriteNoPermission) }
        var problemsAtSwitch: [Int] = []
        fixture.shelves.didSwitch = { _ in problemsAtSwitch.append(fixture.problems.count) }

        fixture.shelves.newShelf()

        XCTAssertEqual(problemsAtSwitch, [0])
        XCTAssertEqual(fixture.problems, ["Couldn’t start a new shelf"])
    }

    // MARK: An empty main shelf

    /// Max: "you should never have a saved empty tab".
    func testAnEmptyMainIsNotAShelfToGoBackTo() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("Apps")
        fixture.shelves.newShelf()
        XCTAssertEqual(fixture.shelves.pile().map(\.name), ["", "Apps"], "where you are always counts")
        let apps = try XCTUnwrap(fixture.library.shelves().first)

        fixture.shelves.open(apps.id)
        XCTAssertEqual(fixture.shelves.pile().map(\.name), ["Apps"])
        XCTAssertEqual(fixture.title?.name, "Apps")
        XCTAssertEqual(fixture.title?.button(isEmpty: false), .newShelf)
        XCTAssertEqual(fixture.shelves.menuState()?.rows.map(\.title), ["Apps (1)"])

        fixture.shelves.newShelf()
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertTrue(fixture.store.items.isEmpty)
        XCTAssertEqual(fixture.library.shelves(), [apps])
    }

    /// Max: "swiping left all the way should create the default shelf again".
    func testSwipingPastTheLastShelfBringsBackAnEmptyMain() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        for name in ["a.pdf", "b.pdf"] {
            try fixture.addItem(name)
            fixture.shelves.newShelf()
        }
        fixture.shelves.open(fixture.library.shelves()[0].id)
        func swipe(_ step: Int) { fixture.shelves.open(fixture.shelves.pile().shelfID(swiping: step)) }

        var visited: [String] = []
        for _ in 0..<4 { swipe(1); visited.append(fixture.shelves.openShelf?.name ?? "default") }

        XCTAssertEqual(visited, ["a", "default", "b", "a"])
        swipe(1)
        XCTAssertTrue(fixture.store.items.isEmpty)
        XCTAssertEqual(fixture.library.shelves().map(\.name), ["b", "a"], "swiping never saves an empty shelf")
        let dropped = try fixture.addItem("new.pdf")
        swipe(1)
        XCTAssertEqual(fixture.shelves.pile().map(\.name), ["", "b", "a"])
        swipe(-1)
        XCTAssertEqual(fixture.store.items.map(\.id), [dropped.id])
    }

    func testAMainWithSomethingOnItStaysInThePile() throws {
        let (fixture, _) = try openSavedShelf("a.pdf")
        defer { fixture.remove() }
        XCTAssertEqual(fixture.shelves.pile().map(\.name), ["", "a"])
        XCTAssertEqual(fixture.title?.button(isEmpty: false), .main)
        XCTAssertEqual(fixture.shelves.menuState()?.rows.map(\.title), ["Default (1)", "a (1)"])
    }

    func testAFailedDragOutPutsMainBackIntoThePile() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("Apps")
        fixture.shelves.newShelf()
        let dragged = try fixture.addItem("dragged.pdf")
        fixture.store.retire(dragged)
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        XCTAssertEqual(fixture.title?.button(isEmpty: false), .newShelf)

        fixture.store.unretire(dragged)
        XCTAssertEqual(fixture.title?.button(isEmpty: false), .main)
        XCTAssertEqual(fixture.shelves.pile().map(\.itemCount), [1, 1])
    }

    /// Without New Shelf, Main is the only way off a saved shelf.
    func testWithTheFeatureOffAnEmptyMainCanStillBeReached() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("Apps")
        fixture.shelves.newShelf()
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)

        fixture.isEnabled = false
        fixture.shelves.settingsDidChange()
        XCTAssertEqual(fixture.title?.button(isEmpty: false), .main)
        XCTAssertEqual(fixture.shelves.pile().map(\.name), ["", "Apps"])
        XCTAssertEqual(fixture.shelves.menuState()?.rows.count, 2)
    }

    // MARK: Emptied shelves

    func testAnEmptiedShelfGoesAwayAndMainOpens() async throws {
        let (fixture, saved) = try openSavedShelf("a.pdf", "b.pdf")
        defer { fixture.remove() }

        fixture.store.remove(fixture.store.items[0])
        try await fixture.settle()
        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)

        fixture.store.remove(fixture.store.items)
        try await fixture.settle()
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertEqual(fixture.store.items.map(\.metadata.title), ["main.pdf"])
        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.library.holding(for: saved.id).root.path))
        XCTAssertEqual(fixture.deletePrompts.count, 0)
    }

    /// A conversion takes its source off the shelf before the result arrives.
    func testAnEmptiedShelfStaysWhilePerchIsBusy() async throws {
        let (fixture, saved) = try openSavedShelf("a.pdf")
        defer { fixture.remove() }
        fixture.isBusy = true
        fixture.store.remove(fixture.store.items)
        try await fixture.settle()
        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)

        try fixture.addItem("converted.pdf")
        fixture.isBusy = false
        try await fixture.settle()
        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)

        fixture.isBusy = true
        fixture.store.remove(fixture.store.items)
        try await fixture.settle()
        fixture.isBusy = false
        try await fixture.settle()
        XCTAssertNil(fixture.shelves.openShelf)
    }

    func testAShelfWithItemsPerchCannotReadIsNotAnEmptiedOne() async throws {
        let (fixture, saved) = try openSavedShelf("a.pdf", "damaged.pdf")
        defer { fixture.remove() }
        let damaged = fixture.store.items[0]
        fixture.shelves.open(nil)
        try Data("{".utf8).write(to: damaged.directoryURL.appendingPathComponent("meta.json"))
        fixture.shelves.open(saved.id)
        fixture.store.remove(fixture.store.items)
        try await fixture.settle()

        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)
        XCTAssertEqual(try fixture.relaunch().shelves.openShelf?.id, saved.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: damaged.backingFileURLs()[0].path))
    }

    func testAnEmptyMainIsNotRemoved() async throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.store.remove(item)
        try await fixture.settle()

        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.holding.indexFile.path))
    }

    func testAShelfLeftEmptyIsGoneAfterALaunch() throws {
        let (fixture, _) = try openSavedShelf("a.pdf")
        defer { fixture.remove() }
        fixture.store.remove(fixture.store.items)

        let relaunched = try fixture.relaunch()
        XCTAssertNil(relaunched.shelves.openShelf)
        XCTAssertTrue(relaunched.library.shelves().isEmpty)
        XCTAssertEqual(relaunched.store.items.map(\.metadata.title), ["main.pdf"])
    }

    func testAFailedDragOutOfTheLastItemBringsItsShelfBackIntoThePile() async throws {
        let (fixture, saved) = try openSavedShelf("dragged.pdf")
        defer { fixture.remove() }
        let dragged = fixture.store.items[0]
        fixture.store.retire(dragged)
        try await fixture.settle()
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertEqual(fixture.shelves.pile().count, 1)

        var changes = 0
        fixture.shelves.pileChanged = { changes += 1 }
        fixture.store.unretire(dragged)

        XCTAssertEqual(changes, 1)
        XCTAssertEqual(fixture.shelves.pile().map(\.itemCount), [1, 1])
        fixture.shelves.open(saved.id)
        XCTAssertEqual(fixture.store.items.map(\.id), [dragged.id])
    }

    /// The card stays up for Main's items, and goes as usual when there are none.
    func testTheCardIsToldWhetherMainHasSomethingToShowOnceAShelfIsEmptied() throws {
        let (fixture, _) = try openSavedShelf("a.pdf")
        defer { fixture.remove() }
        XCTAssertTrue(fixture.shelves.showsMainOnceEmptied)

        fixture.shelves.open(nil)
        XCTAssertFalse(fixture.shelves.showsMainOnceEmptied)
        fixture.store.remove(fixture.store.items)
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        XCTAssertFalse(fixture.shelves.showsMainOnceEmptied)
    }

    /// With "main.pdf" on Main.
    private func openSavedShelf(_ names: String...) throws -> (SavedShelvesFixture, SavedShelf) {
        let fixture = try SavedShelvesFixture()
        for name in names { try fixture.addItem(name) }
        fixture.shelves.newShelf()
        try fixture.addItem("main.pdf")
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        return (fixture, saved)
    }

    func testAFailedDragOutBringsBackTheShelfThatWasDeletedMeanwhile() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("dragged.pdf")
        fixture.shelves.newShelf()
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        let dragged = try XCTUnwrap(fixture.store.items.first)
        fixture.store.retire(dragged)
        fixture.shelves.deleteOpenShelf()
        XCTAssertTrue(fixture.library.shelves().isEmpty)

        fixture.store.unretire(dragged)

        let relaunched = try fixture.relaunch()
        relaunched.shelves.open(try XCTUnwrap(relaunched.library.shelves().first).id)
        XCTAssertEqual(relaunched.store.items.map(\.id), [dragged.id])
    }

    func testMainCannotBeRenamed() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.newName = "Taxes"
        var requests = 0
        fixture.shelves.renameInPlace = { requests += 1; return true }

        fixture.shelves.renameOpenShelf()
        fixture.shelves.renameOpenShelf(to: "Taxes")

        XCTAssertEqual(requests, 0)
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertEqual(fixture.title?.name, "")
        XCTAssertEqual(fixture.store.items.map(\.id), [item.id])
        XCTAssertTrue(fixture.library.shelves().isEmpty)
    }

    // MARK: Interrupted saves

    func testAnInterruptionAtAnyPointOfASaveLosesAndDuplicatesNothing() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let ids = Set(try ["a.pdf", "b.pdf", "c.pdf"].map { try fixture.addItem($0).id })

        let shelf = try fixture.library.create(name: "Applications")
        var snapshots = [try fixture.copyOfDisk()]
        try fixture.store.moveItems(to: fixture.library.holding(for: shelf.id)) { source, destination in
            snapshots.append(try fixture.copyOfDisk())
            try FileManager.default.moveItem(at: source, to: destination)
            snapshots.append(try fixture.copyOfDisk())
        }
        snapshots.append(try fixture.copyOfDisk())
        XCTAssertEqual(snapshots.count, 8)

        for (step, root) in snapshots.enumerated() {
            let holding = HoldingDirectory(root: root)
            let store = ItemStore(holding: holding)
            try store.load()
            let library = SavedShelfLibrary(root: holding)
            library.cleanUpAtLaunch()
            let found = store.items + library.shelves().flatMap {
                ItemStore.items(in: library.holding(for: $0.id))
            }
            XCTAssertEqual(found.count, ids.count, "step \(step)")
            XCTAssertEqual(Set(found.map(\.id)), ids, "step \(step)")
            for item in found {
                XCTAssertTrue(
                    FileManager.default.fileExists(atPath: item.backingFileURLs()[0].path),
                    "step \(step)"
                )
            }
            XCTAssertEqual(library.shelves().count, step < 3 && store.items.count == 3 ? 0 : 1, "step \(step)")
        }
    }

    func testAFailedMoveLeavesEverythingWhereItWas() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let items = try ["c.pdf", "b.pdf", "a.pdf"].map { try fixture.addItem($0) }
        let order = Array(items.map(\.id).reversed())
        let blocked = order[1]
        fixture.shelves.moveItem = { source, destination in
            if source.lastPathComponent == blocked.uuidString { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.moveItem(at: source, to: destination)
        }

        fixture.shelves.newShelf()

        XCTAssertEqual(fixture.store.items.map(\.id), order)
        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertEqual(fixture.problems, ["Couldn’t start a new shelf"])
        let relaunched = ItemStore(holding: fixture.holding)
        try relaunched.load()
        XCTAssertEqual(relaunched.items.map(\.id), order)
    }

    // MARK: Relaunch

    func testTheOpenShelfIsRememberedAcrossLaunches() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)

        let relaunched = try fixture.relaunch()
        XCTAssertEqual(relaunched.shelves.openShelf?.id, saved.id)
        XCTAssertEqual(relaunched.store.items.map(\.id), [item.id])
    }

    func testAMissingRememberedShelfOpensMain() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        try FileManager.default.removeItem(at: fixture.library.holding(for: saved.id).root)

        let relaunched = try fixture.relaunch()
        XCTAssertNil(relaunched.shelves.openShelf)
        XCTAssertTrue(relaunched.store.items.isEmpty)
    }

    func testAShelfWithUnreadableDetailsIsStillListedAndOpens() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        try Data("not json".utf8).write(to: fixture.library.holding(for: saved.id).shelfFile)

        let relaunched = try fixture.relaunch()
        XCTAssertEqual(relaunched.library.shelves().map(\.name), ["Unnamed Shelf"])
        relaunched.shelves.open(saved.id)
        XCTAssertEqual(relaunched.store.items.map(\.id), [item.id])
    }

    // MARK: Dragged-out items

    /// Destinations can read a dragged file long after the drop.
    func testSwitchingKeepsTheFolderOfAnItemThatWasJustDraggedOut() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let dragged = try fixture.addItem("dragged.pdf")
        fixture.store.retire(dragged)
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        fixture.shelves.open(nil)

        XCTAssertTrue(FileManager.default.fileExists(atPath: dragged.backingFileURLs()[0].path))
    }

    func testAFailedDragOutReturnsTheItemToTheShelfItCameFrom() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let dragged = try fixture.addItem("dragged.pdf")
        let other = try fixture.addItem("other.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        let item = try XCTUnwrap(fixture.store.items.first { $0.id == dragged.id })
        fixture.store.retire(item)
        fixture.shelves.open(nil)

        fixture.store.unretire(item)

        XCTAssertTrue(fixture.store.items.isEmpty)
        fixture.shelves.open(saved.id)
        XCTAssertEqual(fixture.store.items.map(\.id), [dragged.id, other.id])
    }

    func testDeletingAShelfKeepsAJustDraggedFileUntilTheNextLaunch() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("dragged.pdf")
        let kept = try fixture.addItem("kept.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        let dragged = try XCTUnwrap(fixture.store.items.last)
        fixture.store.retire(dragged)

        fixture.shelves.deleteOpenShelf()

        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dragged.backingFileURLs()[0].path))
        let savedHolding = fixture.library.holding(for: saved.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedHolding.itemDir(kept.id).path))
        XCTAssertEqual(fixture.store.items.map(\.id), [kept.id])
        _ = try fixture.relaunch()
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedHolding.root.path))
    }

    // MARK: Late files

    func testALateFileIsAddedToItsItemOnAClosedShelfOnly() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        let item = try XCTUnwrap(fixture.store.items.first)
        XCTAssertNil(fixture.store.itemOnClosedShelf(item))

        fixture.shelves.open(nil)
        XCTAssertEqual(fixture.store.itemOnClosedShelf(item)?.id, item.id)

        fixture.shelves.open(saved.id)
        fixture.store.retire(try XCTUnwrap(fixture.store.items.first))
        fixture.shelves.open(nil)
        XCTAssertNil(fixture.store.itemOnClosedShelf(item))
    }

    // MARK: Return and delete

    func testReturningEverythingMovesWhatCannotGoBackToMain() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let origins = fixture.rootURL.appendingPathComponent("Origins", isDirectory: true)
        try FileManager.default.createDirectory(at: origins, withIntermediateDirectories: true)
        try Data("occupant".utf8).write(to: origins.appendingPathComponent("clash.pdf"))
        let linkedFile = origins.appendingPathComponent("linked.pdf")
        try Data("linked".utf8).write(to: linkedFile)
        let blocker = fixture.rootURL.appendingPathComponent("blocker")
        try Data().write(to: blocker)

        let normal = try fixture.addItem("fine.pdf", origin: origins.appendingPathComponent("fine.pdf"))
        let clash = try fixture.addItem("clash.pdf", origin: origins.appendingPathComponent("clash.pdf"))
        let linked = try fixture.addItem("linked.pdf", linkedTo: linkedFile)
        let noOrigin = try fixture.addItem("no-origin.pdf")
        let clipping = try fixture.addItem(nil)
        let stuck = try fixture.addItem("stuck.pdf", origin: blocker.appendingPathComponent("Gone/stuck.pdf"))
        fixture.shelves.newShelf()
        let waiting = try fixture.addItem("waiting.pdf")
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        var reported: [String] = []
        fixture.store.onFilesRestored = { reported = $0.map(\.lastPathComponent) }

        fixture.shelves.returnAllItems()

        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertEqual(
            fixture.store.items.map(\.id),
            [stuck.id, clipping.id, noOrigin.id, waiting.id]
        )
        XCTAssertEqual(Set(reported), ["fine.pdf", "clash-2.pdf"])
        for name in ["fine.pdf", "clash.pdf", "clash-2.pdf", "linked.pdf"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: origins.appendingPathComponent(name).path), name)
        }
        for item in fixture.store.items where !item.metadata.backingFileNames.isEmpty {
            XCTAssertTrue(FileManager.default.fileExists(atPath: item.backingFileURLs()[0].path))
        }
        for gone in [normal, clash, linked] {
            XCTAssertFalse(fixture.store.items.contains { $0.id == gone.id })
        }
    }

    func testReturningKeepsAShelfWhoseItemsCouldNotAllBeRead() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let damaged = try fixture.addItem("damaged.pdf")
        try fixture.addItem("fine.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        let damagedDir = fixture.library.holding(for: saved.id).itemDir(damaged.id)
        try Data("not json".utf8).write(to: damagedDir.appendingPathComponent("meta.json"))
        fixture.shelves.open(saved.id)

        fixture.shelves.returnAllItems()

        XCTAssertEqual(fixture.library.shelves().map(\.id), [saved.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: damagedDir.path))
        XCTAssertEqual(fixture.problems.count, 1)
    }

    func testDeletingAsksFirst() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)

        fixture.confirmsDelete = false
        fixture.shelves.deleteOpenShelf()
        XCTAssertEqual(fixture.library.shelves().map(\.id), [saved.id])
        XCTAssertEqual(fixture.store.items.count, 1)

        fixture.confirmsDelete = true
        fixture.shelves.deleteOpenShelf()
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.library.holding(for: saved.id).root.path))
        XCTAssertEqual(fixture.deletePrompts.map(\.count), [1, 1])
    }

    /// Perch keeps running behind the question, so a file can land on the shelf meanwhile.
    /// From the list, without opening it.
    func testDeletingAClosedShelfAsksFirstAndMovesItsItemsToTheOpenOne() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let origin = fixture.rootURL.appendingPathComponent("Downloads/a.pdf")
        let b = try fixture.addItem("b.pdf")
        let a = try fixture.addItem("a.pdf", origin: origin)
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        let loose = try fixture.addItem("loose.pdf")
        XCTAssertEqual(fixture.shelves.pathsHeldByClosedShelves(), [origin.path])

        fixture.isBusy = true
        fixture.shelves.delete(saved.id)
        XCTAssertEqual(fixture.deletePrompts.count, 0)
        fixture.isBusy = false

        fixture.confirmsDelete = false
        fixture.shelves.delete(saved.id)
        XCTAssertEqual(fixture.library.shelves(), [saved])

        fixture.confirmsDelete = true
        fixture.shelves.delete(saved.id)
        XCTAssertEqual(fixture.deletePrompts.map(\.name), ["a", "a"])
        XCTAssertEqual(fixture.deletePrompts.map(\.count), [2, 2])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.library.holding(for: saved.id).root.path))
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertEqual(fixture.store.items.map(\.id), [a.id, b.id, loose.id])
        XCTAssertEqual(fixture.shelves.pile().count, 1)
        XCTAssertTrue(fixture.shelves.pathsHeldByClosedShelves().isEmpty)

        fixture.shelves.delete(saved.id)
        XCTAssertEqual(fixture.deletePrompts.count, 2, "it is gone")
    }

    func testDeletingTheOpenShelfByItsIDGoesBackToMain() throws {
        let (fixture, saved) = try openSavedShelf("a.pdf")
        defer { fixture.remove() }
        fixture.shelves.delete(saved.id)
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertEqual(fixture.deletePrompts.count, 1)
    }

    func testDeletingTheOpenShelfMovesItsItemsToMain() throws {
        let (fixture, saved) = try openSavedShelf("a.pdf", "b.pdf")
        defer { fixture.remove() }

        fixture.shelves.delete(saved.id)

        XCTAssertEqual(fixture.deletePrompts.map(\.destination), ["Default"])
        XCTAssertEqual(fixture.store.items.map(\.metadata.title), ["b.pdf", "a.pdf", "main.pdf"])
        XCTAssertTrue(fixture.store.items.allSatisfy {
            FileManager.default.fileExists(atPath: $0.backingFileURLs()[0].path)
        })
        XCTAssertEqual(try fixture.relaunch().store.items.map(\.id), fixture.store.items.map(\.id))
    }

    func testDeletingAClosedShelfMovesItsItemsToTheOpenSavedShelf() throws {
        let (fixture, first) = try openSavedShelf("a.pdf")
        defer { fixture.remove() }
        fixture.shelves.open(nil)
        fixture.shelves.newShelf()
        let second = try XCTUnwrap(fixture.library.shelves().first { $0.id != first.id })
        fixture.shelves.open(second.id)

        fixture.shelves.delete(first.id)

        XCTAssertEqual(fixture.deletePrompts.map(\.destination), [second.name])
        XCTAssertEqual(fixture.shelves.openShelf?.id, second.id)
        XCTAssertEqual(fixture.library.shelves().map(\.id), [second.id])
        XCTAssertEqual(fixture.store.items.map(\.metadata.title), ["a.pdf", "main.pdf"])
        XCTAssertTrue(ItemStore.itemIDs(in: fixture.holding).isEmpty)
    }

    func testAShelfWhoseItemsCannotMoveIsNotDeleted() throws {
        let (fixture, saved) = try openSavedShelf("a.pdf", "b.pdf")
        defer { fixture.remove() }
        let ids = fixture.store.items.map(\.id)
        var moves = 0
        // One item moves, the next fails, and the first is moved back.
        fixture.shelves.moveItem = { source, destination in
            moves += 1
            if moves % 3 == 2 { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(at: source, to: destination)
        }

        fixture.shelves.delete(saved.id)
        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)
        XCTAssertEqual(fixture.store.items.map(\.id), ids)

        fixture.shelves.open(nil)
        fixture.shelves.delete(saved.id)
        XCTAssertEqual(fixture.store.items.map(\.metadata.title), ["main.pdf"])
        XCTAssertEqual(ItemStore.itemIDs(in: fixture.library.holding(for: saved.id)), ids)
        XCTAssertEqual(fixture.problems, ["Shelf not deleted", "Shelf not deleted"])
    }

    func testDeletingKeepsAShelfWhoseItemsCouldNotAllBeRead() throws {
        let (fixture, saved) = try openSavedShelf("damaged.pdf", "fine.pdf")
        defer { fixture.remove() }
        let damaged = try XCTUnwrap(fixture.store.items.last)
        try Data("not json".utf8).write(to: damaged.directoryURL.appendingPathComponent("meta.json"))
        fixture.shelves.open(nil)

        fixture.shelves.delete(saved.id)

        XCTAssertEqual(fixture.problems, ["Shelf kept"])
        XCTAssertEqual(fixture.library.shelves().map(\.id), [saved.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: damaged.directoryURL.path))
        XCTAssertEqual(fixture.store.items.map(\.metadata.title), ["fine.pdf", "main.pdf"])
    }

    /// A drag-out that fails puts its item back on the shelf it came from.
    func testAnItemThatComesBackWhileDeletingIsConfirmedIsNotDeleted() throws {
        let (fixture, saved) = try openSavedShelf("a.pdf", "b.pdf")
        defer { fixture.remove() }
        let dragged = fixture.store.items[0]
        fixture.store.retire(dragged)
        fixture.shelves.open(nil)
        fixture.whileConfirmingDelete = { fixture.store.unretire(dragged) }

        fixture.shelves.delete(saved.id)

        XCTAssertEqual(fixture.problems, ["Shelf not deleted"])
        XCTAssertEqual(ItemStore.itemIDs(in: fixture.library.holding(for: saved.id)).count, 2)
    }

    func testDeletingAClosedShelfKeepsAJustDraggedFile() throws {
        let (fixture, saved) = try openSavedShelf("a.pdf", "b.pdf")
        defer { fixture.remove() }
        let dragged = fixture.store.items[0]
        fixture.store.retire(dragged)
        fixture.shelves.open(nil)

        fixture.shelves.delete(saved.id)

        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dragged.backingFileURLs()[0].path))
    }

    func testAFileThatArrivesWhileDeletingIsConfirmedIsNotDeleted() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        fixture.whileConfirmingDelete = { _ = try? fixture.addItem("late.pdf") }

        fixture.shelves.deleteOpenShelf()

        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)
        XCTAssertEqual(fixture.store.items.map(\.metadata.title).sorted(), ["a.pdf", "late.pdf"])
        XCTAssertEqual(fixture.problems, ["Shelf not deleted"])
    }

    func testRenamingTrimsAndABlankNameBringsBackTheAutomaticOne() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)

        fixture.newName = "  Applications "
        fixture.shelves.renameOpenShelf()
        XCTAssertEqual(fixture.library.shelves().map(\.name), ["Applications"])
        XCTAssertEqual(fixture.shelves.openShelf?.name, "Applications")

        fixture.newName = "   "
        fixture.shelves.renameOpenShelf()
        XCTAssertEqual(fixture.library.shelves().map(\.name), ["a"])
        fixture.shelves.renameOpenShelf()
        XCTAssertEqual(fixture.library.shelves().map(\.name), ["a"], "its own name is not taken")

        fixture.shelves.renameOpenShelf(to: "Applications")
        fixture.store.remove(fixture.store.items)
        fixture.shelves.renameOpenShelf(to: "")
        XCTAssertEqual(fixture.shelves.openShelf?.name, "Applications", "an empty shelf has nothing to be named after")
    }

    func testAShelfInThePileIsRenamedWithoutOpeningIt() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        var pileChanges = 0
        fixture.shelves.pileChanged = { pileChanges += 1 }

        fixture.shelves.rename(saved.id, to: " Taxes ")
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertEqual(fixture.shelves.pile().map(\.name), ["", "Taxes"])
        XCTAssertEqual(pileChanges, 1)

        fixture.shelves.rename(saved.id, to: "")
        XCTAssertEqual(fixture.shelves.pile().map(\.name), ["", "a"])
    }

    func testThePileListsMainThenTheSavedShelvesNewestFirst() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        XCTAssertEqual(fixture.shelves.pile().map(\.isOpen), [true])

        let old = try fixture.library.create(name: "Old", createdAt: Date(timeIntervalSince1970: 1))
        let new = try fixture.library.create(name: "New", createdAt: Date(timeIntervalSince1970: 2))
        fixture.shelves.open(old.id)
        let items = try (1...4).map { try fixture.addItem("\($0).pdf") }
        fixture.shelves.open(nil)
        try fixture.addItem("loose.pdf")

        let pile = fixture.shelves.pile()
        XCTAssertEqual(pile.map(\.shelfID), [nil, new.id, old.id])
        XCTAssertEqual(pile.map(\.isOpen), [true, false, false])
        XCTAssertEqual(pile.map(\.itemCount), [1, 0, 4])
        XCTAssertEqual(pile[2].previews.map(\.id), items.reversed().prefix(3).map(\.id))
    }

    func testThereIsNoPileWhileTheFeatureIsOffAndNothingIsSaved() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        fixture.isEnabled = false
        XCTAssertTrue(fixture.shelves.pile().isEmpty)

        _ = try fixture.library.create(name: "Old")
        XCTAssertEqual(fixture.shelves.pile().count, 2)
    }

    func testRenamingHappensOnTheCardWhenItCan() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        fixture.newName = "From the alert"
        var requests = 0
        fixture.shelves.renameInPlace = { requests += 1; return true }

        fixture.shelves.renameOpenShelf()

        XCTAssertEqual(requests, 1)
        XCTAssertNotEqual(fixture.shelves.openShelf?.name, "From the alert")
    }

    /// The name was already typed; losing it because a file is arriving would be silly.
    func testANameTypedOnTheCardIsKeptEvenWhileBusy() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        fixture.isBusy = true

        fixture.shelves.renameOpenShelf(to: " Taxes ")

        XCTAssertEqual(fixture.library.shelves().map(\.name), ["Taxes"])
        XCTAssertEqual(fixture.title, ShelfTitle(name: "Taxes", isMain: false, offersNew: true, hasMain: false))
    }

    // MARK: Name line

    func testTheCardIsNamedOnlyWhileTheFeatureIsInUse() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let main = ShelfTitle(name: "", isMain: true, offersNew: true)
        XCTAssertEqual(fixture.title, main)

        fixture.isEnabled = false
        fixture.shelves.settingsDidChange()
        XCTAssertNil(fixture.title)

        fixture.isEnabled = true
        fixture.shelves.settingsDidChange()
        XCTAssertEqual(fixture.title, main)

        try fixture.addItem("a.pdf")
        fixture.shelves.newShelf()
        XCTAssertEqual(fixture.title, main)
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        fixture.shelves.renameOpenShelf(to: "Taxes")
        XCTAssertEqual(fixture.title, ShelfTitle(name: "Taxes", isMain: false, offersNew: true, hasMain: false))
        XCTAssertEqual(try fixture.relaunch().title, fixture.title)

        fixture.isEnabled = false
        fixture.shelves.settingsDidChange()
        XCTAssertEqual(fixture.title, ShelfTitle(name: "Taxes", isMain: false, offersNew: false))
        fixture.shelves.deleteOpenShelf()
        XCTAssertNil(fixture.title)
    }

    func testMainStartsShelvesOnceItHoldsSomethingAndEveryOtherShelfGoesBackToIt() {
        let main = ShelfTitle(name: "", isMain: true, offersNew: true)
        XCTAssertEqual(main.button(isEmpty: false), .newShelf)
        XCTAssertNil(main.button(isEmpty: true), "it already is a new one")
        XCTAssertFalse(main.canRename)
        XCTAssertNil(ShelfTitle(name: "", isMain: true, offersNew: false).button(isEmpty: false))
        for offersNew in [true, false] {
            let other = ShelfTitle(name: "Taxes", isMain: false, offersNew: offersNew)
            XCTAssertEqual(other.button(isEmpty: true), .main)
            XCTAssertTrue(other.canRename)
        }
    }

    func testAnEmptyMainOffersNoNewShelf() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        func newShelf() throws -> NSMenuItem {
            let menu = try XCTUnwrap(SavedShelvesMenu.makeItem(for: fixture.shelves)?.submenu)
            return try XCTUnwrap(menu.items.first { $0.title == "New Shelf" })
        }
        XCTAssertFalse(try newShelf().isEnabled)

        fixture.shelves.open(try fixture.library.create(name: "Old").id)
        XCTAssertTrue(try newShelf().isEnabled)
    }

    // MARK: Availability

    func testTheMenuOutlivesTheSettingWhileShelvesAreSaved() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        fixture.isEnabled = false
        XCTAssertNil(fixture.shelves.menuState())

        fixture.isEnabled = true
        try fixture.addItem("a.pdf")
        XCTAssertEqual(fixture.shelves.menuState()?.offersNew, true)
        fixture.shelves.newShelf()

        fixture.isEnabled = false
        let state = try XCTUnwrap(fixture.shelves.menuState())
        XCTAssertFalse(state.offersNew)
        XCTAssertEqual(state.rows.count, 2)

        fixture.shelves.open(state.rows[1].id)
        fixture.shelves.deleteOpenShelf()
        XCTAssertNil(fixture.shelves.menuState())
    }

    func testTheFeatureIsOnUntilItIsTurnedOffAndHasNothingToDoWithLabs() throws {
        let defaults = UserDefaults.standard
        let keys = [PerchSettings.savedShelves, PerchSettings.labsUnlocked]
        let before = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, before) { defaults.set(value, forKey: key) } }
        let holding = HoldingDirectory(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let shelves = SavedShelvesCoordinator(store: ItemStore(holding: holding), library: SavedShelfLibrary(root: holding))

        defaults.set(false, forKey: PerchSettings.labsUnlocked)
        defaults.removeObject(forKey: PerchSettings.savedShelves)
        XCTAssertTrue(shelves.isEnabled())
        defaults.set(false, forKey: PerchSettings.savedShelves)
        XCTAssertFalse(shelves.isEnabled())
        XCTAssertFalse(LabsAccess.featureKeys.contains(PerchSettings.savedShelves))
    }

    func testNothingHappensWhilePerchIsBusy() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.isBusy = true
        fixture.shelves.newShelf()
        XCTAssertNil(fixture.shelves.openShelf)
        XCTAssertEqual(fixture.store.items.map(\.id), [item.id])

        fixture.isBusy = false
        fixture.shelves.newShelf()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.isBusy = true
        fixture.shelves.open(saved.id)
        XCTAssertNil(fixture.shelves.openShelf)

        fixture.isBusy = false
        fixture.shelves.open(saved.id)
        fixture.isBusy = true
        fixture.shelves.returnAllItems()
        fixture.shelves.deleteOpenShelf()
        fixture.shelves.open(nil)
        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)

        let menu = try XCTUnwrap(SavedShelvesMenu.makeItem(for: fixture.shelves)?.submenu)
        XCTAssertTrue(menu.items.contains { $0.title == "Waiting for Perch to finish" })
        XCTAssertTrue(menu.items.allSatisfy { !$0.isEnabled || $0.isSeparatorItem })
    }

    func testTheMenuListsMainThenShelvesNewestFirstWithTheOpenOneChecked() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let old = try fixture.library.create(name: "Old", createdAt: Date(timeIntervalSince1970: 1))
        let new = try fixture.library.create(name: "New", createdAt: Date(timeIntervalSince1970: 2))
        try fixture.addItem("loose.pdf")
        fixture.shelves.open(old.id)
        try fixture.addItem("a.pdf")

        let menu = try XCTUnwrap(SavedShelvesMenu.makeItem(for: fixture.shelves)?.submenu)
        XCTAssertEqual(
            menu.items.map(\.title),
            [
                "Default (1)", "New (0)", "Old (1)", "",
                "New Shelf", "Rename Shelf", "Return All Items", "Delete Shelf"
            ]
        )
        XCTAssertEqual(menu.items.map { $0.state == .on }, [false, false, true, false, false, false, false, false])
        XCTAssertEqual(fixture.library.shelves().map(\.id), [new.id, old.id])
    }

    func testFilesOnClosedShelvesAreNotOfferedAgain() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let origin = fixture.rootURL.appendingPathComponent("Downloads/a.pdf")
        try fixture.addItem("a.pdf", origin: origin)
        XCTAssertTrue(fixture.shelves.pathsHeldByClosedShelves().isEmpty)

        fixture.shelves.newShelf()
        XCTAssertEqual(fixture.shelves.pathsHeldByClosedShelves(), [origin.path])

        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        XCTAssertTrue(fixture.shelves.pathsHeldByClosedShelves().isEmpty)

        let later = fixture.rootURL.appendingPathComponent("Downloads/later.pdf")
        try fixture.addItem("later.pdf", origin: later)
        fixture.shelves.newShelf()
        XCTAssertEqual(fixture.shelves.pathsHeldByClosedShelves(), [origin.path, later.path])
        fixture.shelves.open(saved.id)
        fixture.shelves.deleteOpenShelf()
        XCTAssertTrue(fixture.shelves.pathsHeldByClosedShelves().isEmpty)
    }
}

@MainActor
private final class SavedShelvesFixture {
    let rootURL: URL
    let holding: HoldingDirectory
    let store: ItemStore
    let library: SavedShelfLibrary
    let shelves: SavedShelvesCoordinator
    let defaults: UserDefaults
    private let suite: String
    private let ownsFiles: Bool

    var isEnabled = true
    var isBusy = false
    /// What the card was last told to show as its name.
    private(set) var title: ShelfTitle?
    var newName: String?
    var confirmsDelete = true
    var whileConfirmingDelete: () -> Void = {}
    private(set) var deletePrompts: [(name: String, count: Int, destination: String)] = []
    private(set) var problems: [String] = []

    convenience init() throws {
        let rootURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SavedShelvesTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try self.init(rootURL: rootURL, suite: "SavedShelvesTests-\(UUID().uuidString)", ownsFiles: true)
    }

    private init(rootURL: URL, suite: String, ownsFiles: Bool) throws {
        self.rootURL = rootURL
        self.suite = suite
        self.ownsFiles = ownsFiles
        holding = HoldingDirectory(root: rootURL.appendingPathComponent("Perch", isDirectory: true))
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        store = ItemStore(holding: holding)
        library = SavedShelfLibrary(root: holding)
        shelves = SavedShelvesCoordinator(store: store, library: library, defaults: defaults)
        try store.load()
        shelves.isEnabled = { [unowned self] in self.isEnabled }
        shelves.isBusy = { [unowned self] in self.isBusy }
        shelves.titleChanged = { [unowned self] in self.title = $0 }
        shelves.prompts = SavedShelvesPrompts(
            newName: { [unowned self] _ in self.newName },
            confirmsDelete: { [unowned self] name, count, destination in
                self.deletePrompts.append((name, count, destination))
                self.whileConfirmingDelete()
                return self.confirmsDelete
            },
            report: { [unowned self] title, _ in self.problems.append(title) }
        )
        shelves.restoreAtLaunch()
    }

    /// Longer than it takes to notice that Perch is done with something.
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }

    func relaunch() throws -> SavedShelvesFixture {
        try SavedShelvesFixture(rootURL: rootURL, suite: suite, ownsFiles: false)
    }

    /// `filename` nil makes a clipping, which has no file.
    @discardableResult
    func addItem(_ filename: String?, origin: URL? = nil, linkedTo link: URL? = nil) throws -> StoredItem {
        let directory = store.newItemDirectory()
        if let filename, link == nil {
            try Data("payload".utf8).write(
                to: directory.url.appendingPathComponent("files/\(filename)")
            )
        }
        var metadata = ItemMetadata(
            id: directory.id,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            title: filename ?? "Clipping",
            representations: [],
            backingFileNames: filename.map { [$0] } ?? [],
            primaryFileType: "public.data",
            originPaths: origin.flatMap { origin in filename.map { [$0: origin.path] } }
        )
        if let link, let filename { metadata.referencedFiles = [filename: ReferencedFile(url: link)] }
        try JSONEncoder().encode(metadata).write(
            to: directory.url.appendingPathComponent("meta.json"),
            options: .atomic
        )
        let item = StoredItem(metadata: metadata, directoryURL: directory.url)
        store.insert(item, at: nil, animatesLanding: false)
        return item
    }

    func copyOfDisk() throws -> URL {
        let copy = rootURL.appendingPathComponent("Copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.copyItem(at: holding.root, to: copy)
        return copy
    }

    func remove() {
        guard ownsFiles else { return }
        try? FileManager.default.removeItem(at: rootURL)
        defaults.removePersistentDomain(forName: suite)
    }
}

/// A clipboard of its own, told about moved items like the real one.
@MainActor
private final class CopiedFiles {
    let pasteboard = NSPasteboard(name: .init("PerchTests-\(UUID().uuidString)"))
    let coordinator: ClipboardCoordinator
    private let savedSwitch = UserDefaults.standard.object(forKey: PerchSettings.clipboardEnabled)

    var urls: [URL] { pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? [] }

    init(_ fixture: SavedShelvesFixture, keepsHistory: Bool) throws {
        coordinator = ClipboardCoordinator(
            databaseURL: fixture.rootURL.appendingPathComponent("clipboard.sqlite"),
            shelfFilesDirectory: fixture.holding.root, pasteboard: pasteboard
        )
        if keepsHistory { coordinator.setEnabled(true) }
        fixture.shelves.didMoveItems = { [unowned self] in coordinator.shelfItemsMoved($0) }
    }

    func remove() {
        coordinator.setEnabled(false)
        UserDefaults.standard.set(savedSwitch, forKey: PerchSettings.clipboardEnabled)
        pasteboard.releaseGlobally()
    }
}
