import Combine
import Foundation

enum ItemStoreRenameError: Error, Equatable {
    case itemNotFound
    case requiresSingleBackingFile
    case invalidFilename
    case extensionChanged
    case backingFileMissing
}

/// In-memory ordered list of stored items plus the persistence facade over the
/// holding directory.
@MainActor
final class ItemStore: ObservableObject {
    @Published private(set) var items: [StoredItem] = []

    /// The most recently stashed item, briefly published so its row can flash an accent
    /// ring to confirm the drop landed. Cleared automatically after a short delay.
    @Published private(set) var justAddedItemID: UUID?

    /// The open shelf's folder.
    private(set) var holding: HoldingDirectory
    private var justAddedClearTask: Task<Void, Never>?
    private var retireDeletionTasks: [UUID: Task<Void, Never>] = [:]
    private var retiredItemDirectories: [UUID: URL] = [:]

    /// Item directories that exist on disk but could not be turned into rows this
    /// launch — an unreadable `meta.json`, or an `index.json` we could not parse at
    /// all. They are written back into `index.json` on every persist and are never
    /// swept, so a transient read failure can never escalate into permanent deletion
    /// of the user's files. A later launch that can read them adopts them as rows.
    private var protectedItemIDs: Set<UUID> = []

    /// True when `load()` could not fully reconcile the store against the index. While
    /// degraded, every destructive reconciliation path (the orphan sweep) is disabled.
    private(set) var isDegraded = false

    /// Fired with the URLs a return-to-origin actually restored, so the controller can
    /// silence them as recent-arrival offers (the shelf must never offer back a file
    /// the user just put down).
    var onFilesRestored: (([URL]) -> Void)?
    /// A failed drag-out put its item back on a shelf that isn't open.
    var onItemPutBackElsewhere: () -> Void = {}

    init(holding: HoldingDirectory) {
        self.holding = holding
    }

    /// Load items from `index.json` + each `meta.json`, then sweep leftover folders.
    ///
    /// Failures are contained rather than fatal: one damaged item must never cost the
    /// user the rest of the shelf. Anything that cannot be read becomes a *protected*
    /// ID (kept in the index, never swept) and puts the store into degraded mode.
    func load() throws {
        try ensureBaseDirectories()
        let contents = Self.read(holding)
        adopt(contents)
        if let error = contents.error { throw error }
        Self.sweepOrphans(in: holding, contents)
    }

    /// Show another shelf. Publishes `items` once, since an empty list in between would
    /// hide the card, and never sweeps: dragged-out items keep their folder for a while.
    func open(_ holding: HoldingDirectory) {
        self.holding = holding
        adopt(Self.read(holding))
    }

    private func adopt(_ contents: Contents) {
        protectedItemIDs = contents.protectedIDs
        isDegraded = contents.isDegraded
        items = contents.items
    }

    private struct Contents {
        var items: [StoredItem] = []
        /// Nil when there was no usable index.
        var indexedIDs: [UUID]?
        var protectedIDs: Set<UUID> = []
        var isDegraded = false
        var error: Error?
    }

    private static func read(_ holding: HoldingDirectory) -> Contents {
        var contents = Contents()
        guard FileManager.default.fileExists(atPath: holding.indexFile.path) else {
            // A missing index is not evidence that the item directories are garbage —
            // it is much more likely that the index write was lost. Protect whatever
            // is on disk so a later launch can still recover it.
            protectItemDirectories(in: holding, &contents, reason: "index.json is missing")
            return contents
        }

        let orderedIDs: [UUID]
        do {
            orderedIDs = try JSONDecoder().decode(
                [UUID].self,
                from: Data(contentsOf: holding.indexFile)
            )
        } catch {
            protectItemDirectories(in: holding, &contents, reason: "index.json is unreadable (\(error))")
            contents.error = error
            return contents
        }

        contents.indexedIDs = orderedIDs
        for id in orderedIDs {
            let itemDir = holding.itemDir(id)
            do {
                contents.items.append(try item(id, in: holding))
            } catch {
                // Only treat this as recoverable damage while the directory is still
                // there. An index entry whose directory is simply gone is stale
                // bookkeeping, not a file we could lose.
                if FileManager.default.fileExists(atPath: itemDir.path) {
                    contents.protectedIDs.insert(id)
                    NSLog("Perch could not read \(itemDir.path)/meta.json: \(error); preserving its files")
                }
            }
        }
        if !contents.protectedIDs.isEmpty {
            contents.isDegraded = true
            NSLog(
                "Perch loaded in degraded mode: \(contents.protectedIDs.count) unreadable item(s) preserved, orphan sweep skipped"
            )
        }
        return contents
    }

    private static func item(_ id: UUID, in holding: HoldingDirectory) throws -> StoredItem {
        let directory = holding.itemDir(id)
        let metadata = try JSONDecoder().decode(
            ItemMetadata.self,
            from: Data(contentsOf: directory.appendingPathComponent("meta.json", isDirectory: false))
        )
        return StoredItem(metadata: metadata, directoryURL: directory)
    }

    /// Enter degraded mode and adopt every `items/<uuid>/` directory as protected. Used
    /// when the index itself is unusable, so the directories survive to be recovered.
    private static func protectItemDirectories(
        in holding: HoldingDirectory,
        _ contents: inout Contents,
        reason: String
    ) {
        let onDiskIDs = itemDirectoryIDs(in: holding)
        guard !onDiskIDs.isEmpty else { return }
        contents.isDegraded = true
        contents.protectedIDs = onDiskIDs
        NSLog(
            "Perch loaded in degraded mode: \(reason); preserving \(onDiskIDs.count) item director(ies)"
        )
    }

    private static func itemDirectoryIDs(in holding: HoldingDirectory) -> Set<UUID> {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: holding.itemsDir,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else { return [] }
        return Set(entries.compactMap { UUID(uuidString: $0.lastPathComponent) })
    }

    // MARK: Shelves that are not open

    /// How many items the open shelf holds but could not read.
    var unreadableItemCount: Int { protectedItemIDs.count }

    static func items(in holding: HoldingDirectory) -> [StoredItem] {
        read(holding).items
    }

    /// The first items of a shelf, without reading the rest.
    static func firstItems(_ count: Int, in holding: HoldingDirectory) -> [StoredItem] {
        var found: [StoredItem] = []
        for id in itemIDs(in: holding) where found.count < count {
            if let item = try? item(id, in: holding) { found.append(item) }
        }
        return found
    }

    /// The items a shelf holds, in order: every indexed folder still on disk, or every
    /// folder on disk when the index is unusable.
    static func itemIDs(in holding: HoldingDirectory) -> [UUID] {
        let onDisk = itemDirectoryIDs(in: holding)
        guard let data = try? Data(contentsOf: holding.indexFile),
              let indexed = try? JSONDecoder().decode([UUID].self, from: data)
        else { return onDisk.sorted { $0.uuidString < $1.uuidString } }
        return indexed.filter(onDisk.contains)
    }

    /// Delete a shelf's leftover folders. Launch only; see `open(_:)`.
    static func sweepOrphans(in holding: HoldingDirectory) {
        sweepOrphans(in: holding, read(holding))
    }

    /// The current copy of an item that is listed on a shelf other than the open one.
    func itemOnClosedShelf(_ item: StoredItem) -> StoredItem? {
        let owner = HoldingDirectory(owningItemAt: item.directoryURL)
        guard !owner.isSameShelf(as: holding), Self.itemIDs(in: owner).contains(item.id) else {
            return nil
        }
        return Self.items(in: owner).first { $0.id == item.id }
    }

    /// Whether a shelf still has folders of items dragged out moments ago.
    func hasRetiredItems(in holding: HoldingDirectory) -> Bool {
        retiredItemDirectories.values.contains {
            HoldingDirectory(owningItemAt: $0).isSameShelf(as: holding)
        }
    }

    /// Move every item to another shelf's folder, in front of what it already holds.
    ///
    /// The destination's index is written first, so an interruption leaves each folder in
    /// one place and listed by the index beside it. A move that fails is undone and thrown.
    /// Returns where each item's folder went.
    @discardableResult
    func moveItems(
        to destination: HoldingDirectory,
        using move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    ) throws -> [URL: URL] {
        let moving = items
        let existing = Self.itemIDs(in: destination)
        try FileManager.default.createDirectory(at: destination.itemsDir, withIntermediateDirectories: true)
        try Self.writeIndex(moving.map(\.id) + existing, to: destination)

        var moved: [StoredItem] = []
        do {
            for item in moving {
                try move(item.directoryURL, destination.itemDir(item.id))
                moved.append(item)
            }
        } catch {
            for item in moved.reversed() {
                do {
                    try move(destination.itemDir(item.id), item.directoryURL)
                } catch {
                    NSLog("Perch could not move \(item.id.uuidString) back: \(error)")
                }
            }
            try? Self.writeIndex(Self.itemIDs(in: destination), to: destination)
            let remaining = moving.filter {
                FileManager.default.fileExists(atPath: $0.directoryURL.path)
            }
            if remaining.count != moving.count { items = remaining }
            persistIndexOrLogFailure()
            throw error
        }
        items = []
        persistIndexOrLogFailure()
        return Dictionary(uniqueKeysWithValues: moved.map { ($0.directoryURL, destination.itemDir($0.id)) })
    }

    /// Insert an item at `index` (nil = front) and update `index.json`.
    func insert(
        _ item: StoredItem,
        at index: Int?,
        animatesLanding: Bool = true
    ) {
        let insertionIndex = min(max(index ?? 0, 0), items.count)
        items.insert(item, at: insertionIndex)
        persistIndexOrLogFailure()
        if animatesLanding {
            flashJustAdded(item.id)
        }
    }

    /// Mark `id` as freshly stashed so its row pulses an accent ring, then clear it after
    /// a beat. A newer insert supersedes an in-flight flash.
    private func flashJustAdded(_ id: UUID) {
        justAddedItemID = id
        justAddedClearTask?.cancel()
        justAddedClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(70))
            guard !Task.isCancelled else { return }
            self?.justAddedItemID = nil
        }
    }

    /// Replace the display order with `ordered` (a permutation of the current items) and
    /// persist it. Used by drag-to-reorder.
    func setOrder(_ ordered: [StoredItem]) {
        guard ordered.count == items.count else { return }
        items = ordered
        persistIndexOrLogFailure()
    }

    /// Replace one visible item's immutable metadata snapshot without changing its
    /// position or index identity. Used when a timed-out file promise arrives late.
    @discardableResult
    func replace(_ item: StoredItem) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            return false
        }
        var updatedItems = items
        updatedItems[index] = item
        items = updatedItems
        return true
    }

    /// Swap a source row for a transformed item in one published update.
    @discardableResult
    func replace(_ source: StoredItem, with replacement: StoredItem) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == source.id }) else {
            return false
        }
        var updatedItems = items
        updatedItems[index] = replacement
        items = updatedItems

        do {
            try FileManager.default.removeItem(at: source.directoryURL)
        } catch CocoaError.fileNoSuchFile {
        } catch {
            NSLog("Perch failed to remove transformed source directory \(source.directoryURL.path): \(error)")
        }
        persistIndexOrLogFailure()
        return true
    }

    /// Collapse several source rows into one transformed result in a single published
    /// update. The result lands where an insert-after-anchor followed by source removal
    /// would have left it, without exposing that intermediate layout to the shelf.
    @discardableResult
    func replace(
        _ sources: [StoredItem],
        with replacement: StoredItem,
        after anchorItemID: UUID
    ) -> Bool {
        let requestedIDs = Set(sources.map(\.id))
        let removedItems = items.filter { requestedIDs.contains($0.id) }
        guard !removedItems.isEmpty else { return false }
        let removedIDs = Set(removedItems.map(\.id))
        let originalItems = items
        let anchorIndex = originalItems.firstIndex { $0.id == anchorItemID }
            ?? originalItems.lastIndex { removedIDs.contains($0.id) }
            ?? 0
        let insertionIndex = originalItems[...anchorIndex].reduce(into: 0) { count, item in
            if !removedIDs.contains(item.id) { count += 1 }
        }
        var updatedItems = originalItems.filter { !removedIDs.contains($0.id) }
        updatedItems.insert(replacement, at: min(insertionIndex, updatedItems.count))
        items = updatedItems

        for item in removedItems {
            do {
                try FileManager.default.removeItem(at: item.directoryURL)
            } catch CocoaError.fileNoSuchFile {
            } catch {
                NSLog(
                    "Perch failed to remove transformed source directory "
                        + "\(item.directoryURL.path): \(error)"
                )
            }
        }
        persistIndexOrLogFailure()
        return true
    }

    /// Rename a one-file shelf item in place and atomically persist its updated
    /// metadata. Name collisions are uniquified instead of overwriting another file.
    @discardableResult
    func renameSingleBackingFile(
        of item: StoredItem,
        to proposedFilename: String
    ) throws -> StoredItem {
        guard let itemIndex = items.firstIndex(where: { $0.id == item.id }) else {
            throw ItemStoreRenameError.itemNotFound
        }
        guard item.metadata.backingFileNames.count == 1,
              let oldFilename = item.metadata.backingFileNames.first
        else {
            throw ItemStoreRenameError.requiresSingleBackingFile
        }

        let trimmedFilename = proposedFilename.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !trimmedFilename.isEmpty,
              trimmedFilename != ".",
              trimmedFilename != "..",
              (trimmedFilename as NSString).lastPathComponent == trimmedFilename
        else {
            throw ItemStoreRenameError.invalidFilename
        }

        let oldExtension = (oldFilename as NSString).pathExtension
        let newExtension = (trimmedFilename as NSString).pathExtension
        guard !oldExtension.isEmpty,
              oldExtension.caseInsensitiveCompare(newExtension) == .orderedSame
        else {
            throw ItemStoreRenameError.extensionChanged
        }

        let filesDirectory = item.directoryURL.appendingPathComponent("files", isDirectory: true)
        let isReferencedFile = item.isReferencedFile(named: oldFilename)
        let sourceURL = isReferencedFile
            ? item.backingFileURLs()[0]
            : filesDirectory.appendingPathComponent(oldFilename, isDirectory: false)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw ItemStoreRenameError.backingFileMissing
        }

        let proposedURL = filesDirectory.appendingPathComponent(
            trimmedFilename,
            isDirectory: false
        )
        // A case-only rename on a case-insensitive volume names the *same* file, so
        // the collision check must not treat the file as blocking itself (which would
        // silently hand back `Photo-2.png` for `photo.png` → `Photo.png`).
        let destinationURL: URL
        let finalFilename: String
        if isReferencedFile {
            destinationURL = sourceURL
            finalFilename = trimmedFilename
        } else {
            destinationURL = Self.refersToSameFile(proposedURL, sourceURL)
                ? proposedURL
                : nonClobberingURL(for: proposedURL, fileManager: .default)
            finalFilename = destinationURL.lastPathComponent
        }

        var metadata = item.metadata
        metadata.backingFileNames = [finalFilename]
        metadata.title = finalFilename
        if var originPaths = metadata.originPaths,
           let originPath = originPaths.removeValue(forKey: oldFilename) {
            originPaths[finalFilename] = originPath
            metadata.originPaths = originPaths
        }
        if var referencedFiles = metadata.referencedFiles,
           let reference = referencedFiles.removeValue(forKey: oldFilename) {
            referencedFiles[finalFilename] = reference
            metadata.referencedFiles = referencedFiles
        }

        let metadataURL = item.directoryURL.appendingPathComponent(
            "meta.json",
            isDirectory: false
        )
        var movedFile = false
        do {
            if !isReferencedFile {
                try Self.moveBackingFile(from: sourceURL, to: destinationURL)
                movedFile = true
            }
            try JSONEncoder().encode(metadata).write(to: metadataURL, options: .atomic)
        } catch {
            if movedFile {
                try? Self.moveBackingFile(from: destinationURL, to: sourceURL)
            }
            throw error
        }

        let renamedItem = StoredItem(
            metadata: metadata,
            directoryURL: item.directoryURL
        )
        var updatedItems = items
        updatedItems[itemIndex] = renamedItem
        items = updatedItems
        return renamedItem
    }

    /// Put an item's backing files back where they were taken from, then remove the
    /// item from the shelf. Files with no recorded origin (clippings, promise-backed
    /// files, copy fallbacks) have nowhere to return to, so the item is just removed.
    /// Never overwrites: a name clash at the destination is uniquified. A file that could
    /// not be moved back (its drive is gone, say) keeps its item on the shelf: Perch holds
    /// the only copy. Returns the URLs successfully restored.
    @discardableResult
    func returnToOrigin(_ item: StoredItem) -> [URL] {
        return returnToOrigin([item])
    }

    /// Return a selection as one store mutation so observers never see partially
    /// removed batches and resize the shelf once per row.
    ///
    /// `keepingUnreturnable` also keeps items with nowhere to go back to, which are
    /// otherwise removed.
    @discardableResult
    func returnToOrigin(_ items: [StoredItem], keepingUnreturnable: Bool = false) -> [URL] {
        var restored: [URL] = []
        var finished: [StoredItem] = []
        for item in items {
            let outcome = restoreBackingFiles(of: item)
            restored += outcome.restored
            if outcome.failed
                || (keepingUnreturnable && hasUnreturnableContent(item, returned: outcome.returnedNames)) {
                dropReturnedFiles(outcome.returnedNames, from: item)
            } else {
                finished.append(item)
            }
        }
        if !finished.isEmpty {
            remove(finished)
        }
        if !restored.isEmpty {
            onFilesRestored?(restored)
        }
        return restored
    }

    /// Put a selection's backing files into `folder` and take the filed items off the
    /// shelf. Owned files move; referenced files copy so their originals stay in place.
    /// Never overwrites: a name clash at the destination is uniquified.
    ///
    /// Unlike `returnToOrigin`, an item is only removed once every one of its files
    /// arrived. A file Perch could not move stays in the holding directory with its row
    /// still on the shelf, rather than being deleted along with the item.
    @discardableResult
    func fileItems(_ items: [StoredItem], into folder: URL) -> [URL] {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            NSLog("Perch could not open \(folder.path) to file items: \(error)")
            return []
        }

        var filedURLs: [URL] = []
        var filedItems: [StoredItem] = []

        for item in items {
            let sources = Array(zip(
                item.metadata.backingFileNames,
                item.backingFileURLs()
            )).filter {
                fileManager.fileExists(atPath: $0.1.path)
            }
            guard !sources.isEmpty,
                  sources.count == item.metadata.backingFileNames.count else { continue }

            var movedEverySource = true
            for (fileName, source) in sources {
                let destination = nonClobberingURL(
                    for: folder.appendingPathComponent(
                        fileName,
                        isDirectory: false
                    ),
                    fileManager: fileManager
                )
                do {
                    if item.isReferencedFile(named: fileName) {
                        try fileManager.copyItem(at: source, to: destination)
                    } else {
                        try fileManager.moveItem(at: source, to: destination)
                    }
                    filedURLs.append(destination)
                } catch {
                    NSLog(
                        "Perch could not file \(source.lastPathComponent) into \(folder.path): \(error)"
                    )
                    movedEverySource = false
                    break
                }
            }
            if movedEverySource {
                filedItems.append(item)
            }
        }

        if !filedItems.isEmpty {
            remove(filedItems)
        }
        if !filedURLs.isEmpty {
            // Filing into a watched folder (Downloads, Desktop) must not bounce the file
            // straight back onto the shelf as a fresh arrival ghost.
            onFilesRestored?(filedURLs)
        }
        return filedURLs
    }

    /// A clipping, or a file Perch holds with no recorded origin.
    private func hasUnreturnableContent(_ item: StoredItem, returned: Set<String>) -> Bool {
        guard !item.metadata.backingFileNames.isEmpty else { return true }
        return zip(item.metadata.backingFileNames, item.backingFileURLs()).contains { name, url in
            !returned.contains(name) && !item.isReferencedFile(named: name)
                && FileManager.default.fileExists(atPath: url.path)
        }
    }

    private struct ReturnOutcome {
        var restored: [URL] = []
        var returnedNames: Set<String> = []
        var failed = false
    }

    private func restoreBackingFiles(of item: StoredItem) -> ReturnOutcome {
        var outcome = ReturnOutcome()
        guard let origins = item.metadata.originPaths, !origins.isEmpty else { return outcome }
        let fileManager = FileManager.default
        let filesDir = item.directoryURL.appendingPathComponent("files", isDirectory: true)

        for (fileName, originPath) in origins {
            let source = filesDir.appendingPathComponent(fileName, isDirectory: false)
            guard fileManager.fileExists(atPath: source.path) else { continue }

            let originURL = URL(fileURLWithPath: originPath)
            do {
                try fileManager.createDirectory(
                    at: originURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let destination = nonClobberingURL(for: originURL, fileManager: fileManager)
                try fileManager.moveItem(at: source, to: destination)
                outcome.restored.append(destination)
                outcome.returnedNames.insert(fileName)
            } catch {
                NSLog("Perch could not return \(fileName) to \(originPath): \(error)")
                outcome.failed = true
            }
        }
        return outcome
    }

    /// Rewrite an item that stays on the shelf so it no longer lists files that went back.
    private func dropReturnedFiles(_ names: Set<String>, from item: StoredItem) {
        guard !names.isEmpty else { return }
        var metadata = item.metadata
        metadata.backingFileNames.removeAll { names.contains($0) }
        metadata.originPaths = metadata.originPaths?.filter { !names.contains($0.key) }
        if names.contains(metadata.title), let firstLeft = metadata.backingFileNames.first {
            metadata.title = firstLeft
        }
        do {
            try JSONEncoder().encode(metadata).write(
                to: item.directoryURL.appendingPathComponent("meta.json", isDirectory: false),
                options: .atomic
            )
        } catch {
            NSLog("Perch could not update \(item.id.uuidString) after a partial return: \(error)")
        }
        replace(StoredItem(metadata: metadata, directoryURL: item.directoryURL))
    }

    /// Whether two URLs name the same file on disk — true for a case-only difference
    /// on a case-insensitive volume, false when either side does not exist.
    private static func refersToSameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsID = try? lhs.resourceValues(
            forKeys: [.fileResourceIdentifierKey]
        ).fileResourceIdentifier,
        let rhsID = try? rhs.resourceValues(
            forKeys: [.fileResourceIdentifierKey]
        ).fileResourceIdentifier
        else { return false }
        return lhsID.isEqual(rhsID)
    }

    /// Rename a file inside an item's `files/` directory. `moveItem` refuses a
    /// case-only rename on a case-insensitive volume (it sees the destination as an
    /// existing file), so that case goes through a temporary name.
    private static func moveBackingFile(from source: URL, to destination: URL) throws {
        guard source.path != destination.path else { return }
        guard refersToSameFile(source, destination) else {
            try FileManager.default.moveItem(at: source, to: destination)
            return
        }

        let temporaryURL = source
            .deletingLastPathComponent()
            .appendingPathComponent("perch-rename-\(UUID().uuidString)", isDirectory: false)
        try FileManager.default.moveItem(at: source, to: temporaryURL)
        do {
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
        } catch {
            try? FileManager.default.moveItem(at: temporaryURL, to: source)
            throw error
        }
    }

    /// `url` if it's free, otherwise the same name with a `-2`, `-3`, … suffix.
    nonisolated static func nonClobberingURL(
        for url: URL,
        fileManager: FileManager = .default
    ) -> URL {
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var suffix = 2
        while true {
            let name = ext.isEmpty ? "\(base)-\(suffix)" : "\(base)-\(suffix).\(ext)"
            let candidate = directory.appendingPathComponent(name, isDirectory: false)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            suffix += 1
        }
    }

    private func nonClobberingURL(for url: URL, fileManager: FileManager) -> URL {
        Self.nonClobberingURL(for: url, fileManager: fileManager)
    }

    /// Remove a vended item from the shelf but leave its `items/<uuid>/` directory on
    /// disk: the drag pasteboard's concrete file URL (and any not-yet-called-in file
    /// promise) points into it, and destinations like Messages read the dropped file
    /// well after the drop lands. The orphaned directory is deleted after a generous
    /// grace period; `load()` sweeps any leftovers on the next launch.
    func retire(_ item: StoredItem) {
        items.removeAll { $0.id == item.id }
        persistIndexOrLogFailure()

        let directoryURL = item.directoryURL
        let id = item.id
        retiredItemDirectories[id] = directoryURL
        retireDeletionTasks[id]?.cancel()
        retireDeletionTasks[id] = Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(for: .seconds(15 * 60))
            guard !Task.isCancelled else { return }
            guard let self else {
                try? FileManager.default.removeItem(at: directoryURL)
                return
            }
            await self.completeRetireDeletion(of: id, at: directoryURL)
        }
    }

    /// Delete a retired item's directory once the grace period elapses. Runs on the
    /// main actor so it serializes against `unretire`: an unretire whose `cancel()`
    /// lands after the sleep already finished would otherwise race the deletion and
    /// destroy the backing directory of a row it just restored to the shelf.
    private func completeRetireDeletion(of id: UUID, at directoryURL: URL) {
        guard !Task.isCancelled, !items.contains(where: { $0.id == id }) else { return }
        retireDeletionTasks[id] = nil
        retiredItemDirectories[id] = nil
        try? FileManager.default.removeItem(at: directoryURL)
    }

    /// Put a retired item back on the shelf: the destination accepted the drop but then
    /// failed to take delivery (e.g. its promise write was denied), so the vend never
    /// actually happened. Cancels the pending grace-period deletion.
    func unretire(_ item: StoredItem) {
        retireDeletionTasks[item.id]?.cancel()
        retireDeletionTasks[item.id] = nil
        retiredItemDirectories[item.id] = nil
        guard !items.contains(where: { $0.id == item.id }),
              FileManager.default.fileExists(atPath: item.directoryURL.path) else { return }
        let owner = HoldingDirectory(owningItemAt: item.directoryURL)
        guard owner.isSameShelf(as: holding) else {
            // Another shelf was opened since; the item goes back to the one it left, which
            // comes back too if it was removed meanwhile.
            let others = Self.itemIDs(in: owner).filter { $0 != item.id }
            do {
                try Self.writeIndex([item.id] + others, to: owner)
                try? FileManager.default.removeItem(at: owner.removedMarker)
                onItemPutBackElsewhere()
            } catch {
                NSLog("Perch could not put \(item.id.uuidString) back on its shelf: \(error)")
            }
            return
        }
        insert(item, at: nil)
    }

    /// Delete `items/<uuid>/` directories that are not in the index — left behind by
    /// `retire(_:)` when the app quit before the grace period elapsed.
    private static func sweepOrphans(in holding: HoldingDirectory, _ contents: Contents) {
        // Never reconcile destructively against an index we could not fully resolve.
        guard !contents.isDegraded, let indexedIDs = contents.indexedIDs else { return }
        for id in itemDirectoryIDs(in: holding).subtracting(indexedIDs) {
            try? FileManager.default.removeItem(at: holding.itemDir(id))
        }
    }

    /// Remove an item and delete its `items/<uuid>/` directory.
    func remove(_ item: StoredItem) {
        remove([item])
    }

    /// Permanently remove several items in one published update.
    func remove(_ removedItems: [StoredItem]) {
        let removedIDs = Set(removedItems.map(\.id))
        items.removeAll { removedIDs.contains($0.id) }

        for item in removedItems {
            do {
                try FileManager.default.removeItem(at: item.directoryURL)
            } catch CocoaError.fileNoSuchFile {
                // Already absent; the in-memory order and index still need updating.
            } catch {
                NSLog("Perch failed to remove item directory \(item.directoryURL.path): \(error)")
            }
        }

        persistIndexOrLogFailure()
    }

    /// Create a fresh `items/<uuid>/{reps,files}` directory and return its id + url.
    func newItemDirectory() -> (id: UUID, url: URL) {
        let id = UUID()
        let itemDir = holding.itemDir(id)

        do {
            try FileManager.default.createDirectory(
                at: itemDir.appendingPathComponent("reps", isDirectory: true),
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: itemDir.appendingPathComponent("files", isDirectory: true),
                withIntermediateDirectories: true
            )
        } catch {
            preconditionFailure("Perch failed to create item directory \(itemDir.path): \(error)")
        }

        return (id, itemDir)
    }

    private func ensureBaseDirectories() throws {
        try FileManager.default.createDirectory(at: holding.itemsDir, withIntermediateDirectories: true)
    }

    private func persistIndex() throws {
        try ensureBaseDirectories()
        try Self.writeIndex(persistableOrderedIDs(), to: holding)
    }

    private static func writeIndex(_ ids: [UUID], to holding: HoldingDirectory) throws {
        try JSONEncoder().encode(ids).write(to: holding.indexFile, options: .atomic)
    }

    /// The rows in display order, followed by any protected IDs whose directory is
    /// still on disk. Rewriting the index without the protected IDs is what turns a
    /// one-launch read failure into permanent deletion on the launch after that, so
    /// they ride along in every write until they are either recovered or deleted.
    private func persistableOrderedIDs() -> [UUID] {
        let liveIDs = Set(items.map(\.id))
        let preserved = protectedItemIDs
            .subtracting(liveIDs)
            .filter { FileManager.default.fileExists(atPath: holding.itemDir($0).path) }
        return items.map(\.id) + preserved.sorted { $0.uuidString < $1.uuidString }
    }

    private func persistIndexOrLogFailure() {
        do {
            try persistIndex()
        } catch {
            NSLog("Perch failed to persist index.json: \(error)")
        }
    }
}
