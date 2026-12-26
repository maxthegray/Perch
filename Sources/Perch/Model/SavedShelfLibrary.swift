import Foundation

/// A shelf set aside with everything on it.
struct SavedShelf: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    let createdAt: Date
}

/// The open shelf, as the card shows it.
struct ShelfTitle: Equatable {
    /// Main puts itself away and starts over, and every other shelf goes back to Main. With
    /// nothing on Main to go back to, both come to the same: this shelf is put away.
    enum Button {
        case newShelf, main
    }

    /// Empty for the main shelf.
    var name: String
    var isMain: Bool
    var offersNew: Bool
    /// Whether Main is worth going back to.
    var hasMain = true

    var canRename: Bool { !isMain }

    /// An empty main shelf already is a new one.
    func button(isEmpty: Bool) -> Button? {
        guard isMain else { return hasMain ? .main : .newShelf }
        return offersNew && !isEmpty ? .newShelf : nil
    }
}

/// The saved shelves on disk, under `shelves/<uuid>/`. Knows nothing about which shelf is
/// open; see `SavedShelvesCoordinator`.
@MainActor
final class SavedShelfLibrary {
    /// The main shelf's folder, which holds the saved ones.
    let root: HoldingDirectory

    init(root: HoldingDirectory) {
        self.root = root
    }

    func holding(for id: UUID) -> HoldingDirectory {
        root.shelf(id)
    }

    /// Newest first.
    func shelves() -> [SavedShelf] {
        shelfFolderIDs()
            .filter { !FileManager.default.fileExists(atPath: holding(for: $0).removedMarker.path) }
            .map(shelf)
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// What a shelf is called until the user renames it: its first item's title, or that
    /// and a number. `renaming` is the shelf being named, whose own name isn't taken.
    func name(for title: String?, renaming id: UUID? = nil) -> String {
        let line = title?.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)[0]
        let short = (line ?? "").prefix(40).trimmingCharacters(in: .whitespaces)
        let name = short.isEmpty ? "Shelf" : short
        let taken = Set(shelves().filter { $0.id != id }.map(\.name))
        return (1...).lazy
            .map { $0 == 1 ? name : "\(name) \($0)" }
            .first { !taken.contains($0) }!
    }

    func create(name: String, createdAt: Date = Date()) throws -> SavedShelf {
        let shelf = SavedShelf(id: UUID(), name: name, createdAt: createdAt)
        let holding = holding(for: shelf.id)
        try FileManager.default.createDirectory(at: holding.itemsDir, withIntermediateDirectories: true)
        try write(shelf)
        return shelf
    }

    func rename(_ shelf: SavedShelf, to name: String) throws -> SavedShelf {
        var renamed = shelf
        renamed.name = name
        try write(renamed)
        return renamed
    }

    /// Delete a shelf and everything on it. `sparing` keeps the folders of items that were
    /// just dragged out, which destinations may still be reading, until the next launch.
    func remove(_ id: UUID, sparingRetiredItems sparing: Bool) {
        let holding = holding(for: id)
        do {
            guard sparing else {
                try FileManager.default.removeItem(at: holding.root)
                return
            }
            try Data().write(to: holding.removedMarker)
            for item in ItemStore.itemIDs(in: holding) {
                try FileManager.default.removeItem(at: holding.itemDir(item))
            }
        } catch {
            NSLog("Perch could not remove saved shelf \(id.uuidString): \(error)")
        }
    }

    /// Finish removals, sweep the folders of items dragged out before the last quit, and drop
    /// shelves with nothing on them: emptied just before the quit, or never filled by a save
    /// that was cut short.
    func cleanUpAtLaunch() {
        for id in shelfFolderIDs() {
            let holding = holding(for: id)
            if !FileManager.default.fileExists(atPath: holding.removedMarker.path) {
                ItemStore.sweepOrphans(in: holding)
                guard hasNoItemFolders(holding) else { continue }
            }
            try? FileManager.default.removeItem(at: holding.root)
        }
    }

    private func hasNoItemFolders(_ holding: HoldingDirectory) -> Bool {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: holding.itemsDir.path)
                .allSatisfy { $0 == ".DS_Store" }
        } catch {
            return !FileManager.default.fileExists(atPath: holding.itemsDir.path)
        }
    }

    private func shelfFolderIDs() -> [UUID] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: root.shelvesDir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )) ?? []
        return entries.compactMap { UUID(uuidString: $0.lastPathComponent) }
    }

    private func shelf(_ id: UUID) -> SavedShelf {
        let holding = holding(for: id)
        if let data = try? Data(contentsOf: holding.shelfFile),
           let shelf = try? JSONDecoder().decode(SavedShelf.self, from: data), shelf.id == id {
            return shelf
        }
        let created = try? holding.root.resourceValues(forKeys: [.creationDateKey]).creationDate
        return SavedShelf(id: id, name: "Unnamed Shelf", createdAt: created ?? .distantPast)
    }

    private func write(_ shelf: SavedShelf) throws {
        try JSONEncoder().encode(shelf).write(to: holding(for: shelf.id).shelfFile, options: .atomic)
    }
}
