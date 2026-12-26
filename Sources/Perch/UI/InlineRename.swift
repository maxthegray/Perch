import AppKit

/// A text field laid over a name while it is being changed. Perch is a background app, so
/// typing means taking focus, and finishing hands it back.
@MainActor
final class InlineRename: NSObject, NSTextFieldDelegate {
    private(set) var field: NSTextField?
    /// Everything is put away and focus has been handed back.
    var didFinish: () -> Void = {}
    private var commit: ((String) -> Void)?
    private var willCommit: (() -> Void)?
    private var appActiveBefore: NSRunningApplication?
    private var resignObserver: NSObjectProtocol?

    /// `willCommit` runs once the field is gone, whether or not the name is kept.
    func begin(
        _ text: String,
        in view: NSView,
        frame: NSRect,
        font: NSFont,
        selecting selection: NSRange,
        willCommit: @escaping () -> Void,
        commit: @escaping (String) -> Void
    ) {
        guard field == nil, let panel = view.window as? ShelfPanel else { return }
        let field = NSTextField(string: text)
        field.font = font
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.focusRingType = .exterior
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.frame = frame
        field.delegate = self
        view.addSubview(field)

        self.field = field
        self.willCommit = willCommit
        self.commit = commit

        let frontmost = NSWorkspace.shared.frontmostApplication
        // Not `NSApp.isActive`: it can already be true here for the click that got us here.
        appActiveBefore = frontmost == .current ? nil : frontmost
        panel.allowsKeyForEditing = true
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = selection
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finish(keepingName: true)
            }
        }
    }

    func finish(keepingName: Bool) {
        guard let field else { return }
        let commit = commit, willCommit = willCommit
        self.field = nil
        self.commit = nil
        self.willCommit = nil
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
        resignObserver = nil

        let text = field.stringValue
        let panel = field.window as? ShelfPanel
        field.delegate = nil
        field.abortEditing()
        field.removeFromSuperview()
        panel?.allowsKeyForEditing = false
        willCommit?()
        if keepingName {
            commit?(text)
        }
        // Clicking into another app ends the rename too; that app keeps the focus.
        if NSApp.isActive, let previous = appActiveBefore {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        }
        appActiveBefore = nil
        didFinish()
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        guard control === field else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            finish(keepingName: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finish(keepingName: false)
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard (notification.object as? NSTextField) === field else { return }
        finish(keepingName: true)
    }
}
