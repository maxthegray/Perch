import AppKit
import Combine
import XCTest
@testable import Perch

@MainActor
final class SavedShelvesTests: XCTestCase {
    // MARK: Save and switch

    func testSavingEmptiesTheNormalShelfAndSwitchingBringsItBackInOrder() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let items = try ["c.pdf", "b.pdf", "a.pdf"].map { try fixture.addItem($0) }
        let order = Array(items.map(\.id).reversed())

        fixture.shelves.save()
        XCTAssertTrue(fixture.store.items.isEmpty)
        XCTAssertNil(fixture.shelves.openShelf)
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        XCTAssertEqual(saved.name, SavedShelfLibrary.defaultName(itemCount: 3, date: saved.createdAt))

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

    /// An empty list in between would hide the card.
    func testSwitchingPublishesTheNewItemsOnce() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.save()
        try fixture.addItem("b.pdf")
        let saved = try XCTUnwrap(fixture.library.shelves().first)

        var counts: [Int] = []
        let observer = fixture.store.$items.dropFirst().sink { counts.append($0.count) }
        defer { observer.cancel() }
        fixture.shelves.open(saved.id)

        XCTAssertEqual(counts, [1])
    }

    func testSavingAnEmptyShelfDoesNothing() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }

        fixture.shelves.save()

        XCTAssertTrue(fixture.library.shelves().isEmpty)
    }

    func testSavingAsksForANameAndTrimsIt() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.saveName = "  Applications \n"

        fixture.shelves.save()

        XCTAssertEqual(fixture.library.shelves().map(\.name), ["Applications"])
        XCTAssertEqual(
            fixture.savePrompts,
            [SavedShelfLibrary.defaultName(itemCount: 1, date: Date())]
        )
    }

    func testSavingWithABlankNameUsesTheSuggestedOne() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.saveName = "  "

        fixture.shelves.save()

        XCTAssertEqual(fixture.library.shelves().map(\.name), fixture.savePrompts)
    }

    func testCancellingTheNameSavesNothing() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.saveName = nil

        fixture.shelves.save()

        XCTAssertEqual(fixture.savePrompts.count, 1)
        XCTAssertEqual(fixture.store.items.map(\.id), [item.id])
        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertTrue(fixture.problems.isEmpty)
    }

    /// Files can still arrive while the name is being typed.
    func testAShelfThatGotBusyDuringNamingIsNotSavedAndSaysSo() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.whileNaming = { fixture.isBusy = true }

        fixture.shelves.save()

        XCTAssertEqual(fixture.store.items.map(\.id), [item.id])
        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertEqual(fixture.problems, ["Shelf not saved"])
    }

    func testDefaultNameCountsItems() {
        let date = Date(timeIntervalSince1970: 1_766_664_000)
        XCTAssertTrue(SavedShelfLibrary.defaultName(itemCount: 1, date: date).hasPrefix("1 item, "))
        XCTAssertTrue(SavedShelfLibrary.defaultName(itemCount: 12, date: date).hasPrefix("12 items, "))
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

        fixture.shelves.save()

        XCTAssertEqual(fixture.store.items.map(\.id), order)
        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertEqual(fixture.problems.count, 1)
        let relaunched = ItemStore(holding: fixture.holding)
        try relaunched.load()
        XCTAssertEqual(relaunched.items.map(\.id), order)
    }

    // MARK: Relaunch

    func testTheOpenShelfIsRememberedAcrossLaunches() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.shelves.save()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)

        let relaunched = try fixture.relaunch()
        XCTAssertEqual(relaunched.shelves.openShelf?.id, saved.id)
        XCTAssertEqual(relaunched.store.items.map(\.id), [item.id])
    }

    func testAMissingRememberedShelfOpensTheNormalOne() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.save()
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
        fixture.shelves.save()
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
        fixture.shelves.save()
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        fixture.shelves.open(nil)

        XCTAssertTrue(FileManager.default.fileExists(atPath: dragged.backingFileURLs()[0].path))
    }

    func testAFailedDragOutReturnsTheItemToTheShelfItCameFrom() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let dragged = try fixture.addItem("dragged.pdf")
        let other = try fixture.addItem("other.pdf")
        fixture.shelves.save()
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
        fixture.shelves.save()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        let dragged = try XCTUnwrap(fixture.store.items.last)
        fixture.store.retire(dragged)

        fixture.shelves.deleteOpenShelf()

        XCTAssertTrue(fixture.library.shelves().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dragged.backingFileURLs()[0].path))
        let savedHolding = fixture.library.holding(for: saved.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedHolding.itemDir(kept.id).path))
        _ = try fixture.relaunch()
        XCTAssertFalse(FileManager.default.fileExists(atPath: savedHolding.root.path))
    }

    // MARK: Late files

    func testALateFileIsAddedToItsItemOnAClosedShelfOnly() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.save()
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

    func testReturningEverythingMovesWhatCannotGoBackToTheNormalShelf() throws {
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
        fixture.shelves.save()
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
        fixture.shelves.save()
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
        fixture.shelves.save()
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
    func testAFileThatArrivesWhileDeletingIsConfirmedIsNotDeleted() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.save()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)
        fixture.whileConfirmingDelete = { _ = try? fixture.addItem("late.pdf") }

        fixture.shelves.deleteOpenShelf()

        XCTAssertEqual(fixture.shelves.openShelf?.id, saved.id)
        XCTAssertEqual(fixture.store.items.map(\.metadata.title).sorted(), ["a.pdf", "late.pdf"])
        XCTAssertEqual(fixture.problems, ["Shelf not deleted"])
    }

    func testRenamingTrimsAndIgnoresABlankName() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.save()
        let saved = try XCTUnwrap(fixture.library.shelves().first)
        fixture.shelves.open(saved.id)

        fixture.newName = "  Applications "
        fixture.shelves.renameOpenShelf()
        XCTAssertEqual(fixture.library.shelves().map(\.name), ["Applications"])
        XCTAssertEqual(fixture.shelves.openShelf?.name, "Applications")

        fixture.newName = "   "
        fixture.shelves.renameOpenShelf()
        XCTAssertEqual(fixture.library.shelves().map(\.name), ["Applications"])
    }

    func testRenamingHappensOnTheCardWhenItCan() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.save()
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
        fixture.shelves.save()
        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        fixture.isBusy = true

        fixture.shelves.renameOpenShelf(to: " Taxes ")
        fixture.shelves.renameOpenShelf(to: "  ")

        XCTAssertEqual(fixture.library.shelves().map(\.name), ["Taxes"])
        XCTAssertEqual(fixture.title, ShelfTitle(name: "Taxes", canRename: true))
    }

    // MARK: Name line

    func testTheCardIsOnlyNamedWhileThereIsSomethingToSwitchBetween() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let normal = ShelfTitle(name: "Normal Shelf", canRename: false)
        XCTAssertNil(fixture.title)
        try fixture.addItem("a.pdf")
        XCTAssertNil(fixture.title)

        fixture.saveName = "Taxes"
        fixture.shelves.save()
        XCTAssertEqual(fixture.title, normal)
        XCTAssertEqual(try fixture.relaunch().title, normal)

        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        let saved = ShelfTitle(name: "Taxes", canRename: true)
        XCTAssertEqual(fixture.title, saved)
        XCTAssertEqual(try fixture.relaunch().title, saved)

        fixture.shelves.open(nil)
        XCTAssertEqual(fixture.title, normal)

        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
        fixture.shelves.deleteOpenShelf()
        XCTAssertNil(fixture.title)
    }

    func testAFailedSaveLeavesTheCardUnnamed() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        try fixture.addItem("a.pdf")
        fixture.shelves.moveItem = { _, _ in throw CocoaError(.fileWriteNoPermission) }

        fixture.shelves.save()

        XCTAssertEqual(fixture.problems, ["Shelf not saved"])
        XCTAssertNil(fixture.title)
    }

    func testTheNameMenuSwitchesSavesAndRenamesButNeverDeletes() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let old = try fixture.library.create(name: "Old", createdAt: Date(timeIntervalSince1970: 1))

        XCTAssertEqual(
            SavedShelvesMenu.makeSwitcher(for: fixture.shelves)?.items.map(\.title),
            ["Normal Shelf (0)", "Old (0)", "", "Save Shelf"]
        )
        fixture.shelves.open(old.id)
        XCTAssertEqual(
            SavedShelvesMenu.makeSwitcher(for: fixture.shelves)?.items.map(\.title),
            ["Normal Shelf (0)", "Old (0)", "", "Rename Shelf"]
        )
    }

    // MARK: Availability

    func testTheMenuOutlivesTheLabsSwitchWhileShelvesAreSaved() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        fixture.isEnabled = false
        XCTAssertNil(fixture.shelves.menuState())

        fixture.isEnabled = true
        try fixture.addItem("a.pdf")
        XCTAssertEqual(fixture.shelves.menuState()?.offersSave, true)
        fixture.shelves.save()

        fixture.isEnabled = false
        let state = try XCTUnwrap(fixture.shelves.menuState())
        XCTAssertFalse(state.offersSave)
        XCTAssertEqual(state.rows.count, 2)

        fixture.shelves.open(state.rows[1].id)
        fixture.shelves.deleteOpenShelf()
        XCTAssertNil(fixture.shelves.menuState())
    }

    func testNothingHappensWhilePerchIsBusy() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let item = try fixture.addItem("a.pdf")
        fixture.isBusy = true
        fixture.shelves.save()
        XCTAssertEqual(fixture.store.items.map(\.id), [item.id])

        fixture.isBusy = false
        fixture.shelves.save()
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

    func testTheMenuListsShelvesNewestFirstWithTheOpenOneChecked() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let old = try fixture.library.create(name: "Old", createdAt: Date(timeIntervalSince1970: 1))
        let new = try fixture.library.create(name: "New", createdAt: Date(timeIntervalSince1970: 2))
        fixture.shelves.open(old.id)
        try fixture.addItem("a.pdf")

        let menu = try XCTUnwrap(SavedShelvesMenu.makeItem(for: fixture.shelves)?.submenu)
        XCTAssertEqual(
            menu.items.map(\.title),
            ["Normal Shelf (0)", "New (0)", "Old (1)", "", "Rename Shelf", "Return All Items", "Delete Shelf"]
        )
        XCTAssertEqual(menu.items.map { $0.state == .on }, [false, false, true, false, false, false, false])
        XCTAssertEqual(fixture.library.shelves().map(\.id), [new.id, old.id])
    }

    func testFilesOnClosedShelvesAreNotOfferedAgain() throws {
        let fixture = try SavedShelvesFixture()
        defer { fixture.remove() }
        let origin = fixture.rootURL.appendingPathComponent("Downloads/a.pdf")
        try fixture.addItem("a.pdf", origin: origin)
        XCTAssertTrue(fixture.shelves.pathsHeldByClosedShelves().isEmpty)

        fixture.shelves.save()
        XCTAssertEqual(fixture.shelves.pathsHeldByClosedShelves(), [origin.path])

        fixture.shelves.open(try XCTUnwrap(fixture.library.shelves().first).id)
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
    /// What the user types when saving; nil cancels.
    var saveName: String? = ""
    var whileNaming: () -> Void = {}
    private(set) var savePrompts: [String] = []
    var newName: String?
    var confirmsDelete = true
    var whileConfirmingDelete: () -> Void = {}
    private(set) var deletePrompts: [(name: String, count: Int)] = []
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
            nameToSave: { [unowned self] suggested in
                self.savePrompts.append(suggested)
                self.whileNaming()
                return self.saveName
            },
            newName: { [unowned self] _ in self.newName },
            confirmsDelete: { [unowned self] name, count in
                self.deletePrompts.append((name, count))
                self.whileConfirmingDelete()
                return self.confirmsDelete
            },
            report: { [unowned self] title, _ in self.problems.append(title) }
        )
        shelves.restoreAtLaunch()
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
