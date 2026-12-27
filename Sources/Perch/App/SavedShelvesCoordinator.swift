import Combine
import Foundation

/// The questions and messages saved shelves put to the user, replaceable in tests.
struct SavedShelvesPrompts {
    /// Current name in, new name out; nil cancels.
    var newName: (String) -> String?
    /// `destination` is the shelf the items move to.
    var confirmsDelete: (_ name: String, _ itemCount: Int, _ destination: String) -> Bool
    var report: (_ title: String, _ detail: String) -> Void
}

/// Which shelf is open, and everything the Shelves menu does. The main shelf is always
/// there and saved ones sit beside it. Exactly one is open at a time.
@MainActor
final class SavedShelvesCoordinator {
    struct MenuState: Equatable {
        struct Row: Equatable {
            /// Nil for the main shelf.
            let id: UUID?
            let title: String
            let isOpen: Bool
        }

        var rows: [Row]
        var offersNew: Bool
        /// False while the open shelf already is a new one.
        var canStartNew: Bool
        var isMainOpen: Bool
        var isBusy: Bool
    }

    /// Only for menus, where a row needs words. On the card the main shelf has no name.
    static let mainMenuName = "Default"

    private let store: ItemStore
    private let library: SavedShelfLibrary
    private let defaults: UserDefaults
    /// By shelf, nil being Main.
    private var closedShelfPaths: [UUID?: Set<String>] = [:]
    private var titleOffersNew = false

    private(set) var openShelf: SavedShelf? {
        didSet { defaults.set(openShelf?.id.uuidString, forKey: PerchSettings.openSavedShelf) }
    }

    var isEnabled: () -> Bool = { PerchSettings.flag(PerchSettings.savedShelves, default: true) }
    /// Files still arriving or converting would land on the wrong shelf after a switch.
    var isBusy: () -> Bool = { false }
    var prompts = SavedShelvesPrompts(
        newName: { _ in nil },
        confirmsDelete: { _, _, _ in false },
        report: { _, _ in }
    )
    var moveItem: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }

    /// Item folders that moved to another shelf, from the old place to the new one.
    var didMoveItems: ([URL: URL]) -> Void = { _ in }

    /// Called before the items change. The Bool says whether the user asked to see the
    /// shelf, so it must stay up.
    var willSwitch: (Bool) -> Void = { _ in }
    var didSwitch: (Bool) -> Void = { _ in }
    /// What the card says about the open shelf, nil while the feature is off and nothing
    /// is saved.
    var titleChanged: (ShelfTitle?) -> Void = { _ in }
    /// The shelves in the pile, their names or what is on them changed.
    var pileChanged: () -> Void = {}
    private var itemsCancellable: AnyCancellable?
    private var emptiedCheck: Task<Void, Never>?
    /// The items are changing because another shelf is being shown.
    private var isShowingAnother = false
    private(set) var isLeavingEmptied = false
    /// Edits the name on the card; false when the card isn't showing.
    var renameInPlace: () -> Bool = { false }

    init(store: ItemStore, library: SavedShelfLibrary, defaults: UserDefaults = .standard) {
        self.store = store
        self.library = library
        self.defaults = defaults
        itemsCancellable = store.$items.dropFirst().sink { [weak self] items in
            guard let self, items.isEmpty, !self.isShowingAnother, self.openShelf != nil else { return }
            self.leaveOnceEmptied()
        }
        store.onItemPutBackElsewhere = { [weak self] in
            self?.closedShelfPaths = [:]
            self?.showTitle()
            self?.pileChanged()
        }
    }

    /// Reopen the shelf that was open at quit. The store has the main shelf loaded.
    func restoreAtLaunch() {
        library.cleanUpAtLaunch()
        defer {
            showTitle()
            pileChanged()
        }
        guard let remembered = defaults.string(forKey: PerchSettings.openSavedShelf) else { return }
        guard let shelf = library.shelves().first(where: { $0.id.uuidString == remembered }) else {
            openShelf = nil
            return
        }
        openShelf = shelf
        willSwitch(false)
        isShowingAnother = true
        store.open(library.holding(for: shelf.id))
        isShowingAnother = false
    }

    private func showTitle(leavingOut removed: UUID? = nil) {
        titleOffersNew = isEnabled()
        if let openShelf {
            titleChanged(ShelfTitle(
                name: openShelf.name, isMain: false, offersNew: titleOffersNew, hasMain: listsMain
            ))
        } else if titleOffersNew || library.shelves().contains(where: { $0.id != removed }) {
            titleChanged(ShelfTitle(name: "", isMain: true, offersNew: titleOffersNew))
        } else {
            titleChanged(nil)
        }
    }

    /// The switch may have changed, which the card shows right away.
    func settingsDidChange() {
        guard isEnabled() != titleOffersNew else { return }
        showTitle()
        pileChanged()
        didSwitch(false)
    }

    // MARK: Pile

    /// An empty main shelf isn't one to go back to, unless New Shelf isn't there to lead to it.
    private var listsMain: Bool {
        openShelf == nil || !isEnabled() || !ItemStore.itemIDs(in: library.root).isEmpty
    }

    /// Every shelf in the order a swipe goes through them: Main, then the saved ones,
    /// newest first. Empty while the feature is off and nothing is saved.
    func pile() -> [ShelfPileEntry] {
        let saved = library.shelves()
        guard isEnabled() || !saved.isEmpty else { return [] }
        return (listsMain ? [entry(nil, name: "")] : []) + saved.map { entry($0.id, name: $0.name) }
    }

    private func entry(_ id: UUID?, name: String) -> ShelfPileEntry {
        let isOpen = id == openShelf?.id
        let holding = holding(for: id), previewCount = ShelfPileLayout.previewCount
        return ShelfPileEntry(
            shelfID: id,
            name: name,
            itemCount: isOpen ? store.items.count : ItemStore.itemIDs(in: holding).count,
            previews: isOpen
                ? Array(store.items.prefix(previewCount))
                : ItemStore.firstItems(previewCount, in: holding),
            isOpen: isOpen
        )
    }

    private func holding(for id: UUID?) -> HoldingDirectory {
        id.map(library.holding(for:)) ?? library.root
    }

    // MARK: Menu

    /// Nil when there is nothing to show. The menu outlives the setting while shelves are
    /// saved, so turning it off never strands anyone's files.
    func menuState() -> MenuState? {
        let saved = library.shelves()
        let isEnabled = isEnabled()
        guard isEnabled || !saved.isEmpty else { return nil }
        let main = MenuState.Row(
            id: nil,
            title: title(Self.mainMenuName, holding: library.root, isOpen: openShelf == nil),
            isOpen: openShelf == nil
        )
        return MenuState(
            rows: (listsMain ? [main] : []) + saved.map { shelf in
                let isOpen = shelf.id == openShelf?.id
                return MenuState.Row(
                    id: shelf.id,
                    title: title(shelf.name, holding: library.holding(for: shelf.id), isOpen: isOpen),
                    isOpen: isOpen
                )
            },
            offersNew: isEnabled,
            canStartNew: openShelf != nil || !store.items.isEmpty,
            isMainOpen: openShelf == nil,
            isBusy: isBusy()
        )
    }

    private func title(_ name: String, holding: HoldingDirectory, isOpen: Bool) -> String {
        "\(name) (\(isOpen ? store.items.count : ItemStore.itemIDs(in: holding).count))"
    }

    // MARK: Actions

    /// Open an empty main shelf. What Main held becomes a saved shelf of its own.
    func newShelf() {
        guard !isBusy(), openShelf != nil || !store.items.isEmpty else { return }
        willSwitch(true)
        do {
            try putMainAway()
        } catch {
            NSLog("Perch could not put the main shelf away: \(error)")
            show(openShelf, keepsShelfUp: true)
            prompts.report("Couldn’t start a new shelf", error.localizedDescription)
            return
        }
        show(nil, keepsShelfUp: true)
        PerchLog.action("started a new shelf")
    }

    /// The caller opens a shelf afterwards; until then the store still lists the old paths.
    private func putMainAway() throws {
        // A separate store, so the card never sees the steps in between.
        let working = ItemStore(holding: library.root)
        working.open(library.root)
        guard let first = working.items.first else { return }
        let shelf = try library.create(name: library.name(for: Self.shelfName(after: first)))
        let holding = library.holding(for: shelf.id)
        do {
            didMoveItems(try working.moveItems(to: holding, using: moveItem))
        } catch {
            if ItemStore.itemIDs(in: holding).isEmpty {
                library.remove(shelf.id, sparingRetiredItems: false)
            }
            throw error
        }
    }

    private static func shelfName(after item: StoredItem) -> String {
        item.metadata.backingFileNames.isEmpty
            ? item.metadata.title
            : (item.metadata.title as NSString).deletingPathExtension
    }

    /// Open a saved shelf, or the main one for nil.
    func open(_ id: UUID?) {
        guard !isBusy() else { return }
        let shelf = library.shelves().first { $0.id == id }
        guard id == nil || shelf != nil else { return }
        show(shelf, keepsShelfUp: true)
        PerchLog.action("opened \(shelf == nil ? "the main" : "a saved") shelf, \(store.items.count) item(s)")
    }

    func renameOpenShelf() {
        guard let shelf = openShelf, !renameInPlace(),
              let name = prompts.newName(shelf.name),
              openShelf?.id == shelf.id else { return }
        renameOpenShelf(to: name)
    }

    func renameOpenShelf(to typed: String) {
        guard let openShelf else { return }
        rename(openShelf.id, to: typed)
    }

    /// Blank brings back the name the shelf gets from its first item.
    func rename(_ id: UUID, to typed: String) {
        guard let shelf = library.shelves().first(where: { $0.id == id }) else { return }
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            let items = id == openShelf?.id
                ? store.items : ItemStore.firstItems(1, in: library.holding(for: id))
            guard let first = items.first else { return }
            name = library.name(for: Self.shelfName(after: first), renaming: id)
        }
        guard name != shelf.name else { return }
        do {
            let renamed = try library.rename(shelf, to: name)
            if id == openShelf?.id {
                openShelf = renamed
                showTitle()
                didSwitch(false)
            }
            pileChanged()
        } catch {
            prompts.report("Shelf not renamed", error.localizedDescription)
        }
    }

    /// Put every file back where it came from. What can't go back moves to the main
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
                didMoveItems(try working.moveItems(to: library.root, using: moveItem))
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
        show(nil, keepsShelfUp: false, deletingOpenShelf: true)
    }

    /// Delete a shelf after asking. What is on it moves to the open shelf, or to the main
    /// one when the open shelf is the one deleted.
    func delete(_ id: UUID) {
        guard let shelf = library.shelves().first(where: { $0.id == id }), !isBusy() else { return }
        let open = openShelf
        let isOpen = id == open?.id
        let holding = library.holding(for: id)
        let destination = isOpen ? library.root : store.holding
        let destinationName = (isOpen ? nil : open?.name) ?? Self.mainMenuName
        let asked = ItemStore.itemIDs(in: holding)
        guard prompts.confirmsDelete(shelf.name, asked.count, destinationName),
              openShelf?.id == open?.id else { return }
        guard !isBusy(), Set(asked).isSuperset(of: ItemStore.itemIDs(in: holding)) else {
            prompts.report(
                "Shelf not deleted", "Something was still arriving on it. Check the shelf, then try again."
            )
            return
        }

        // A separate store, so the card never sees the steps in between.
        let working = ItemStore(holding: holding)
        working.open(holding)
        let count = working.items.count
        var problem: (title: String, detail: String)?
        do {
            if count > 0 {
                didMoveItems(try working.moveItems(to: destination, using: moveItem))
            }
            if working.unreadableItemCount > 0 {
                problem = ("Shelf kept", "Perch could not read some of its items, so they were left alone.")
            }
        } catch {
            NSLog("Perch could not empty the deleted shelf: \(error)")
            problem = ("Shelf not deleted", "Some items could not be moved, so they are still on this shelf.")
        }

        let isDeleted = problem == nil
        if isOpen {
            show(isDeleted ? nil : shelf, keepsShelfUp: !isDeleted, deletingOpenShelf: isDeleted)
        } else {
            if isDeleted {
                library.remove(id, sparingRetiredItems: store.hasRetiredItems(in: holding))
            }
            closedShelfPaths.removeValue(forKey: id)
            // The items were moved behind the open store's back.
            if count > 0 { store.open(destination) }
            pileChanged()
            if count > 0 { didSwitch(false) }
        }
        if let problem {
            prompts.report(problem.title, problem.detail)
        } else {
            PerchLog.action("deleted a saved shelf, \(count) item(s) moved")
        }
    }

    func deleteOpenShelf() {
        guard let openShelf else { return }
        delete(openShelf.id)
    }

    // MARK: Emptied shelves

    /// Emptying the open shelf removes it. The card then goes on with what is on Main.
    var showsMainOnceEmptied: Bool {
        openShelf != nil && store.unreadableItemCount == 0 && !ItemStore.firstItems(1, in: library.root).isEmpty
    }

    private var isOpenShelfEmptied: Bool {
        openShelf != nil && store.items.isEmpty && store.unreadableItemCount == 0
    }

    /// An empty shelf may still be waiting for a file or the result of a conversion.
    private func leaveOnceEmptied() {
        emptiedCheck?.cancel()
        emptiedCheck = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.isOpenShelfEmptied {
                if !self.isBusy() {
                    PerchLog.action("removed an emptied saved shelf")
                    self.isLeavingEmptied = true
                    self.show(nil, keepsShelfUp: false, deletingOpenShelf: true)
                    self.isLeavingEmptied = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    private func show(_ shelf: SavedShelf?, keepsShelfUp: Bool, deletingOpenShelf: Bool = false) {
        isShowingAnother = true
        defer { isShowingAnother = false }
        willSwitch(keepsShelfUp)
        let removed = deletingOpenShelf ? openShelf?.id : nil
        // What was on the open shelf, or on Main, may be new to the closed ones.
        closedShelfPaths.removeValue(forKey: openShelf?.id)
        closedShelfPaths.removeValue(forKey: nil)
        openShelf = shelf
        showTitle(leavingOut: removed)
        store.open(shelf.map { library.holding(for: $0.id) } ?? library.root)
        if let removed {
            library.remove(
                removed,
                sparingRetiredItems: store.hasRetiredItems(in: library.holding(for: removed))
            )
        }
        pileChanged()
        didSwitch(keepsShelfUp)
    }

    // MARK: Arrivals

    /// Where the files on the other shelves came from, so they are never offered as new.
    func pathsHeldByClosedShelves() -> Set<String> {
        let saved = library.shelves()
        guard !saved.isEmpty else { return [] }
        return ([nil] + saved.map(\.id)).filter { $0 != openShelf?.id }.reduce(into: []) { all, id in
            let paths = closedShelfPaths[id]
                ?? ItemStore.items(in: holding(for: id)).reduce(into: []) { $0.formUnion($1.sourcePaths) }
            closedShelfPaths[id] = paths
            all.formUnion(paths)
        }
    }
}
