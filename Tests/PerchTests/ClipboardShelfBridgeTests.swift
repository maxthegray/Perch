import AppKit
import ClipboardCore
import XCTest
@testable import Perch

/// Clips pinned onto the shelf, and shelf items put into the clipboard history.
@MainActor
final class ClipboardShelfBridgeTests: XCTestCase {
    private var root: URL!
    private var holding: HoldingDirectory!
    private var store: ItemStore!
    private var pasteboard: NSPasteboard!
    private var feature: ClipboardFeature!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipboardShelfBridgeTests-\(UUID().uuidString)", isDirectory: true)
        holding = HoldingDirectory(root: root.appendingPathComponent("Perch", isDirectory: true))
        try FileManager.default.createDirectory(at: holding.itemsDir, withIntermediateDirectories: true)
        store = ItemStore(holding: holding)
        pasteboard = NSPasteboard(name: .init("PerchTests-\(UUID().uuidString)"))
        feature = try XCTUnwrap(ClipboardFeature(
            databaseURL: root.appendingPathComponent("clipboard.sqlite"),
            shelfFilesDirectory: holding.itemsDir,
            pasteboard: pasteboard
        ))
        feature.onPin = { [unowned self] clip, movesFiles in
            guard let results = try? PasteboardSnapshotter()
                .snapshotClip(clip, into: store, movesFiles: movesFiles) else { return false }
            for copy in results.flatMap(\.pendingCopies) {
                try? FileManager.default.copyItem(at: copy.source, to: copy.destination)
            }
            return !results.isEmpty
        }
    }

    override func tearDown() async throws {
        feature.shutDown()
        pasteboard.releaseGlobally()
        try FileManager.default.removeItem(at: root)
    }

    // MARK: Shelf → history

    func testAShelfFileGoesToTheTopOfTheHistoryAndLeavesTheClipboardAlone() async throws {
        copyText("already there")
        try await waitForClips(1)
        let item = try shelfFile(named: "notes.txt")
        let changeCount = pasteboard.changeCount

        XCTAssertTrue(feature.addToHistory([item]))

        try await waitForClips(2)
        XCTAssertEqual(clips.first?.filePaths, [item.backingFileURLs()[0].path])
        XCTAssertNil(clips.first?.sourceBundleID)
        XCTAssertEqual(pasteboard.changeCount, changeCount)
        XCTAssertEqual(store.items.map(\.id), [item.id])
    }

    func testAShelfClippingKeepsItsText() async throws {
        let item = try shelfText("hello from the shelf")

        XCTAssertTrue(feature.addToHistory([item]))

        try await waitForClips(1)
        XCTAssertEqual(clips.first?.kind, .text)
        XCTAssertEqual(clips.first?.title, "hello from the shelf")
    }

    func testCopyPutsEveryShelfItemOnTheClipboard() async throws {
        let first = try shelfFile(named: "a.txt")
        let second = try shelfFile(named: "b.txt")

        XCTAssertTrue(ShelfClipboard.copy([first, second], to: pasteboard))

        let urls = pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]
        XCTAssertEqual(urls?.map(\.lastPathComponent), ["a.txt", "b.txt"])
    }

    func testCopyingAShelfItemWhoseFileIsGoneKeepsTheClipboard() throws {
        let item = try shelfFile(named: "notes.txt")
        try FileManager.default.removeItem(at: item.backingFileURLs()[0])
        copyText("keep me")

        XCTAssertFalse(ShelfClipboard.copy([item], to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "keep me")
    }

    func testAShelfFilesClipGoesWhenPerchDeletesTheFile() async throws {
        let item = try shelfFile(named: "notes.txt")
        let outside = root.appendingPathComponent("outside.txt")
        try Data("x".utf8).write(to: outside)
        copyFiles([outside])
        feature.addToHistory([item])
        try await waitForClips(2)

        store.remove(item)
        try FileManager.default.removeItem(at: outside)
        feature.dropDeadShelfClips()

        XCTAssertEqual(clips.map(\.filePaths), [[outside.path]], "only Perch's own files are cleaned up after")
    }

    func testAMovedShelfFileKeepsItsPlaceInTheHistory() async throws {
        let item = try shelfFile(named: "notes.txt")
        XCTAssertTrue(ShelfClipboard.copy([item], to: pasteboard))
        feature.noteOwnWrite()
        feature.poll()
        try await waitForClips(1)
        copyText("newer")
        try await waitForClips(2)
        let new = holding.itemsDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: item.directoryURL, to: new)

        feature.shelfItemsMoved(FolderMoves([item.directoryURL: new]))
        feature.dropDeadShelfClips()

        XCTAssertEqual(clips.map(\.title), ["newer", "notes.txt"])
        let path = try XCTUnwrap(clips.last?.filePaths.first)
        XCTAssertTrue(path.hasPrefix(new.path + "/"), path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    /// The history checks for new copies twice a second, so a quick + can beat it.
    func testAFileCopiedRightBeforeTheMoveIsStillInTheHistory() async throws {
        let item = try shelfFile(named: "notes.txt")
        XCTAssertTrue(ShelfClipboard.copy([item], to: pasteboard))
        feature.noteOwnWrite()
        let new = holding.itemsDir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.moveItem(at: item.directoryURL, to: new)

        feature.shelfItemsMoved(FolderMoves([item.directoryURL: new]))
        feature.poll()

        try await waitForClips(1)
        XCTAssertEqual(clips.count, 1)
        XCTAssertTrue(try XCTUnwrap(clips.first?.filePaths.first).hasPrefix(new.path + "/"))
        XCTAssertNil(clips.first?.sourceBundleID)
    }

    func testDroppingAShelfDragOnThePopupKeepsTheItemOnTheShelf() async throws {
        let item = try shelfFile(named: "notes.txt")
        let source = ItemDragSource(items: [item], copiesItems: false)
        let popup = ClipboardDropView()
        popup.onDrop = { [unowned self] in feature.addToHistory($0) }

        XCTAssertEqual(popup.draggingEntered(DragStub(source: source)), .copy)
        XCTAssertTrue(popup.performDragOperation(DragStub(source: source)))

        try await waitForClips(1)
        XCTAssertTrue(source.returnedToPerch)
        XCTAssertNil(popup.hitTest(.zero), "clicks go through to the clips")
    }

    func testThePopupOnlyTakesDragsFromTheShelf() {
        let popup = ClipboardDropView()
        popup.onDrop = { _ in XCTFail("took a foreign drag"); return true }

        XCTAssertEqual(popup.draggingEntered(DragStub(source: nil)), [])
        XCTAssertFalse(popup.performDragOperation(DragStub(source: nil)))
    }

    // MARK: History → shelf

    func testPinningAFileClipCopiesItWhateverTheDropSettings() async throws {
        let original = root.appendingPathComponent("report.txt")
        try Data("payload".utf8).write(to: original)
        copyFiles([original])
        try await waitForClips(1)

        for reference in [false, true] {
            try withReferenceSetting(reference) {
                feature.panelModel.pin(at: 0)

                let item = try XCTUnwrap(store.items.first)
                XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
                XCTAssertNil(item.metadata.referencedFiles)
                XCTAssertNil(item.metadata.originPaths)
                XCTAssertEqual(try Data(contentsOf: item.backingFileURLs()[0]), Data("payload".utf8))
            }
        }
        XCTAssertEqual(store.items.count, 2)
        XCTAssertEqual(feature.panelModel.pinnedIDs, Set(clips.map(\.id)))
    }

    func testPinningAMultiFileClipSkipsTheFilesThatAreGone() async throws {
        let files = ["a.txt", "b.txt", "c.txt"].map { root.appendingPathComponent($0) }
        for file in files { try Data("x".utf8).write(to: file) }
        copyFiles(files)
        try await waitForClips(1)
        try FileManager.default.removeItem(at: files[1])

        feature.panelModel.pin(at: 0)

        XCTAssertEqual(store.items.map(\.metadata.title), ["a.txt", "c.txt"])
    }

    func testPinningAClipWhoseFileIsGoneAddsNothing() async throws {
        let original = root.appendingPathComponent("report.txt")
        try Data("x".utf8).write(to: original)
        copyFiles([original])
        try await waitForClips(1)
        try FileManager.default.removeItem(at: original)

        feature.panelModel.pin(at: 0)

        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(feature.panelModel.pinnedIDs.isEmpty)
    }

    func testPinningTextMakesAClipping() async throws {
        copyText("a pinned line")
        try await waitForClips(1)

        feature.panelModel.pin(at: 0)

        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.metadata.title, "a pinned line")
        XCTAssertEqual(item.data(forType: .string), Data("a pinned line".utf8))
    }

    /// As bare image data it couldn't be dragged into Finder, or be converted on the shelf.
    func testPinningAnImageMakesAFile() async throws {
        let png = try pngData(width: 6, height: 4)
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        feature.poll()
        try await waitForClips(1)

        feature.panelModel.pin(at: 0)

        let item = try XCTUnwrap(store.items.first)
        XCTAssertEqual(item.metadata.title, "Image 6×4.png")
        XCTAssertEqual(try Data(contentsOf: item.backingFileURLs()[0]), png)
        XCTAssertNil(item.metadata.originPaths, "Return must not send it to a temporary folder")
    }

    // MARK: Helpers

    private var clips: [ClipSummary] { feature.panelModel.results }

    private func waitForClips(_ count: Int) async throws {
        for _ in 0..<200 where clips.count != count {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(clips.count, count)
    }

    private func copyText(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        feature.poll()
    }

    private func copyFiles(_ urls: [URL]) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        feature.poll()
    }

    private func shelfFile(named name: String) throws -> StoredItem {
        let source = root.appendingPathComponent(name)
        try Data("payload".utf8).write(to: source)
        return try PasteboardSnapshotter().snapshotOwnedFile(source, into: store, at: 0)
    }

    private func shelfText(_ text: String) throws -> StoredItem {
        let drag = NSPasteboard(name: .init("PerchTests-\(UUID().uuidString)"))
        defer { drag.releaseGlobally() }
        drag.setString(text, forType: .string)
        let results = try PasteboardSnapshotter().snapshot(drag, into: store)
        return try XCTUnwrap(results.first?.item)
    }

    private func pngData(width: Int, height: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    private func withReferenceSetting(_ value: Bool, operation: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let keys = [PerchSettings.referenceDroppedFiles, PerchSettings.labsUnlocked]
        let saved = keys.map { defaults.object(forKey: $0) }
        defaults.set(value, forKey: keys[0])
        defaults.set(true, forKey: keys[1])
        defer { zip(keys, saved).forEach { defaults.set($1, forKey: $0) } }
        try operation()
    }
}

@MainActor
private final class DragStub: NSObject, @preconcurrency NSDraggingInfo {
    let draggingSource: Any?
    init(source: Any?) { draggingSource = source }

    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = .copy
    var draggingLocation = NSPoint.zero
    var draggedImageLocation = NSPoint.zero
    var draggedImage: NSImage?
    var draggingPasteboard: NSPasteboard { NSPasteboard(name: .drag) }
    var draggingSequenceNumber = 0
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight = NSSpringLoadingHighlight.none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
