import Foundation

/// Whether the Labs pane is available. Unlocking only reveals the pane; every feature in it
/// keeps its own switch and stays off until the user turns it on.
enum LabsAccess {
    static var isUnlocked: Bool {
        UserDefaults.standard.bool(forKey: PerchSettings.labsUnlocked)
    }

    static func unlock(in defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: PerchSettings.labsUnlocked) else { return }
        defaults.set(true, forKey: PerchSettings.labsUnlocked)
    }

    /// What clicking "Made by" in General opens.
    enum Door {
        case labs, smartPerch

        init?(clicks: Int) {
            switch clicks {
            case ..<5: return nil
            case ..<10: self = .labs
            default: self = .smartPerch
            }
        }
    }

    static func open(_ door: Door, in defaults: UserDefaults = .standard) {
        unlock(in: defaults)
        if door == .smartPerch { showSmartPerch(in: defaults) }
    }

    static func showSmartPerch(in defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: PerchSettings.showsSmartPerch) else { return }
        defaults.set(true, forKey: PerchSettings.showsSmartPerch)
    }

    /// Every Labs switch outside Smart Perch, which has its own removal path.
    static let featureKeys = [
        PerchSettings.takesBetaUpdates,
        PerchSettings.shakeToSummon,
        PerchSettings.moveOpenShelfBetweenEdges,
        PerchSettings.snapBesideDock,
        PerchSettings.referenceDroppedFiles
    ]

    /// Back to regular Perch: every Labs switch off and the tab hidden again.
    static func lock() {
        for key in featureKeys {
            UserDefaults.standard.set(false, forKey: key)
        }
        UserDefaults.standard.set(false, forKey: PerchSettings.showsSmartPerch)
        UserDefaults.standard.set(false, forKey: PerchSettings.labsUnlocked)
    }
}
