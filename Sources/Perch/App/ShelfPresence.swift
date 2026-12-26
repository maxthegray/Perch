import Foundation

/// How much Perch shows up on its own. Each choice sets a few switches that also work one
/// by one. Dragging a file and new downloads open the shelf whatever is chosen.
enum ShelfPresence: CaseIterable {
    case often
    case sometimes
    case onlyWhenUsed

    struct Switches: Equatable {
        var opensOnTouch: Bool
        var opensOnRest: Bool
        var remindsOnLongDrags: Bool
    }

    var switches: Switches {
        switch self {
        case .often: return Switches(opensOnTouch: true, opensOnRest: true, remindsOnLongDrags: true)
        case .sometimes: return Switches(opensOnTouch: false, opensOnRest: true, remindsOnLongDrags: false)
        case .onlyWhenUsed: return Switches(opensOnTouch: false, opensOnRest: false, remindsOnLongDrags: false)
        }
    }

    /// Nil when the switches were set to a mix no choice makes.
    init?(_ switches: Switches) {
        var switches = switches
        // Touching comes first, so resting makes no difference while that is enough.
        if switches.opensOnTouch { switches.opensOnRest = true }
        guard let choice = Self.allCases.first(where: { $0.switches == switches }) else { return nil }
        self = choice
    }

    @MainActor
    init?(themeStore: ThemeStore) {
        self.init(Switches(
            opensOnTouch: PerchSettings.flag(PerchSettings.revealOnHover, default: true),
            opensOnRest: PerchSettings.flag(PerchSettings.revealOnRest, default: true),
            remindsOnLongDrags: themeStore.showsEdgeTab
        ))
    }

    @MainActor
    func apply(to themeStore: ThemeStore) {
        UserDefaults.standard.set(switches.opensOnTouch, forKey: PerchSettings.revealOnHover)
        UserDefaults.standard.set(switches.opensOnRest, forKey: PerchSettings.revealOnRest)
        themeStore.showsEdgeTab = switches.remindsOnLongDrags
    }
}
