import AppKit
import ClipboardCore

/// Lies over the popup to take items dragged off the shelf. Clicks go straight through it.
final class ClipboardDropView: NSView {
    var onDrop: (([StoredItem]) -> Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.borderColor = NSColor.controlAccentColor.cgColor
        registerForDraggedTypes(
            ShelfDropView.acceptedTypes
                + ClipCapturePolicy.imageTypes.map { NSPasteboard.PasteboardType($0) }
        )
    }

    required init?(coder: NSCoder) {
        return nil
    }

    var cornerRadius: CGFloat {
        get { layer?.cornerRadius ?? 0 }
        set { layer?.cornerRadius = newValue }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingSource is ItemDragSource else { return [] }
        layer?.borderWidth = 2
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource is ItemDragSource ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        layer?.borderWidth = 0
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        layer?.borderWidth = 0
        guard let source = sender.draggingSource as? ItemDragSource else { return false }
        // The items stay on the shelf: the history only refers to their files.
        source.markReturnedToPerch()
        return onDrop?(source.items) ?? false
    }
}
