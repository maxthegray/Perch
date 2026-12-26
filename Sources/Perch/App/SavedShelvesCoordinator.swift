import Foundation

/// The questions and messages saved shelves put to the user, replaceable in tests.
struct SavedShelvesPrompts {
    /// Suggested name in, typed name out; blank takes the suggestion and nil cancels.
    var nameToSave: (_ suggested: String) -> String?
    /// Current name in, new name out; nil cancels.
    var newName: (String) -> String?
    var confirmsDelete: (_ name: String, _ itemCount: Int) -> Bool
    var report: (_ title: String, _ detail: String) -> Void
}

/// Which shelf is open, and everything the Shelves menu does. The normal shelf is always
/// there; saved ones sit beside it, and exactly one is open at a time.
@MainActor
final class SavedShelvesCoordinator {
    struct MenuState: Equatable {
        struct Row: Equatable {
            /// Nil for the normal shelf.
            let id: UUID?
            let title: String
            let isOpen: Bool
        }

        var rows: [Row]
        var offersSave: Bool
        var canSave: Bool
        var isSavedShelfOpen: Bool
        var isBusy: Bool
    }

    static let normalShelfName = "Normal Shelf"

    private let store: ItemStore
    private let library: SavedShelfLibrary
    private let defaults: UserDefaults
    private var closedShelfPaths: Set<String>?

    private(set) var openShelf: SavedShelf? {
        didSet { defaults.set(openShelf?.id.uuidString, forKey: PerchSettings.openSavedShelf) }
    }

    var isEnabled: () -> Bool = { PerchSettings.labsFlag(PerchSettings.savedShelves) }
    /// Files still arriving or converting would land on the wrong shelf after a switch.
    var isBusy: () -> Bool = { false }
    var prompts = SavedShelvesPrompts(
        nameToSave: { _ in nil },
        newName: { _ in nil },
        confirmsDelete: { _, _ in false },
        report: { _, _ in }
    )
    var moveItem: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }

    /// Called before the items change. The Bool says whether the user asked to see the
    /// shelf, so it must stay up.
    var willSwitch: (Bool) -> Void = { _ in }
    var didSwitch: (Bool) -> Void = { _ in }
    /// The card's name line, nil while there is nothing to switch between.
    var titleChanged: (ShelfTitle?) -> Void = { _ in }
    /// Edits the name on the card; false when the card isn't showing.
    var renameInPlace: () -> Bool = { false }

    init(store: ItemStore, library: SavedShelfLibrary, defaults: UserDefaults = .standard) {
        self.store = store
        self.library = library
        self.defaults = defaults
    }

    /// Reopen the shelf that was open at quit. The store has the normal shelf loaded.
    func restoreAtLaunch() {
        library.cleanUpAtLaunch()
        defer { showTitle() }
        guard let remembered = defaults.string(forKey: PerchSettings.openSavedShelf) else { return }
        guard let shelf = library.shelves().first(where: { $0.id.uuidString == remembered }) else {
            openShelf = nil
            return
        }
        openShelf = shelf
        willSwitch(false)
        store.open(library.holding(for: shelf.id))
    }

    private func showTitle(leavingOut removed: UUID? = nil) {
        if let openShelf {
            titleChanged(ShelfTitle(name: openShelf.name, canRename: true))
        } else if library.shelves().contains(where: { $0.id != removed }) {
            titleChanged(ShelfTitle(name: Self.normalShelfName, canRename: false))
        } else {
            titleChanged(nil)
        }
    }

    // MARK: Menu

    /// Nil when there is nothing to show. The menu outlives the Labs switch while shelves
    /// are saved, so turning it off never strands anyone's files.
    func menuState() -> MenuState? {
        let saved = library.shelves()
        guard isEnabled() || !saved.isEmpty else { return nil }
        let rows = [MenuState.Row(
            id: nil,
            title: title(Self.normalShelfName, holding: library.root, isOpen: openShelf == nil),
            isOpen: openShelf == nil
        )] + saved.map { shelf in
            let isOpen = shelf.id == openShelf?.id
            return MenuState.Row(
                id: shelf.id,
                title: title(shelf.name, holding: library.holding(for: shelf.id), isOpen: isOpen),
                isOpen: isOpen
            )
        }
        return MenuState(
            rows: rows,
            offersSave: isEnabled() && openShelf == nil,
            canSave: !store.items.isEmpty,
            isSavedShelfOpen: openShelf != nil,
            isBusy: isBusy()
        )
    }

    private func title(_ name: String, holding: HoldingDirectory, isOpen: Bool) -> String {
        "\(name) (\(isOpen ? store.items.count : ItemStore.itemIDs(in: holding).count))"
    }

    // MARK: Actions

    private var suggestedName: String {
        SavedShelfLibrary.defaultName(itemCount: store.items.count, date: Date())
    }

    /// Move everything on the normal shelf to a new saved one, after asking for its name.
    func save() {
        guard openShelf == nil, !store.items.isEmpty, !isBusy(),
              let typed = prompts.nameToSave(suggestedName)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              openShelf == nil, !store.items.isEmpty else { return }
        guard !isBusy() else {
            prompts.report("Shelf not saved", "Perch was still working on a file. Try again in a moment.")
            return
        }
        let count = store.items.count
        do {
            let shelf = try library.create(name: typed.isEmpty ? suggestedName : typed)
            let holding = library.holding(for: shelf.id)
            willSwitch(false)
            showTitle()
            defer {
                closedShelfPaths = nil
                showTitle()
                didSwitch(false)
            }
            do {
                try store.moveItems(to: holding, using: moveItem)
            } catch {
                if ItemStore.itemIDs(in: holding).isEmpty {
                    library.remove(shelf.id, sparingRetiredItems: false)
                }
                throw error
            }
            PerchLog.action("saved shelf with \(count) item(s)")
        } catch {
            NSLog("Perch could not save the shelf: \(error)")
            prompts.report("Shelf not saved", error.localizedDescription)
        }
    }

    /// Open a saved shelf, or the normal one for nil.
    func open(_ id: UUID?) {
        guard !isBusy() else { return }
        let shelf = library.shelves().first { $0.id == id }
        guard id == nil || shelf != nil else { return }
        show(shelf, keepsShelfUp: true)
        PerchLog.action("opened \(shelf == nil ? "the normal" : "a saved") shelf, \(store.items.count) item(s)")
    }

    func renameOpenShelf() {
        guard let shelf = openShelf, !renameInPlace(),
              let name = prompts.newName(shelf.name),
              openShelf?.id == shelf.id else { return }
        renameOpenShelf(to: name)
    }

    /// Blank keeps the old name.
    func renameOpenShelf(to typed: String) {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let shelf = openShelf, !name.isEmpty, name != shelf.name else { return }
        do {
            openShelf = try library.rename(shelf, to: name)
            showTitle()
            didSwitch(false)
        } catch {
            prompts.report("Shelf not renamed", error.localizedDescription)
        }
    }

    /// Put every file back where it came from. What can't go back moves to the normal
    /// shelf, and the saved shelf goes away.
    func returnAllItems() {
        guard let shelf = openShelf, !isBusy() else { return }
        let holding = library.holding(for: shelf.id)
        // A separate store, so the card never sees the steps in between.
        let working = ItemStore(holding: holding)
        working.onFilesRestored = store.onFilesRestored
        working.open(holding)
        let returned = working.returnToOrigin(working.items, keepingUnreturnable: true)
        do {
            if !working.items.isEmpty {
                try working.moveItems(to: library.root, using: moveItem)
            }
        } catch {
            NSLog("Perch could not empty the saved shelf: \(error)")
            show(shelf, keepsShelfUp: true)
            prompts.report("Shelf kept", "Some items could not be moved, so they are still on this shelf.")
            return
        }
        PerchLog.action("returned a saved shelf, \(returned.count) file(s) put back")
        guard working.unreadableItemCount == 0 else {
            show(shelf, keepsShelfUp: true)
            prompts.report("Shelf kept", "Perch could not read some of its items, so they were left alone.")
            return
        }
        close(shelf)
    }

    /// Delete the open shelf and what is on it, after asking.
    func deleteOpenShelf() {
        let asked = Set(store.items.map(\.id))
        guard let shelf = openShelf, !isBusy(),
              prompts.confirmsDelete(shelf.name, asked.count + store.unreadableItemCount),
              openShelf?.id == shelf.id else { return }
        guard !isBusy(), asked.isSuperset(of: store.items.map(\.id)) else {
            prompts.report("Shelf not deleted", "Something was still arriving on it. Check the shelf, then try again.")
            return
        }
        PerchLog.action("deleted a saved shelf, \(store.items.count) item(s)")
        close(shelf)
    }

    private func close(_ shelf: SavedShelf) {
        show(nil, keepsShelfUp: false, leavingOut: shelf.id)
        library.remove(
            shelf.id,
            sparingRetiredItems: store.hasRetiredItems(in: library.holding(for: shelf.id))
        )
        closedShelfPaths = nil
    }

    private func show(_ shelf: SavedShelf?, keepsShelfUp: Bool, leavingOut removed: UUID? = nil) {
        willSwitch(keepsShelfUp)
        openShelf = shelf
        showTitle(leavingOut: removed)
        closedShelfPaths = nil
        store.open(shelf.map { library.holding(for: $0.id) } ?? library.root)
        didSwitch(keepsShelfUp)
    }

    // MARK: Arrivals

    /// Where the files on the other shelves came from, so they are never offered as new.
    func pathsHeldByClosedShelves() -> Set<String> {
        if let closedShelfPaths { return closedShelfPaths }
        let saved = library.shelves()
        guard !saved.isEmpty else { return [] }
        let holdings = [library.root] + saved.map { library.holding(for: $0.id) }
        let paths = holdings
            .filter { !$0.isSameShelf(as: store.holding) }
            .flatMap(ItemStore.items(in:))
            .reduce(into: Set<String>()) { $0.formUnion($1.sourcePaths) }
        closedShelfPaths = paths
        return paths
    }
}
