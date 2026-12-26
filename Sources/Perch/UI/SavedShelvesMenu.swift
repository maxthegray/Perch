import AppKit

/// The Shelves submenu, shared by the shelf's right-click menu and the menu bar icon.
@MainActor
enum SavedShelvesMenu {
    /// Nil when saved shelves are off and there are none.
    static func makeItem(for shelves: SavedShelvesCoordinator) -> NSMenuItem? {
        guard let state = shelves.menuState() else { return nil }
        let menu = NSMenu(title: "Shelves")
        menu.autoenablesItems = false

        if state.isBusy {
            let waiting = NSMenuItem(title: "Waiting for Perch to finish", action: nil, keyEquivalent: "")
            waiting.isEnabled = false
            menu.addItem(waiting)
            menu.addItem(.separator())
        }
        func add(_ title: String, enabled: Bool = true, checked: Bool = false, _ action: @escaping () -> Void) {
            let item = ActionMenuItem(title: title, action: action)
            item.isEnabled = enabled && !state.isBusy
            item.state = checked ? .on : .off
            menu.addItem(item)
        }

        for row in state.rows {
            add(row.title, checked: row.isOpen) { [weak shelves] in
                if !row.isOpen { shelves?.open(row.id) }
            }
        }
        if state.offersNew || !state.isMainOpen {
            menu.addItem(.separator())
        }
        if state.offersNew {
            add("New Shelf", enabled: state.canStartNew) { [weak shelves] in shelves?.newShelf() }
        }
        if !state.isMainOpen {
            add("Rename Shelf") { [weak shelves] in shelves?.renameOpenShelf() }
            add("Return All Items") { [weak shelves] in shelves?.returnAllItems() }
            add("Delete Shelf") { [weak shelves] in shelves?.deleteOpenShelf() }
        }
        let item = NSMenuItem(title: "Shelves", action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}

private final class ActionMenuItem: NSMenuItem {
    private let perform: () -> Void

    init(title: String, action: @escaping () -> Void) {
        perform = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// After menu tracking ends, so an alert never opens underneath it. Not on the main
    /// queue, which would stand still until the alert closes.
    @objc private func run() {
        RunLoop.main.perform(inModes: [.default], block: perform)
    }
}

extension SavedShelvesPrompts {
    @MainActor
    static let alerts = SavedShelvesPrompts(
        newName: { current in
            let field = NSTextField(string: current)
            field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
            let alert = NSAlert()
            alert.messageText = "Rename Shelf"
            alert.accessoryView = field
            alert.addButton(withTitle: "Rename")
            alert.addButton(withTitle: "Cancel")
            // The field only joins the window at layout, and can't take focus before that.
            alert.layout()
            alert.window.initialFirstResponder = field
            return run(alert) ? field.stringValue : nil
        },
        confirmsDelete: { name, itemCount in
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Delete “\(name)”?"
            switch itemCount {
            case 0: alert.informativeText = "This shelf is empty."
            case 1: alert.informativeText = "Its 1 item will be permanently deleted. This can’t be undone."
            default: alert.informativeText =
                "Its \(itemCount) items will be permanently deleted. This can’t be undone."
            }
            alert.addButton(withTitle: "Delete Shelf").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            return run(alert)
        },
        report: { title, detail in
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = detail
            _ = run(alert)
        }
    )

    /// Perch is a background app, so an alert needs it brought forward first.
    @MainActor
    private static func run(_ alert: NSAlert) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
