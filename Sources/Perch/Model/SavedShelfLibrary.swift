import Foundation

/// A shelf set aside with everything on it.
struct SavedShelf: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    let createdAt: Date
}

/// The name line at the top of the card.
struct ShelfTitle: Equatable {
    var name: String
    var canRename: Bool
}

/// The saved shelves on disk, under `shelves/<uuid>/`. Knows nothing about which shelf is
/// open; see `SavedShelvesCoordinator`.
@MainActor
final class SavedShelfLibrary {
    /// The normal shelf's folder, which holds the saved ones.
    let root: HoldingDirectory

    init(root: HoldingDirectory) {
        self.root = root
    }

    static func defaultName(itemCount: Int, date: Date) -> String {
        let day = date.formatted(.dateTime.month(.abbreviated).day())
        return "\(itemCount) \(itemCount == 1 ? "item" : "items"), \(day)"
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

    /// Finish removals, drop shelves a save created but never moved anything into, and
    /// sweep the folders of items dragged out before the last quit.
    func cleanUpAtLaunch() {
        for id in shelfFolderIDs() {
            let holding = holding(for: id)
            if FileManager.default.fileExists(atPath: holding.removedMarker.path) || wasNeverFilled(holding) {
                try? FileManager.default.removeItem(at: holding.root)
            } else {
                ItemStore.sweepOrphans(in: holding)
            }
        }
    }

    /// An emptied shelf has an empty index. One with no index, or an index of items that
    /// aren't there, comes from a save that stopped before its first move.
    private func wasNeverFilled(_ holding: HoldingDirectory) -> Bool {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: holding.itemsDir.path)) ?? []
        guard folders.isEmpty else { return false }
        guard let data = try? Data(contentsOf: holding.indexFile) else { return true }
        return (try? JSONDecoder().decode([UUID].self, from: data))?.isEmpty == false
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
