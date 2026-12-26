import AppKit
import ClipboardCore

/// Shelf items as the clipboard sees them: files as file URLs, clippings as the data they
/// were dropped with.
@MainActor
enum ShelfClipboard {
    static func pasteboardItems(for items: [StoredItem]) -> [NSPasteboardItem] {
        items.flatMap { item -> [NSPasteboardItem] in
            if !item.metadata.backingFileNames.isEmpty {
                return item.backingFileURLs()
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
                    .map(pasteboardItem(forFile:))
            }
            let clipping = NSPasteboardItem()
            for record in item.metadata.representations {
                let type = NSPasteboard.PasteboardType(record.typeIdentifier)
                guard !type.isContextBoundSourceType, !type.isFilePromiseControlType,
                      let data = item.data(forType: type) else { continue }
                clipping.setData(data, forType: type)
            }
            return clipping.types.isEmpty ? [] : [clipping]
        }
    }

    static func pasteboardItem(forFile url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        return item
    }

    /// Returns false, leaving the pasteboard alone, when the items have nothing to copy.
    static func copy(_ items: [StoredItem], to pasteboard: NSPasteboard) -> Bool {
        let copies = pasteboardItems(for: items)
        guard !copies.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(copies)
    }

    /// Points copied files in moved folders at their new place. Returns false, leaving the
    /// pasteboard alone, when none of them moved.
    static func follow(_ moves: FolderMoves, on pasteboard: NSPasteboard) -> Bool {
        var changed = false
        let copies = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types where ClipCapturePolicy.isStoredType(type.rawValue) {
                guard var data = item.data(forType: type) else { continue }
                if type == .fileURL, let moved = moves.newPlace(ofFileURLData: data) {
                    data = moved
                    changed = true
                }
                copy.setData(data, forType: type)
            }
            return copy
        }
        guard changed else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(copies)
    }
}

extension ClipPasteboardItem {
    init(_ item: NSPasteboardItem) {
        var data: [String: Data] = [:]
        for type in item.types where ClipCapturePolicy.isStoredType(type.rawValue) {
            data[type.rawValue] = item.data(forType: type)
        }
        self.init(types: item.types.map(\.rawValue), data: data)
    }
}
