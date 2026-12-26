import AppKit
import ClipboardCore
import ImageIO
import UniformTypeIdentifiers

/// Everything clipboard history does, behind one optional reference, like
/// `SmartPerchFeature`: while the switch is off this is never built, so nothing polls the
/// pasteboard, no database is opened and no hotkey is held.
@MainActor
final class ClipboardFeature {
    let panelModel = ClipboardPanelModel()
    /// Puts a clip on the shelf, moving its files instead of copying them when the flag is
    /// set. Returns false when it couldn't.
    var onPin: ((NSPasteboard, Bool) -> Bool)?

    private let store: ClipStore
    private let shelfFilesDirectory: URL?
    private let pasteboard: NSPasteboard
    private let watcher: PasteboardWatcher
    private lazy var panel = ClipboardPanelController(model: panelModel)
    private var hotKey: GlobalHotKey?
    private let queue = DispatchQueue(label: "com.maximilianreich.perch.clipboard", qos: .utility)

    init?(
        databaseURL: URL,
        shelfFilesDirectory: URL? = nil,
        limit: Int = ClipStore.defaultLimit,
        pasteboard: NSPasteboard = .general
    ) {
        self.shelfFilesDirectory = shelfFilesDirectory
        self.pasteboard = pasteboard
        watcher = PasteboardWatcher(pasteboard: pasteboard)
        do {
            store = try ClipStore(databaseURL: databaseURL, limit: limit)
        } catch {
            NSLog("Perch could not open the clipboard history: \(error)")
            return nil
        }

        panelModel.onChoose = { [weak self] clip in self?.restore(clip) }
        panelModel.onDelete = { [weak self] clip in self?.delete(clip) }
        panelModel.onPin = { [weak self] clip in self?.pin(clip) ?? false }
        panel.onDrop = { [weak self] items in self?.addToHistory(items) ?? false }
        watcher.onCopy = { [weak self] items, source in self?.record(items, source: source) }
        refresh()
        watcher.start()
    }

    /// Returns false when macOS refuses the shortcut.
    @discardableResult
    func registerHotKey(_ combo: KeyCombo) -> Bool {
        hotKey?.invalidate()
        hotKey = GlobalHotKey(combo: combo) { [weak self] in
            MainActor.assumeIsolated {
                self?.poll()
                self?.dropDeadShelfClips()
                self?.panel.toggle()
            }
        }
        return hotKey != nil
    }

    func unregisterHotKey() {
        hotKey?.invalidate()
        hotKey = nil
    }

    /// Looks for a new copy now instead of at the next tick.
    func poll() {
        watcher.poll()
    }

    /// Call right after Perch writes to the pasteboard.
    func noteOwnWrite() {
        watcher.noteOwnWrite()
    }

    /// Puts shelf items at the top of the history as one clip, without touching the
    /// clipboard. Returns false when they have nothing to paste.
    @discardableResult
    func addToHistory(_ items: [StoredItem]) -> Bool {
        let copies = ShelfClipboard.pasteboardItems(for: items).map(ClipPasteboardItem.init)
        guard !copies.isEmpty else { return false }
        record(copies, source: nil)
        return true
    }

    /// A file copied off the shelf lives in Perch's own folder, so its clip has nothing left
    /// to paste once the item is gone.
    func dropDeadShelfClips() {
        guard let folder = shelfFilesDirectory.map({ $0.path + "/" }) else { return }
        let clips = queue.sync { try? store.recent() } ?? []
        let dead = clips.filter { clip in
            clip.filePaths.contains { $0.hasPrefix(folder) && !FileManager.default.fileExists(atPath: $0) }
        }
        guard !dead.isEmpty else { return }
        queue.sync { for clip in dead { try? store.delete(id: clip.id) } }
        refresh()
    }

    /// Whether Perch wrote what is on the clipboard now.
    var ownsClipboard: Bool { watcher.isOwnWrite }

    /// Keeps clips of files on the shelf working after their folders moved. `rewrite`
    /// updates the clipboard itself, and returns whether it did.
    func shelfItemsMoved(_ moves: FolderMoves, rewrite: () -> Bool = { false }) {
        poll()
        if rewrite() { watcher.skipOwnWrite() }
        queue.sync {
            do {
                try store.follow(moves)
            } catch {
                NSLog("Perch could not update the clipboard history: \(error)")
            }
        }
        refresh()
    }

    func setHistoryLimit(_ limit: Int) throws {
        try queue.sync { try store.setLimit(limit) }
        refresh()
    }

    func clearHistory() throws {
        try queue.sync { try store.deleteAll() }
        refresh()
    }

    func shutDown() {
        watcher.stop()
        unregisterHotKey()
        panel.hide()
        queue.sync {}
    }

    private func record(_ items: [ClipPasteboardItem], source: String?) {
        let store = store
        queue.async { [weak self] in
            guard var capture = ClipCapturePolicy.capture(items) else { return }
            if capture.kind == .image {
                let image = Self.imageData(in: capture.representations)
                capture.thumbnail = image.flatMap(Self.thumbnail(for:))
                if let size = image.flatMap(Self.pixelSize(of:)) {
                    capture.title = "Image \(size.width)×\(size.height)"
                }
            }
            do {
                try store.record(capture, sourceBundleID: source, at: Date())
            } catch {
                NSLog("Perch could not save a clip: \(error)")
                return
            }
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    private func refresh() {
        let clips = queue.sync { try? store.recent() }
        panelModel.update(clips: clips ?? [])
    }

    private func restore(_ clip: ClipSummary) {
        let items = Self.pasteboardItems(for: representations(of: clip))
        guard !items.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(items)
        watcher.noteOwnWrite()
        panel.hide()
    }

    private func pin(_ clip: ClipSummary) -> Bool {
        let representations = representations(of: clip)
            .filter { !NSPasteboard.PasteboardType($0.type).isFilePromiseControlType }
        let imageFile = clip.kind == .image ? Self.writeImageFile(named: clip.title, from: representations) : nil
        defer { if let imageFile { try? FileManager.default.removeItem(at: imageFile.deletingLastPathComponent()) } }

        let items = imageFile.map { [ShelfClipboard.pasteboardItem(forFile: $0)] }
            ?? Self.pasteboardItems(for: representations).filter { item in
                guard let url = item.string(forType: .fileURL).flatMap(URL.init(string:)) else { return true }
                return FileManager.default.fileExists(atPath: url.path)
            }
        guard !items.isEmpty else { return false }

        let pinboard = NSPasteboard(name: .init("Perch.Pin.\(UUID().uuidString)"))
        defer { pinboard.releaseGlobally() }
        pinboard.clearContents()
        return pinboard.writeObjects(items) && onPin?(pinboard, imageFile != nil) ?? false
    }

    private func representations(of clip: ClipSummary) -> [ClipRepresentation] {
        queue.sync { try? store.representations(for: clip.id) } ?? []
    }

    private static func pasteboardItems(for representations: [ClipRepresentation]) -> [NSPasteboardItem] {
        var items: [Int: NSPasteboardItem] = [:]
        for representation in representations {
            let item = items[representation.itemIndex] ?? NSPasteboardItem()
            item.setData(representation.data, forType: NSPasteboard.PasteboardType(representation.type))
            items[representation.itemIndex] = item
        }
        return items.keys.sorted().compactMap { items[$0] }
    }

    /// The shelf drags out and converts files, not bare image data, so a pinned image
    /// becomes one, in a temporary folder of its own.
    private static func writeImageFile(named title: String, from representations: [ClipRepresentation]) -> URL? {
        guard let image = ClipCapturePolicy.imageTypes.lazy.compactMap({ type in
            representations.first { $0.type == type }
        }).first, let fileExtension = UTType(image.type)?.preferredFilenameExtension else { return nil }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Perch.Pin.\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("\(title).\(fileExtension)", isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try image.data.write(to: file)
            return file
        } catch {
            NSLog("Perch could not write a pinned image: \(error)")
            return nil
        }
    }

    private func delete(_ clip: ClipSummary) {
        queue.sync { try? store.delete(id: clip.id) }
        refresh()
    }

    nonisolated private static func imageData(in representations: [ClipRepresentation]) -> Data? {
        ClipCapturePolicy.imageTypes.lazy.compactMap { type in
            representations.first { $0.type == type }?.data
        }.first
    }

    nonisolated private static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }

    nonisolated private static func thumbnail(for image: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 96
            ] as CFDictionary)
        else { return nil }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.png.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(destination, thumbnail, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
