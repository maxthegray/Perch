import Foundation

enum EdgeTabPreferenceMigration {
    static func run(defaults: UserDefaults = .standard) {
        if !defaults.bool(forKey: PerchSettings.edgeTabOffByDefaultMigrationCompleted) {
            defaults.set(false, forKey: PerchSettings.showsEdgeTab)
            defaults.set(true, forKey: PerchSettings.edgeTabOffByDefaultMigrationCompleted)
        }
        // The reminder was a hidden Labs switch, so almost nobody chose its off state.
        if !defaults.bool(forKey: PerchSettings.edgeReminderOnByDefaultMigrationCompleted) {
            defaults.set(true, forKey: PerchSettings.showsEdgeTab)
            defaults.set(true, forKey: PerchSettings.edgeReminderOnByDefaultMigrationCompleted)
        }
        // Triple-click to hide was likewise a hidden Labs switch.
        if !defaults.bool(forKey: PerchSettings.tripleClickOnByDefaultMigrationCompleted) {
            defaults.set(true, forKey: PerchSettings.tripleClickToHide)
            defaults.set(true, forKey: PerchSettings.tripleClickOnByDefaultMigrationCompleted)
        }
        // The peek shipped on by default; hover now brings the shelf straight in.
        if !defaults.bool(forKey: PerchSettings.peekOffByDefaultMigrationCompleted) {
            defaults.set(false, forKey: PerchSettings.peekOnHover)
            defaults.set(true, forKey: PerchSettings.peekOffByDefaultMigrationCompleted)
        }
        if !defaults.bool(forKey: PerchSettings.revealOnHoverOnMigrationCompleted) {
            defaults.set(true, forKey: PerchSettings.revealOnHover)
            defaults.set(true, forKey: PerchSettings.revealOnHoverOnMigrationCompleted)
        }
    }
}
