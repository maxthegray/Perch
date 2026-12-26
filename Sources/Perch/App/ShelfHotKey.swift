import Foundation

/// The system-wide shortcut that shows and hides the shelf.
@MainActor
final class ShelfHotKey: ObservableObject {
    @Published private(set) var combo: KeyCombo?
    @Published private(set) var errorMessage: String?
    var onPress: (() -> Void)?

    private let defaults: UserDefaults
    private var registration: GlobalHotKey?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        combo = Self.stored(in: defaults)
    }

    /// Nil when it is turned off.
    nonisolated static func stored(in defaults: UserDefaults = .standard) -> KeyCombo? {
        guard let data = defaults.data(forKey: PerchSettings.shelfHotKey) else { return .shelfDefault }
        return KeyCombo(data: data)
    }

    nonisolated static func store(_ combo: KeyCombo?, in defaults: UserDefaults) {
        defaults.set(combo?.data ?? Data(), forKey: PerchSettings.shelfHotKey)
    }

    func set(_ combo: KeyCombo?) {
        self.combo = combo
        Self.store(combo, in: defaults)
        register()
    }

    func register() {
        unregister()
        errorMessage = nil
        guard let combo else { return }
        registration = GlobalHotKey(combo: combo) { [weak self] in
            MainActor.assumeIsolated { self?.onPress?() }
        }
        if registration == nil {
            errorMessage = "Perch couldn’t use \(combo.displayString) as a shortcut. Pick a different one."
        }
    }

    /// Lets the shortcut recorder hear the current shortcut instead of the shelf opening.
    func unregister() {
        registration?.invalidate()
        registration = nil
    }
}
