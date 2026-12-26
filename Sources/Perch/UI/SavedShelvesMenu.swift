import AppKit

/// The lists of shelves. All are nil when saved shelves are off and there are none.
@MainActor
enum SavedShelvesMenu {
    /// The Shelves submenu, shared by the shelf's right-click menu and the menu bar icon.
    static func makeItem(for shelves: SavedShelvesCoordinator) -> NSMenuItem? {
        guard let menu = makeMenu(for: shelves, offersRemoval: true) else { return nil }
        let item = NSMenuItem(title: "Shelves", action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// The menu under the card's name. Leaves out what empties or deletes a shelf.
    static func makeSwitcher(for shelves: SavedShelvesCoordinator) -> NSMenu? {
        makeMenu(for: shelves, offersRemoval: false)
    }

    private static func makeMenu(for shelves: SavedShelvesCoordinator, offersRemoval: Bool) -> NSMenu? {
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
        if state.offersSave || state.isSavedShelfOpen {
            menu.addItem(.separator())
        }
        if state.offersSave {
            add("Save Shelf", enabled: state.canSave) { [weak shelves] in shelves?.save() }
        }
        if state.isSavedShelfOpen {
            add("Rename Shelf") { [weak shelves] in shelves?.renameOpenShelf() }
        }
        if state.isSavedShelfOpen, offersRemoval {
            add("Return All Items") { [weak shelves] in shelves?.returnAllItems() }
            add("Delete Shelf") { [weak shelves] in shelves?.deleteOpenShelf() }
        }
        return menu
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
        nameToSave: { suggested in
            askForName(
                title: "Name This Shelf",
                detail: "Everything on it is put away until you open it again.",
                button: "Save Shelf",
                placeholder: suggested
            )
        },
        newName: { current in
            askForName(title: "Rename Shelf", button: "Rename", current: current)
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

    @MainActor
    private static func askForName(
        title: String,
        detail: String = "",
        button: String,
        current: String = "",
        placeholder: String? = nil
    ) -> String? {
        let field = NSTextField(string: current)
        field.placeholderString = placeholder
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        // The field only joins the window at layout, and can't take focus before that.
        alert.layout()
        alert.window.initialFirstResponder = field
        return run(alert) ? field.stringValue : nil
    }

    /// Perch is a background app, so an alert needs it brought forward first.
    @MainActor
    private static func run(_ alert: NSAlert) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
