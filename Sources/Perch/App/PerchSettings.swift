import Foundation

/// Every `UserDefaults` key Perch writes, in one place.
///
/// Keys used to live on whichever type happened to read them, which meant the controller
/// reached into a *view* (`ShelfHostView.shakeToSummonKey`) for a flag the view never
/// touched, and the same string could be spelled twice in two files. Declaring them here
/// keeps the settings panes legible and makes a
/// collision or typo a compile error rather than a silently separate preference.
///
/// The string values are load-bearing: they are what is already on disk in every install.
/// Renaming a constant is free; changing its value silently resets that preference.
enum PerchSettings {
    // MARK: - General

    /// The last version whose What's New window was shown (or skipped, on a new install).
    /// Anything newer than this on launch is an update the user has not been told about.
    static let lastSeenVersion = "Perch.LastSeenVersion"

    // MARK: - Shelf

    /// Raw values of the edges the shelf is allowed to dock to.
    static let enabledEdges = "Perch.EnabledEdges"
    static let shelfStyle = "Perch.ShelfStyle"
    static let showsLabels = "Perch.ShowsLabels"
    static let showsShadow = "Perch.ShowsShadow"
    static let sizePreset = "Perch.SizePreset"
    static let stacksItems = "Perch.StacksItems"
    static let keepsBigNotchCardVertical = "Perch.KeepsBigNotchCardVertical"
    /// Retired in favour of `sizePreset`. The two slider values are read once to place an
    /// upgrading install on the nearest preset, then never written again — left on disk so
    /// a downgrade still finds the size the user had.
    static let widthScale = "Perch.WidthScale"
    static let heightFraction = "Perch.HeightFraction"
    /// Retired outright. It only ever disambiguated the Square preset from the slider
    /// values that produced it, and those values now land on `wide` without help.
    static let squarePresetSelected = "Perch.SquarePresetSelected"
    static let snapBesideDock = "Perch.SnapBesideDock"
    /// Keeping more than one shelf and switching between them. Defaults on.
    static let savedShelves = "Perch.SavedShelves"
    /// The saved shelf left open, by id; absent for the main shelf.
    static let openSavedShelf = "Perch.OpenSavedShelf"

    // MARK: - Behavior

    static let showsGrabHandle = "Perch.ShowsGrabHandle"
    static let showsEdgeTab = "Perch.ShowsEdgeTab"
    /// Reveal the shelf at the nearest enabled edge the moment a drag starts, instead of
    /// waiting for the pointer to reach the edge tab. Defaults on.
    static let revealOnDragStart = "Perch.RevealOnDragStart"
    /// Reveal the shelf when the pointer rests at an enabled edge. Defaults off, which
    /// leaves the edges inert until a drag.
    static let revealOnHover = "Perch.RevealOnHover"
    /// With hover reveal off, resting the pointer at an enabled edge still reveals the shelf
    /// after a moment. Defaults on.
    static let revealOnRest = "Perch.RevealOnRest"
    /// The shortcut that shows and hides the shelf. Empty data when turned off.
    static let shelfHotKey = "Perch.ShelfHotKey"
    /// With hover reveal on, the shelf first appears faded and click-through, and turns
    /// solid once the pointer rests on it. Defaults on.
    static let peekOnHover = "Perch.PeekOnHover"
    /// Shaking the cursor summons a free-floating shelf at the pointer. Defaults off.
    static let shakeToSummon = "Perch.ShakeToSummon"
    /// A free-floating shelf stays put (as the empty drop tile) after its last item
    /// leaves, instead of dismissing itself. Defaults on.
    static let keepEmptyShelf = "Perch.KeepEmptyShelf"
    /// Holding the pointer against the current edge tucks the shelf away after a dwell and
    /// two warning pulses; touching it again brings the shelf back. Defaults on.
    static let shelveOnEdgeTouch = "Perch.ShelveOnEdgeTouch"
    /// Touching another enabled screen edge moves a populated docked shelf there after
    /// a short confirmation dwell. Defaults off.
    static let moveOpenShelfBetweenEdges = "Perch.MoveOpenShelfBetweenEdges"
    /// Triple-clicking the card puts the shelf away. Defaults on.
    static let tripleClickToHide = "Perch.TripleClickToHide"

    // MARK: - Files

    /// When true, dragging an item out leaves the original on the shelf (copy); otherwise
    /// it is removed once it lands somewhere (move — the default).
    static let vendCopies = "Perch.VendCopies"
    /// Off by default: a file dropped on the shelf is moved in. On, Perch copies it and leaves the original.
    static let copyDroppedFiles = "Perch.CopyDroppedFiles"
    /// Offer recently arrived files from Downloads or the Desktop as ghost rows.
    static let offerRecentArrivals = "Perch.OfferRecentArrivals"
    /// Keep concrete files at their source and persist a bookmark to them instead of
    /// moving them into Perch's holding directory. Defaults off.
    static let referenceDroppedFiles = "Perch.ReferenceDroppedFiles"
    /// Whether transforms keep their source rows or replace them after success.
    static let transformOutputMode = "Perch.TransformOutputMode"

    // MARK: - Smart Perch

    /// Master switch for Smart Perch. Off means the feature is never built: no database,
    /// no OCR, nothing recorded.
    static let smartPerchEnabled = "Perch.SmartPerchEnabled"

    // MARK: - Labs

    /// Whether the Labs pane is visible. Off until the user asks for it.
    static let labsUnlocked = "Perch.LabsUnlocked"
    /// Whether Labs includes Smart Perch. Beta testers get Labs without it.
    static let showsSmartPerch = "Perch.ShowsSmartPerch"

    // MARK: - Clipboard

    /// Master switch for Perch Clipboard, the clipboard history. Defaults on. Off means nothing
    /// runs: no polling, no database, no hotkey.
    static let clipboardEnabled = "Perch.ClipboardEnabled"
    static let clipboardHotKey = "Perch.ClipboardHotKey"
    /// How many clips the history keeps; older ones are dropped. See `ClipboardCoordinator.historyLimits`.
    static let clipboardHistoryLimit = "Perch.ClipboardHistoryLimit"
    /// Raw value of `ClipboardStyle`, the popup's look.
    static let clipboardStyle = "Perch.ClipboardStyle"

    // MARK: - Internal state (not user-facing)

    static let smartPerchAutoEnabledNames = "Perch.SmartPerchAutoEnabledNames"
    /// Set once the welcome window has been shown and answered — or, for an install that
    /// predates it, once that install has been recognized as an upgrade. See
    /// `FirstRunExperience`.
    static let firstRunCompleted = "Perch.FirstRunCompleted"
    /// The edge the shelf considers home between launches.
    static let preferredShelfEdge = "Perch.PreferredShelfEdge"
    static let arrivalDismissed = "Perch.ArrivalDismissed"
    static let arrivalRevealCounts = "Perch.ArrivalRevealCounts"
    static let launchAtLoginDefaultApplied = "Perch.LaunchAtLoginDefaultApplied"
    static let launchAtLoginUserChoice = "Perch.LaunchAtLoginUserChoice"
    /// One-time migration shipped when the drag-time edge tab changed from on to off.
    /// Once written, later launches preserve whatever the user chooses in Settings.
    static let edgeTabOffByDefaultMigrationCompleted =
        "Perch.EdgeTabOffByDefaultMigrationCompleted"
    /// One-time migration shipped when the long-drag edge reminder left Labs and became
    /// a stock feature, on by default.
    static let edgeReminderOnByDefaultMigrationCompleted =
        "Perch.EdgeReminderOnByDefaultMigrationCompleted"
    /// One-time migration shipped when triple-click to hide left Labs, on by default.
    static let tripleClickOnByDefaultMigrationCompleted =
        "Perch.TripleClickOnByDefaultMigrationCompleted"
    /// One-time migration shipped when the hover peek became opt-in.
    static let peekOffByDefaultMigrationCompleted = "Perch.PeekOffByDefaultMigrationCompleted"
    /// One-time migration turning edge hover back on for everyone, since people who had
    /// picked "When I need it" thought the shelf was broken.
    static let revealOnHoverOnMigrationCompleted = "Perch.RevealOnHoverOnMigrationCompleted"
    /// The menu bar icon: training wheels for summoning the shelf. Defaults on.
    static let showsMenuBarIcon = "Perch.ShowsMenuBarIcon"
    /// The newest version the updater has found, kept after the user declines it so the
    /// shelf menu can offer it until it is installed.
    static let availableUpdateVersion = "Perch.AvailableUpdateVersion"
    /// Whether this is a beta tester, whom the updater also offers beta versions.
    static let takesBetaUpdates = "Perch.TakesBetaUpdates"
    static let askedAboutBetaUpdates = "Perch.AskedAboutBetaUpdates"
    /// How many times the shelf has been dragged, capped where the move reminder retires.
    static let shelfMoveCount = "Perch.ShelfMoveCount"

    // MARK: - Reading

    /// Reads a flag that is on unless the user turned it off.
    ///
    /// Most of Perch's switches ship enabled, so an *absent* value has to read as `true` —
    /// `UserDefaults.bool(forKey:)` returns `false` for a missing key and would silently
    /// disable the feature for every install that had never opened Settings.
    static func flag(_ key: String, default defaultValue: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }

    /// A Labs feature runs only while Labs is unlocked and its own switch is on, so a
    /// switch left on from before it moved to Labs can't keep running out of sight.
    static func labsFlag(_ key: String) -> Bool {
        LabsAccess.isUnlocked && flag(key, default: false)
    }
}
