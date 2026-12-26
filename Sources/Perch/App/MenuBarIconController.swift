import AppKit
import SwiftUI

/// Training wheels for summoning the shelf: click to show or hide it, drop onto it to
/// stash, right-click for the rest. Stays until the user turns it off, which is one
/// click away in its own menu and in Settings.
@MainActor
final class MenuBarIconController: NSObject, NSWindowDelegate, NSDraggingDestination, NSMenuDelegate {
    /// Toggle the shelf. The point is the icon's bottom center, in screen coordinates.
    var onToggleShelf: ((NSPoint) -> Void)?
    var isShelfVisible: (() -> Bool)?
    /// Builds the Shelves submenu, or nil when saved shelves are off.
    var makeShelvesMenuItem: (() -> NSMenuItem?)?
    var onDrop: ((NSPasteboard) -> Bool)?
    var onShowSettings: (() -> Void)?
    var onShowShortcuts: (() -> Void)?
    var onShowTroubleshooting: (() -> Void)?
    var onReportProblem: (() -> Void)?
    var onShowWelcome: (() -> Void)?

    private var statusItem: NSStatusItem?
    private var iconView: NSImageView?
    private var defaultsObserver: NSObjectProtocol?

    func start() {
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncVisibility() }
        }
        syncVisibility()
    }

    private var isEnabled: Bool {
        PerchSettings.flag(PerchSettings.showsMenuBarIcon, default: true)
    }

    private func syncVisibility() {
        if isEnabled, statusItem == nil {
            install()
        } else if !isEnabled, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = item.button else { return }
        let image = NSImage(systemSymbolName: "bird", accessibilityDescription: "Perch")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        image?.isTemplate = true
        // Drawn by an image view rather than `button.image` so it can use the system
        // bounce symbol effect.
        let iconView = PassthroughImageView(image: image ?? NSImage())
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentTintColor = .labelColor
        button.addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
        self.iconView = iconView
        button.setAccessibilityLabel("Perch")
        button.toolTip = "Perch"
        item.menu = makeMenu()
        button.window?.registerForDraggedTypes(ShelfDropView.acceptedTypes)
        button.window?.delegate = self
        statusItem = item
    }

    // MARK: Clicks

    private var iconBottomCenter: NSPoint {
        guard let button = statusItem?.button, let window = button.window else {
            return NSEvent.mouseLocation
        }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return NSPoint(x: frame.midX, y: frame.minY)
    }

    private let toggleShelfItem = NSMenuItem(title: "Show Shelf", action: nil, keyEquivalent: "")

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        toggleShelfItem.action = #selector(toggleShelf)
        toggleShelfItem.target = self
        menu.addItem(toggleShelfItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings", action: #selector(showSettings), keyEquivalent: "")
            .target = self
        let help = NSMenu(title: "Help")
        help.addItem(withTitle: "Shortcuts", action: #selector(showShortcuts), keyEquivalent: "")
            .target = self
        help.addItem(withTitle: "Troubleshoot", action: #selector(showTroubleshooting), keyEquivalent: "")
            .target = self
        help.addItem(withTitle: "Run Setup Again", action: #selector(showWelcome), keyEquivalent: "")
            .target = self
        if ReportProblemWindowController.isAvailable {
            help.addItem(.separator())
            help.addItem(withTitle: "Report a Problem", action: #selector(reportProblem), keyEquivalent: "")
                .target = self
        }
        menu.addItem(withTitle: "Help", action: nil, keyEquivalent: "").submenu = help
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide Menu Bar Icon", action: #selector(hideIcon), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "Restart Perch", action: #selector(restart), keyEquivalent: "")
            .target = self
        menu.addItem(withTitle: "Quit Perch", action: #selector(quit), keyEquivalent: "")
            .target = self
        return menu
    }

    private var shelvesItem: NSMenuItem?

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let shelvesItem { menu.removeItem(shelvesItem) }
        shelvesItem = makeShelvesMenuItem?()
        if let shelvesItem { menu.insertItem(shelvesItem, at: menu.index(of: toggleShelfItem) + 1) }
        toggleShelfItem.title = isShelfVisible?() == true ? "Hide Shelf" : "Show Shelf"
    }

    @objc private func toggleShelf() {
        onToggleShelf?(iconBottomCenter)
    }

    @objc private func showShortcuts() { onShowShortcuts?() }
    @objc private func showTroubleshooting() { onShowTroubleshooting?() }
    @objc private func reportProblem() { onReportProblem?() }
    @objc private func showSettings() { onShowSettings?() }
    @objc private func showWelcome() { onShowWelcome?() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func restart() { Relauncher.restart() }

    @objc private func hideIcon() {
        UserDefaults.standard.set(false, forKey: PerchSettings.showsMenuBarIcon)
    }

    // MARK: Drag feedback

    /// A drag started somewhere: the shelf is popping out on its own, and the icon nods
    /// along so the two read as one thing.
    func bounce() {
        iconView?.addSymbolEffect(.bounce.down, options: .nonRepeating)
    }

    // MARK: Drops on the icon (NSWindowDelegate forwards the status window's drags)

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        highlight(true)
        return .copy
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    func draggingExited(_ sender: NSDraggingInfo?) {
        highlight(false)
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        highlight(false)
        return onDrop?(sender.draggingPasteboard) ?? false
    }

    private func highlight(_ on: Bool) {
        statusItem?.button?.highlight(on)
    }
}

/// The icon must never take the button's clicks.
private final class PassthroughImageView: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
