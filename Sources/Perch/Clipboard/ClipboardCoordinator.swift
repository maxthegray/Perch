import AppKit
import ClipboardCore

/// The switch for Perch Clipboard, the clipboard history. On by default; off holds no feature at all.
@MainActor
final class ClipboardCoordinator: ObservableObject {
    @Published private(set) var isEnabled = false
    @Published private(set) var hotKey: KeyCombo
    @Published private(set) var errorMessage: String?

    let databaseURL: URL
    /// See `ClipboardFeature.onPin`.
    var onPin: ((NSPasteboard, Bool) -> Bool)?
    private let shelfFilesDirectory: URL?
    private let pasteboard: NSPasteboard
    private var feature: ClipboardFeature?
    private var copiedChangeCount: Int?

    init(databaseURL: URL, shelfFilesDirectory: URL? = nil, pasteboard: NSPasteboard = .general) {
        self.databaseURL = databaseURL
        self.shelfFilesDirectory = shelfFilesDirectory
        self.pasteboard = pasteboard
        hotKey = KeyCombo.load()
    }

    static let historyLimits = [10, 25, 50, 100, 200, 500, 1000]

    nonisolated static var storedHistoryLimit: Int {
        let stored = UserDefaults.standard.integer(forKey: PerchSettings.clipboardHistoryLimit)
        return stored > 0 ? stored : ClipStore.defaultLimit
    }

    func setHistoryLimit(_ limit: Int) {
        UserDefaults.standard.set(limit, forKey: PerchSettings.clipboardHistoryLimit)
        do {
            try feature?.setHistoryLimit(limit)
            errorMessage = nil
        } catch {
            errorMessage = "Perch Clipboard’s history could not be trimmed."
        }
    }

    nonisolated static var isSwitchedOn: Bool {
        PerchSettings.flag(PerchSettings.clipboardEnabled, default: true)
    }

    func bootstrap() {
        if Self.isSwitchedOn { activate() }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: PerchSettings.clipboardEnabled)
        enabled ? activate() : deactivate()
    }

    func setHotKey(_ combo: KeyCombo) {
        hotKey = combo
        combo.save()
        registerHotKey()
    }

    /// Lets the shortcut recorder hear the current shortcut instead of the popup opening.
    func suspendHotKey() {
        feature?.unregisterHotKey()
    }

    func resumeHotKey() {
        registerHotKey()
    }

    /// Copies shelf items to the clipboard, whether or not the history is on.
    func copy(_ items: [StoredItem]) {
        guard ShelfClipboard.copy(items, to: pasteboard) else {
            NSSound.beep()
            return
        }
        copiedChangeCount = pasteboard.changeCount
        feature?.noteOwnWrite()
    }

    /// A copied file is only its location, so it follows the file when its shelf is put away.
    func shelfItemsMoved(_ folders: [URL: URL]) {
        let moves = FolderMoves(folders)
        let isOwnCopy = copiedChangeCount == pasteboard.changeCount || feature?.ownsClipboard == true
        let rewrite = { [pasteboard] in isOwnCopy && ShelfClipboard.follow(moves, on: pasteboard) }
        if let feature {
            feature.shelfItemsMoved(moves, rewrite: rewrite)
        } else {
            _ = rewrite()
        }
        if isOwnCopy { copiedChangeCount = pasteboard.changeCount }
    }

    func clearHistory() {
        do {
            if let feature {
                try feature.clearHistory()
            } else {
                try ClipStore.removeFiles(at: databaseURL)
            }
            errorMessage = nil
        } catch {
            errorMessage = "Perch Clipboard’s history could not be cleared."
        }
    }

    func shutDown() {
        feature?.shutDown()
    }

    private func activate() {
        guard feature == nil else { return }
        guard let feature = ClipboardFeature(
            databaseURL: databaseURL, shelfFilesDirectory: shelfFilesDirectory,
            limit: Self.storedHistoryLimit, pasteboard: pasteboard
        ) else {
            UserDefaults.standard.set(false, forKey: PerchSettings.clipboardEnabled)
            errorMessage = "Perch Clipboard could not open its local database."
            return
        }
        feature.onPin = { [weak self] clip, movesFiles in self?.onPin?(clip, movesFiles) ?? false }
        self.feature = feature
        isEnabled = true
        registerHotKey()
    }

    private func deactivate() {
        feature?.shutDown()
        feature = nil
        isEnabled = false
        errorMessage = nil
    }

    private func registerHotKey() {
        guard let feature else { return }
        errorMessage = feature.registerHotKey(hotKey)
            ? nil
            : "Perch couldn’t use \(hotKey.displayString) as a shortcut. Pick a different one."
    }
}
