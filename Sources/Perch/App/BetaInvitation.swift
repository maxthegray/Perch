import Foundation

/// Asks people once whether they want to be beta testers, who get beta versions and Labs. A
/// new install isn't asked on its first launch, which the welcome window already has plenty
/// of questions for.
enum BetaInvitation {
    static func isDue(on launch: FirstRunExperience.Decision, defaults: UserDefaults = .standard) -> Bool {
        launch != .welcome
            && !defaults.bool(forKey: PerchSettings.askedAboutBetaUpdates)
            && defaults.object(forKey: PerchSettings.takesBetaUpdates) == nil
    }

    static func answer(_ isTester: Bool, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: PerchSettings.askedAboutBetaUpdates)
        guard isTester else { return }
        defaults.set(true, forKey: PerchSettings.takesBetaUpdates)
        LabsAccess.unlock(in: defaults)
    }
}
