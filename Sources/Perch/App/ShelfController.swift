import AppKit
import Combine
import Darwin
import SmartPerchCore
import SmartPerchVision
import UniformTypeIdentifiers

/// `@MainActor` coordinator that wires the store, windows, and the three pipelines.
@MainActor
final class ShelfController: ShelfDropHandling, EdgeStripDelegate {
    private static let preferredEdgeKey = PerchSettings.preferredShelfEdge
    private let panel: ShelfPanel
    private let windowController: ShelfWindowController
    private let holding: HoldingDirectory
    private let store: ItemStore
    private let savedShelves: SavedShelvesCoordinator
    /// The other shelves, under the card.
    private let pile: ShelfPileController
    private var swipe = ShelfSwipeTracker()
    private let cardPull: ShelfCardPull
    private let swipeLabel = ShelfSwipeLabel()
    private var pileCancellables: Set<AnyCancellable> = []
    private var savedShelvesSettingObserver: NSObjectProtocol?
    /// Dropped files still being copied or handed over by their app.
    private var pendingDeliveries = 0
    /// The user just picked another shelf from the menu, so it stays up even if empty.
    private var openingAnotherShelf = false
    private let ledger: ProvenanceLedger
    private let settingsWindow: SettingsWindowController
    private let shelfHotKey = ShelfHotKey()
    private let mergePDFWindow: MergePDFWindowController
    private let splitPDFWindow: SplitPDFWindowController
    private let shortcutsWindow = ShortcutsWindowController()
    private let reportProblemWindow: ReportProblemWindowController
    private let menuBarIcon = MenuBarIconController()
    /// Shown from the menu bar icon: the shelf stays out until something has been
    /// dragged in and back out again, or it's triple-clicked away.
    private var menuBarPinned = false
    private var menuBarPinReceivedItem = false
    /// Set when the user puts the shelf away while pointing at it. The card fades out
    /// under the pointer, and its tracking area reports an enter that would otherwise
    /// re-present it mid-fade; only a real reveal (drag, ⌃, menu, summon) clears this.
    private var dismissedUnderPointer = false
    private var droppingViaMenuBar = false
    private let snapshotter: PasteboardSnapshotter
    private let transformCoordinator: ShelfTransformCoordinator
    private let promiseMaterializer: FilePromiseMaterializer
    private let smartPerch: SmartPerchCoordinator
    private let clipboard: ClipboardCoordinator
    private let dropView: ShelfDropView
    private let hostView: ShelfHostView
    private let dockSnapPreview = DockSnapPreviewWindow()
    private var previewedDockTarget: DockSnapTarget?
    private var dockSnapPreviewHideTask: Task<Void, Never>?
    private let edgeTransferPreview = DockSnapPreviewWindow()
    private weak var armedEdgeTransferStrip: EdgeStripWindow?
    private var edgeTransferTask: Task<Void, Never>?
    private var edgeTransferPreviewHideTask: Task<Void, Never>?
    private var edgeTransferRequiresWallExit = false
    private var edgeShelvingGesture = EdgeShelvingGesture()
    private var edgeShelvingTask: Task<Void, Never>?
    private weak var armedShelvingStrip: EdgeStripWindow?
    private weak var shelvedStrip: EdgeStripWindow? {
        didSet {
            if oldValue !== shelvedStrip {
                oldValue?.showsTuckTab = false
                shelvedStrip?.showsTuckTab = true
            }
        }
    }

    private var shelvesOnEdgeTouch: Bool {
        PerchSettings.flag(PerchSettings.shelveOnEdgeTouch, default: true)
    }
    /// Still copies of the card at the chosen edges the real one isn't coming out of,
    /// for the length of the first-run demonstration only.
    private var firstRunEdgeGhosts: [ShelfGhostCardWindow] = []
    private let themeStore = ThemeStore()
    private let moveShelfReminder = MoveShelfReminderWindow()
    private var moveShelfReminderShownAt: TimeInterval?
    private let edgeSettings = EdgeSettings()
    /// Recent files in Downloads / Desktop offered as ghost rows and watched live.
    private let arrivals = RecentArrivals()
    private var edgeStrips: [EdgeStripWindow] = []
    /// The strip whose catch zone last held the pointer, tracked from the global pointer
    /// stream because the strips themselves ignore mouse events (see `pointerDidMove`).
    private weak var hoveredStrip: EdgeStripWindow?
    private let mouseMonitor = MouseMonitor()
    private var openTask: Task<Void, Never>?
    /// Polls for Control while the pointer rests in a catch zone that hover reveal
    /// ignored. Pressing a modifier is not a pointer event, so nothing else would notice.
    private var controlRevealWatch: Task<Void, Never>?
    /// Set once the pointer has rested at the edge for `restRevealDelay`; cleared when it
    /// leaves the edge.
    private var restRevealGranted = false
    /// Turns a peeking shelf solid once the pointer has rested on it.
    private var peekWatch: Task<Void, Never>?
    private var peekOnHover: Bool {
        PerchSettings.flag(PerchSettings.peekOnHover, default: false)
    }
    private var retractTask: Task<Void, Never>?
    private var pointerInRegion = false
    /// Holds late hover/measurement callbacks off while a free shelf is fading away;
    /// otherwise switching to edge mode can flash the still-visible panel at its dock.
    private var dismissingFreeShelf = false
    /// Clears `dismissingFreeShelf` once the fade completes. Kept cancelable: a
    /// re-summon inside the window must lift the hold immediately, and a second
    /// dismissal must not have its hold ended early by the first one's timer.
    private var dismissingFreeShelfResetTask: Task<Void, Never>?
    /// True while a system drag is in flight; grows the empty drop target.
    private var dragActive = false
    /// True while an item dragged *off the card* is still in flight. See `dragSessionLive`.
    private var vendSessionActive = false
    /// Delays the visual edge tab so short, ordinary drags stay quiet. If a drag lasts
    /// long enough, the nearest tab appears as a reminder that Perch is available.
    private var edgeTabReminderTask: Task<Void, Never>?
    private var edgeTabReminderVisible = false
    /// Why the shelf is currently out. A hover reveal starts out `unusedHover` and is
    /// undone when the pointer leaves — a hover is a glance, not a decision — until
    /// something is actually done with the card, at which point it keeps the old behavior
    /// and stays out. Every other reveal path is deliberate, hence the default.
    private var revealProvenance: ShelfRetractionPolicy.Reveal = .used
    /// True when the current drag (in "reveal while dragging" mode) opened the shelf.
    /// While true, the shelf follows whichever enabled dock is nearest the pointer.
    private var revealedForDrag = false
    /// Required distance advantage before a live pointer-following shelf changes docks.
    /// This keeps tiny cursor movements at an exact midpoint from bouncing it repeatedly.
    private static let edgeHandoffHysteresis: CGFloat = 48
    private static let edgeTransferDwell = Duration.milliseconds(250)
    /// Tucking a shelf away hides what is on it, so it asks for a deliberate hold and then
    /// two pulses toward the wall — a last chance to pull away — before it retracts.
    private static let edgeShelvingDwell = Duration.milliseconds(450)

    /// Whether the shelf should pop out at the nearest enabled edge the instant a drag
    /// starts (vs. waiting for the pointer to reach the edge tab). User-toggled; defaults on.
    private var revealOnDragStart: Bool {
        PerchSettings.flag(PerchSettings.revealOnDragStart, default: true)
    }
    /// Whether resting the pointer at an enabled edge reveals the shelf at all.
    /// User-toggled; defaults on, as a click-through peek (`peekOnHover`) when that is on.
    private var revealOnHover: Bool {
        PerchSettings.flag(PerchSettings.revealOnHover, default: true)
    }
    private var revealOnRest: Bool {
        PerchSettings.flag(PerchSettings.revealOnRest, default: true)
    }
    /// Hover reveal for this hover: the setting, or Control held to ask for it anyway.
    private var hoverRevealRequested: Bool {
        revealOnHover || restRevealGranted || NSEvent.modifierFlags.contains(.control)
    }
    /// Whether the shake-to-summon gesture is active. User-toggled; defaults off.
    private var shakeToSummonEnabled: Bool {
        PerchSettings.labsFlag(PerchSettings.shakeToSummon)
    }
    /// The edge reminder shown during long drags. User-toggled; defaults on.
    private var showsEdgeReminder: Bool {
        themeStore.showsEdgeTab
    }
    /// Whether a free-floating shelf stays put (as the empty drop tile) after its last
    /// item leaves, instead of dismissing itself. User-toggled; defaults on.
    private var keepsEmptyFreeShelf: Bool {
        PerchSettings.flag(PerchSettings.keepEmptyShelf, default: true)
    }
    /// Whether a populated docked shelf can be deliberately summoned to another enabled
    /// wall. Opt-in so existing shelves remain completely stationary by default.
    private var movesOpenShelfBetweenEdges: Bool {
        PerchSettings.labsFlag(PerchSettings.moveOpenShelfBetweenEdges)
    }
    /// Polls the cursor while the shelf is open so an empty shelf reliably retracts once
    /// the pointer leaves — see `startRetractWatcher`.
    private var retractWatcher: Task<Void, Never>?
    /// Tracks the last empty/non-empty state so open/retract only runs on a real flip.
    private var wasEmpty: Bool?
    /// Latest measured SwiftUI content height, used to size the window to fit.
    private var measuredContentHeight: CGFloat?
    /// Item count at the last store change, to tell removals from insertions.
    private var lastItemCount = 0
    /// The item snapshot emitted by `store.$items`. `@Published` emits before
    /// `store.items` is replaced, so width calculations during that callback must use
    /// this snapshot rather than the temporarily stale property.
    private var sizingItems: [StoredItem] = []
    /// True while a row-removal animation is in flight. The rows animate their shrink,
    /// so the measured height streams a new value every frame; acting on each one would
    /// snap-resize (and re-center) the window per frame — the visible "clunk". Instead
    /// the window animates once to the exact final frame and measured heights are
    /// ignored until the dust settles.
    private var removalResizeInFlight = false
    private var removalResizeTask: Task<Void, Never>?
    /// Invalidates queued insertion re-fits so one multi-item drop produces one window
    /// animation instead of several competing animations with intermediate targets.
    private var insertionResizeGeneration: UInt = 0
    /// Store insertion and recent-arrival removal are one visual row replacement during
    /// a drop. Combine publishes them separately; hold their layout reactions until
    /// both mutations have completed, then resize the panel once.
    private var dropLayoutMutationInFlight = false
    private var dropInsertionResizePending = false
    private struct TopStripTransition {
        let startHeight: CGFloat
        let targetHeight: CGFloat
        let start: TopStripProgress
        let target: TopStripProgress
        /// The panel's bottom edge while it is held still, nil when the whole card is
        /// resizing anyway.
        let bottom: CGFloat?
    }
    /// Active strip reveal synchronized from the panel's real animated height.
    private var topStripTransition: TopStripTransition?
    /// Observes display add/remove/resolution changes so the edge tabs stay correct.
    private var screenObserver: NSObjectProtocol?
    private var preferredScreen: NSScreen?
    private var preferredEdge: ShelfEdge = .left
    /// Where the visible panel actually sits. `preferredScreen`/`preferredEdge` are the
    /// *next reveal* target and get retargeted by any brush over an edge tab's catch
    /// zone, so in-place resizes must use these instead — otherwise a resize can
    /// teleport an open shelf to whichever edge the pointer last passed.
    private var shownScreen: NSScreen?
    private var shownEdge: ShelfEdge = .left
    private var itemsCancellable: AnyCancellable?
    private var styleCancellable: AnyCancellable?
    private var sizePresetCancellable: AnyCancellable?
    private var keepsBigNotchCardVerticalCancellable: AnyCancellable?
    private var stacksItemsCancellable: AnyCancellable?
    private var labelsCancellable: AnyCancellable?
    private var smartNamesCancellable: AnyCancellable?
    private var routeSuggestionsCancellable: AnyCancellable?
    private var grabHandleCancellable: AnyCancellable?
    private var shadowCancellable: AnyCancellable?
    private var edgeTabCancellable: AnyCancellable?
    private var arrivalsCancellable: AnyCancellable?
    private var arrivalNamesCancellable: AnyCancellable?
    private var transformPlaceholdersCancellable: AnyCancellable?
    private var transformPlaceholderResizeTask: Task<Void, Never>?
    private var transformResultDetailsCancellable: AnyCancellable?
    /// Coalesces asynchronous OCR/arrival label changes so the text can settle before
    /// the outer panel smoothly adopts its new content-hugging width.
    private var asynchronousNameResizeTask: Task<Void, Never>?
    /// Coalesces the several writes/renames produced by one browser download.
    private var arrivalRefreshTask: Task<Void, Never>?
    /// Folders that changed since the last debounced scan, for the arrivals trace.
    private var pendingArrivalLocations: Set<ArrivalLocation> = []
    /// A shelf opened only to advertise a new arrival goes away again after a short
    /// glance; adopting, pinning, locking, or hovering it hands control to normal UI.
    private var arrivalAutoHideTask: Task<Void, Never>?
    /// While that temporary arrival preview is active, keep its real shelf on the
    /// enabled edge nearest the live pointer.
    private var arrivalPreviewFollowsPointer = false
    /// Retracts the shelf again after the first-run demonstration — see
    /// `demonstrateShelfLocation`.
    private var firstRunDemoTask: Task<Void, Never>?

    /// Where the shelf is currently anchored: docked to a screen edge, or free-floating
    /// at the cursor (shake-to-summon). The two coexist on the same panel.
    private enum RevealMode { case edge, free }
    private var revealMode: RevealMode = .edge
    /// Edge tabs only make sense while Perch is docked to an edge. Once the user tears
    /// it off or summons it at the cursor, the free-floating card is the drop target.
    private var usesEdgeDock: Bool { revealMode == .edge }
    /// In free mode, the card's top-left corner in screen coords. Persisted across content
    /// resizes (the card grows downward from here) and updated when the user drags it.
    private var freeTopLeft: NSPoint?
    /// The screen a free-floating shelf is pinned to (the one the summon happened on).
    private var summonScreen: NSScreen?
    /// The edge whose width rules the free card inherits: the edge it was torn off
    /// (drag-to-pin) or `.right` for cursor summons — so a pinned card keeps exactly
    /// the look it had docked (the notch card is wider than the side ones).
    private var freeSourceEdge: ShelfEdge = .right
    /// The docked frame captured when a drag-to-pin gesture starts. Non-nil while the
    /// user is dragging the card off its edge; it decides pin vs. snap-back at mouse-up
    /// and holds the auto-retract machinery off while the card is mid-flight.
    private var dragOutDockedFrame: NSRect?
    /// The edge a drag-out started from, excluded from snap candidates for the life of
    /// that drag: releasing near home is settled by `pinDetachDistance`, and an outline
    /// drawn under the card the moment it moves would only be noise. Derived rather than
    /// stored, so it can never outlive the drag it belongs to.
    private var dragOutSourceTarget: (screen: NSScreen, kind: DockSnapTargetKind)? {
        guard dragOutDockedFrame != nil, let shownScreen else { return nil }
        return (shownScreen, .edge(shownEdge))
    }
    /// True while the free-floating shelf is locked in place ("Lock Position"): the
    /// grab handle hides and whole-card drags (and cursor summons) are refused, making
    /// the card a fixture — like another edge — until it's unlocked or closed.
    private var freeShelfLocked = false
    /// True while the visible free shelf exists only as the settings Appearance
    /// preview; closing the settings window clears it away again. Locking the shelf,
    /// re-summoning it, or storing an item in it adopts it as a real shelf.
    private var shelfIsSettingsPreview = false
    /// Observes user-initiated window moves so a dragged free shelf keeps its new origin.
    private var windowMoveObserver: NSObjectProtocol?
    /// Mirrors the panel's actual animated size into the dock preview frame-by-frame.
    private var windowResizeObserver: NSObjectProtocol?
    /// When snapped beside the system Dock, identifies which live end Perch follows.
    private var dockAttachment: DockSnapTargetKind?
    /// Streams the Dock's Accessibility position into the panel so both auto-hide
    /// animations share the same progress.
    private var dockTrackingTask: Task<Void, Never>?

    init() throws {
        if let rawEdge = UserDefaults.standard.string(
            forKey: Self.preferredEdgeKey
        ), let storedEdge = ShelfEdge(rawValue: rawEdge) {
            preferredEdge = storedEdge
            shownEdge = storedEdge
        }
        holding = try HoldingDirectory.standard()
        store = ItemStore(holding: holding)
        ledger = ProvenanceLedger(holding: holding)
        savedShelves = SavedShelvesCoordinator(
            store: store,
            library: SavedShelfLibrary(root: holding)
        )
        smartPerch = SmartPerchCoordinator(
            databaseURL: holding.smartEventLogFile,
            arrivals: arrivals,
            store: store,
            themeStore: themeStore
        )
        clipboard = ClipboardCoordinator(
            databaseURL: holding.clipboardHistoryFile, shelfFilesDirectory: holding.root
        )
        reportProblemWindow = ReportProblemWindowController(clipboard: clipboard)
        settingsWindow = SettingsWindowController(
            themeStore: themeStore,
            edgeSettings: edgeSettings,
            smartPerch: smartPerch,
            clipboard: clipboard,
            shelfHotKey: shelfHotKey
        )
        mergePDFWindow = MergePDFWindowController()
        splitPDFWindow = SplitPDFWindowController()
        snapshotter = PasteboardSnapshotter()
        promiseMaterializer = FilePromiseMaterializer()
        panel = ShelfPanel(contentRect: Self.initialPanelFrame())
        windowController = ShelfWindowController(panel: panel)
        cardPull = ShelfCardPull(windowController: windowController)
        dropView = ShelfDropView(frame: panel.contentView?.bounds ?? .zero)
        hostView = ShelfHostView(
            store: store,
            themeStore: themeStore,
            ledger: ledger,
            arrivals: arrivals,
            smartNames: smartPerch.smartNames,
            routeSuggestions: smartPerch.routeSuggestions
        )
        pile = ShelfPileController(
            card: panel,
            themeStore: themeStore,
            thumbnails: hostView.thumbnails
        )
        transformCoordinator = ShelfTransformCoordinator(
            holding: holding,
            store: store,
            snapshotter: snapshotter,
            interaction: hostView.interaction
        )
        dropView.autoresizingMask = [.width, .height]
        // Layer-backed so the reveal/hide can animate a content-layer transform.
        dropView.wantsLayer = true
        dropView.dropHandler = self

        // Pin the host to fill the content view exactly (constraints, not autoresizing,
        // so it can't drift when the window resizes to fit its contents).
        hostView.translatesAutoresizingMaskIntoConstraints = false
        dropView.addSubview(hostView)
        NSLayoutConstraint.activate([
            hostView.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            hostView.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            hostView.topAnchor.constraint(equalTo: dropView.topAnchor),
            hostView.bottomAnchor.constraint(equalTo: dropView.bottomAnchor)
        ])
        panel.contentView = dropView

        connectSavedShelves()

        transformCoordinator.onProduceOutput = { [weak self] action, sources, output in
            self?.smartPerch.handleDerivedOutput(
                action: action,
                sources: sources,
                output: output
            )
        }

        hostView.onRecordSuccessfulRoutes = { [weak self] routes in
            self?.smartPerch.recordSuccessfulRoutes(routes)
        }

        hostView.onRenameItem = { [weak self] item, text in
            self?.renameItem(item, to: text)
        }

        hostView.onCopyItems = { [weak self] items in self?.clipboard.copy(items) }
        clipboard.onPin = { [weak self] clip, movesFiles in
            self?.pinClip(clip, movesFiles: movesFiles) ?? false
        }
        hostView.onCardInteraction = { [weak self] in
            self?.markRevealUsed()
        }

        hostView.onVendSessionChange = { [weak self] active in
            guard let self else { return }
            if active { self.markRevealUsed() }
            self.setVendSessionActive(active)
        }

        // "Close Shelf" in the context menu dismisses the free shelf without removing
        // any stored items.
        hostView.onCloseFreeShelf = { [weak self] in self?.dismissFreeShelf() }

        // An empty tile can also be dismissed by clicking its body — unless it's locked
        // in place, which makes it a fixture that ignores stray clicks. (A press that
        // moves is a drag, not a click; the host view already tells those apart.)
        hostView.onDismissEmptyFree = { [weak self] in
            guard let self, !self.freeShelfLocked else { return }
            self.dismissFreeShelf()
        }

        // Deleting the last item hides the card before the store empties, so the
        // empty-state swap happens off-screen instead of flashing mid-dismissal.
        // (Unless a free shelf is set to stay when empty — then it remains on screen
        // and shrinks to the empty tile in place.)
        hostView.onWillRemoveLastItem = { [weak self] in
            guard let self, !self.savedShelves.showsMainOnceEmptied else { return false }
            if self.revealMode == .free {
                guard !self.keepsEmptyFreeShelf else { return false }
                self.dismissFreeShelf()
            } else {
                self.hideShelf(animated: true, reason: "last item removed")
            }
            return true
        }
        hostView.onVendPrehideNeedsRecovery = { [weak self] in
            self?.revealIfNeeded(reason: "recovered after drag")
        }
        hostView.onReturnFailedAfterHide = { [weak self] in
            self?.revealIfNeeded(reason: "return failed")
        }

        // Dragging the card with the configured gesture (handle or Control-drag) moves
        // the whole card. From an edge it tears the docked shelf off: past a small
        // distance it pins where it's dropped as a free-floating shelf; otherwise it
        // snaps back. A free shelf moves freely unless it is released near an enabled
        // dock, where it snaps home and resumes normal edge behavior.
        // A free shelf stays movable in either gesture mode unless the user explicitly
        // locks it in place.
        hostView.canBeginShelfDrag = { [weak self] in
            guard let self, self.panel.isVisible else { return false }
            if self.revealMode == .free { return !self.freeShelfLocked }
            return true
        }

        // "Lock Position" on a free shelf: freeze it where it stands (bar hidden, no
        // card drags) until unlocked or closed.
        hostView.onToggleLock = { [weak self] in
            self?.toggleFreeShelfLock()
        }
        hostView.onShelfDragBegan = { [weak self] in
            guard let self else { return }
            self.cardPull.end()
            self.moveShelfReminder.dismiss()
            let moves = UserDefaults.standard.integer(forKey: PerchSettings.shelfMoveCount)
            if moves < MoveShelfReminderPolicy.retireAfterMoves {
                UserDefaults.standard.set(moves + 1, forKey: PerchSettings.shelfMoveCount)
            }
            self.cancelEdgeTransfer(resetWallExit: true)
            self.detachFromSystemDock(makeVisible: false)
            self.clearDockSnapPreview()
            if self.revealMode == .edge {
                self.dragOutDockedFrame = self.panel.frame
            }
            self.cancelOpen()
            self.cancelRetract()
        }
        hostView.onShelfDragMoved = { [weak self] in
            self?.updateDockSnapPreview()
        }
        hostView.onShelfDragEnded = { [weak self] in
            self?.shelfDragDidEnd()
        }

        hostView.onCardHoverChanged = { [weak self] _ in
            self?.resizeForTopStrip()
        }
        hostView.onHoverRest = { [weak self] in self?.offerMoveShelfReminder() }
        hostView.onHoverRestEnded = { [weak self] in self?.moveShelfReminder.dismiss() }

        hostView.onContextMenuClosed = { [weak self] in
            self?.contextMenuDidClose()
        }

        hostView.onFileItemAtSuggestedRoute = { [weak self] item in
            self?.fileItemAtSuggestedRoute(item)
        }
        hostView.onPerformTransform = { [weak self] action, items, outputMode in
            guard let self else { return }
            if case .splitPDF = action, let item = items.first {
                self.splitPDFWindow.show(item: item) { [weak self] item, plan in
                    self?.transformCoordinator.perform(
                        .splitPDF(plan),
                        on: [item],
                        outputMode: .duplicate
                    )
                }
            } else if action == .mergePDF {
                self.mergePDFWindow.show(items: items) { [weak self] orderedItems in
                    self?.transformCoordinator.perform(
                        .mergePDF,
                        on: orderedItems,
                        outputMode: outputMode
                    )
                }
            } else {
                self.transformCoordinator.perform(action, on: items, outputMode: outputMode)
            }
        }

        // Grow/shrink the window to the SwiftUI content's actual measured height.
        hostView.onContentHeight = { [weak self] height in
            self?.contentHeightDidChange(height)
        }

        hostView.onShowSettings = { [weak self] in
            self?.settingsWindow.show()
        }
        hostView.onShowShortcuts = { [weak self] in
            self?.shortcutsWindow.show()
        }
        hostView.onShowTroubleshooting = { [weak self] in
            self?.settingsWindow.showTroubleshooting()
        }
        hostView.onShowWelcome = { [weak self] in
            self?.onShowWelcome?()
        }
        hostView.onReportProblem = { [weak self] in
            self?.reportProblemWindow.show()
        }
        menuBarIcon.onReportProblem = { [weak self] in
            self?.reportProblemWindow.show()
        }
        settingsWindow.onReportProblem = { [weak self] in
            self?.reportProblemWindow.show()
        }
        settingsWindow.onShowWelcome = { [weak self] in
            self?.onShowWelcome?()
        }
        menuBarIcon.onShowWelcome = { [weak self] in
            self?.onShowWelcome?()
        }
        menuBarIcon.onToggleShelf = { [weak self] point in
            self?.toggleShelf(near: point, reason: "menu bar")
        }
        shelfHotKey.onPress = { [weak self] in
            self?.toggleShelf(near: NSEvent.mouseLocation, reason: "shortcut")
        }
        menuBarIcon.isShelfVisible = { [weak self] in
            self?.panel.isVisible == true
        }
        menuBarIcon.onDrop = { [weak self] pasteboard in
            guard let self else { return false }
            self.droppingViaMenuBar = true
            defer { self.droppingViaMenuBar = false }
            return self.handleDrop(pasteboard, fromPerch: false)
        }
        menuBarIcon.onShowSettings = { [weak self] in
            self?.settingsWindow.show()
        }
        menuBarIcon.onShowShortcuts = { [weak self] in
            self?.shortcutsWindow.show()
        }
        menuBarIcon.onShowTroubleshooting = { [weak self] in
            self?.settingsWindow.showTroubleshooting()
        }
        dropView.onUnclaimedPress = { [weak hostView] event in hostView?.unclaimedPressBegan(event) }
        hostView.onTripleClick = { [weak self] in
            self?.putShelfAway(popping: true)
        }
        hostView.onFirstClick = { [weak self] in
            self?.windowController.pressTowardPutAway(clickCount: 1)
        }
        hostView.onSecondClick = { [weak self] in
            self?.windowController.pressTowardPutAway(clickCount: 2)
        }
        hostView.onVendLanded = { [weak self] in
            self?.menuBarPinRoundTripCompleted() ?? false
        }

        // Recent downloads can be adopted individually or as one temporal session.
        hostView.onAdoptArrival = { [weak self] offer, session, copying in
            PerchLog.action(copying ? "copied a new file onto shelf" : "added a new file to shelf")
            return self?.adoptArrival(offer, from: session, copying: copying)
        }
        hostView.onAdoptArrivalSession = { [weak self] session, copying in
            PerchLog.action("\(copying ? "copied" : "added") \(session.offers.count) new files to shelf")
            return self?.adoptArrivalSession(session, copying: copying) ?? []
        }
        hostView.onExpandArrivalSession = { [weak self] session in
            self?.expandArrivalSession(session)
        }
        hostView.onDismissArrival = { [weak self] ghost in
            PerchLog.action("dismissed a new file")
            self?.dismissArrival(ghost)
        }

        // A file put back where it came from must not bounce straight back as an offer.
        store.onFilesRestored = { [weak self] urls in
            self?.arrivals.excludePermanently(urls.map(\.path))
        }

        // Shelf settings preview: pop the real shelf out beside the settings
        // window so the options visibly tweak the actual card. Never summons over an
        // existing shelf (visible shelves — locked ones included — already preview).
        settingsWindow.onAppearancePaneSelected = { [weak self] windowFrame in
            guard let self, !self.panel.isVisible else { return }
            self.summonAtCursor(NSPoint(x: windowFrame.maxX + 72, y: windowFrame.maxY - 16))
            self.shelfIsSettingsPreview = true
        }

        // The preview shelf leaves when the Shelf tab is deselected or the
        // settings window closes — unless the user adopted it in the meantime
        // (locked it or put something on it).
        settingsWindow.onAppearancePaneDeselected = { [weak self] in
            self?.clearSettingsPreviewShelf()
        }
        settingsWindow.onWindowClosed = { [weak self] in
            self?.clearSettingsPreviewShelf()
        }

        // Reinstall the edge tabs whenever the user enables/disables an edge dock.
        edgeSettings.onChange = { [weak self] in
            self?.rebuildEdgeStrips()
        }

        smartPerch.onPresentationChanged = { [weak self] in
            self?.scheduleAsynchronousNameResize()
        }
        smartPerch.onActivityChanged = { [weak self] active in
            self?.hostView.routeLearningActive = active
        }
        smartPerch.bootstrap()
    }

    /// Build the windows, load the store, and start observing drags.
    func start() {
        do {
            try ShelfPersistenceLoader.load(store: store, ledger: ledger)
            NSLog("Perch loaded \(store.items.count) stored item(s)")
        } catch {
            NSLog("Perch failed to load stored items: \(error)")
        }
        savedShelves.restoreAtLaunch()
        smartPerch.loadExistingState()
        clipboard.bootstrap()

        // Panel geometry is app-computed (a floating card), not user-movable, so we
        // always use the freshly computed frame rather than a stale persisted one.
        windowController.hide(animated: false)
        installEdgeStripIfNeeded()
        menuBarIcon.start()
        shelfHotKey.register()

        // Rebuild the edge tabs when displays are added/removed or change resolution,
        // so they never sit at stale positions or on a screen that no longer exists.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.rebuildEdgeStrips() }
        }

        // A hidden shelf opens at the enabled dock nearest the drag, then follows the
        // nearest dock as the pointer crosses between edges or screens.
        mouseMonitor.onDragSessionChange = { [weak self] active in
            guard let self else { return }
            self.setDragActive(active)
            if active {
                self.menuBarIcon.bounce()
                self.beginEdgeTabReminder()
                if self.usesEdgeDock, self.revealOnDragStart {
                    self.revealForDrag(at: NSEvent.mouseLocation)
                }
            } else {
                self.endEdgeTabReminder()
                self.dragDidEnd()
            }
        }
        mouseMonitor.onDragMoved = { [weak self] point in
            guard let self else { return }
            if self.usesEdgeDock, self.edgeTabReminderVisible {
                self.showNearestTab(to: point)
            } else {
                self.setTabsShown(false)
            }
            if self.revealedForDrag {
                self.followNearestEdge(to: point)
            }
            self.pointerDidMove(to: point, duringDrag: true)
        }
        mouseMonitor.onMouseMoved = { [weak self] point in
            guard let self else { return }
            if self.arrivalPreviewFollowsPointer {
                self.followNearestEdge(to: point, rememberingAsPreferred: false)
            }
            if !self.updateEdgeShelving(to: point) {
                self.updateEdgeTransfer(to: point)
            }
            self.pointerDidMove(to: point, duringDrag: false)
        }
        // Shake the cursor to summon the shelf right where the pointer is (when enabled).
        mouseMonitor.onSummonAtCursor = { [weak self] point in
            guard let self, self.shakeToSummonEnabled else { return }
            self.summonAtCursor(point)
        }
        mouseMonitor.start()

        arrivals.startWatching { [weak self] location in
            self?.arrivalDirectoryDidChange(location)
        }

        // Keep a dragged free shelf's chosen position: when the user moves the panel via
        // the grab handle, remember its new top-left so content resizes grow from there.
        windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.captureFreeOrigin() }
        }
        windowResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            // The observer is explicitly delivered on the main queue; stay synchronous
            // with AppKit's resize tick so the outline cannot trail the panel by a frame.
            MainActor.assumeIsolated {
                self?.syncTopStripToLivePanelSize()
                self?.syncDockPreviewToLivePanelSize()
            }
        }

        // Resize the card to hug its contents on every change, and stay open while it
        // holds items / retract when empty. Subscribing fires immediately with the
        // loaded items.
        itemsCancellable = store.$items
            .sink { [weak self] items in
                self?.shelfItemsDidChange(items)
            }

        // Switching styles changes the card's metrics — the compact/empty width is
        // derived from the theme's padding + icon size, and row heights differ — so
        // re-fit the open window. Same willSet/next-pass dance as the labels toggle;
        // the old theme's measured height is dropped so the new theme's estimate
        // drives the re-fit until SwiftUI reports the fresh measurement.
        styleCancellable = themeStore.$style
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.measuredContentHeight = nil
                self?.resizeToFitVisible()
            }

        // Size is one discrete choice now rather than two sliders streaming values, so
        // this re-fit animates: there is no thumb for the card to track. Changing it does
        // not change the content's natural height (the height floor is pure window
        // frame), so the measured height stays valid. Same willSet/next-pass dance as the
        // others.
        sizePresetCancellable = themeStore.$sizePreset
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.resizeToFitVisible()
            }
        stacksItemsCancellable = themeStore.$stacksItems
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // The natural height switches between a full list and a one-row deck.
                // Drop the old measurement so the matching estimate drives the resize
                // until SwiftUI reports the new layout.
                self?.measuredContentHeight = nil
                self?.resizeToFitVisible()
            }

        keepsBigNotchCardVerticalCancellable = themeStore.$keepsBigNotchCardVertical
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.resizeToFitVisible()
            }

        // Toggling names on/off changes the card's width — re-fit the open window.
        // `@Published` emits on willSet, so hop to the next main-queue pass; resizing
        // synchronously would read the OLD `showsLabels` and keep the stale width.
        labelsCancellable = themeStore.$showsLabels
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.resizeToFitVisible()
            }

        // OCR/window-context names arrive after the item itself. Re-fit once the label
        // projection changes so the panel follows the generated name instead of keeping
        // the width of the temporary screenshot filename.
        smartNamesCancellable = smartPerch.smartNames.$suggestionsByItemID
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleAsynchronousNameResize()
            }

        // A learned route reserves a second trailing slot, so the card's width follows
        // suggestions appearing and being resolved. Same deferred re-fit as Smart Names.
        routeSuggestionsCancellable = smartPerch.routeSuggestions.$suggestionsByItemID
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleAsynchronousNameResize()
            }

        // Showing/hiding the grab handle changes the card's height by the handle strip —
        // same willSet/next-pass dance as the labels toggle. The stale measured height
        // (still including/excluding the old strip) is dropped so the estimate drives
        // one animated re-fit instead of waiting for the snap.
        grabHandleCancellable = themeStore.$showsGrabHandle
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                // @Published emits before the stored value changes. Reconcile on the
                // next main pass so disabling while hovered animates the live handle
                // lane closed (and enabling while hovered opens it) from the new state.
                DispatchQueue.main.async { [weak self] in
                    self?.reconcileTopStrip()
                }
            }

        // The native window shadow is user-toggleable; apply the stored value now and on
        // every change. Fires immediately (no dropFirst) so the panel matches the setting
        // at launch.
        shadowCancellable = themeStore.$showsShadow
            .sink { [weak self] shows in
                self?.panel.hasShadow = shows
            }

        // Flipping the edge tab off mid-drag hides it right away. Turning it back on
        // starts a fresh reminder delay instead of flashing the tab immediately.
        edgeTabCancellable = themeStore.$showsEdgeTab
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.dragActive {
                    self.beginEdgeTabReminder()
                } else {
                    self.setTabsShown(false)
                }
            }

        // Ghost rows appearing/leaving change the card's height (and, when empty, its
        // width). Same willSet/next-pass dance as the toggles above.
        arrivalsCancellable = arrivals.$visibleGhosts
            .dropFirst()
            .sink { [weak self] _ in
                guard let self,
                      !self.dragActive,
                      !self.dropLayoutMutationInFlight else {
                    return
                }
                self.resizeToFitVisible()
            }
        arrivalNamesCancellable = arrivals.$smartNamesByPath
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleAsynchronousNameResize()
            }
        transformPlaceholdersCancellable = hostView.interaction.$transformPlaceholders
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.transformPlaceholdersDidChange()
            }
        transformResultDetailsCancellable = hostView.interaction.$transformResultDetails
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.resizeToFitVisible()
            }

    }

    func shutDown() {
        clipboard.shutDown()
        transformPlaceholderResizeTask?.cancel()
        transformCoordinator.shutDown()
    }

    private func transformPlaceholdersDidChange() {
        let isEmpty = store.items.isEmpty && hostView.transformPlaceholderCount == 0
        if isEmpty != wasEmpty {
            wasEmpty = isEmpty
            shelfContentDidChange(isEmpty: isEmpty)
        }
        transformPlaceholderResizeTask?.cancel()
        transformPlaceholderResizeTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            self.transformPlaceholderResizeTask = nil
            guard !self.removalResizeInFlight else { return }
            self.resizeToFitVisible(animated: true)
        }
    }

    // MARK: Recent arrivals (ghost rows)

    /// Re-scan the watched folders for offerable files. Called on each fresh reveal
    /// (`markRevealed` spends one of every shown file's limited offer chances) and after
    /// mutations that change what should be offered.
    private func refreshArrivals(markRevealed: Bool = false) {
        arrivals.refresh(excluding: arrivalExclusions(), markRevealed: markRevealed)
        smartPerch.prepareArrivalSmartNames()
    }

    /// A watched folder changed. Wait for Chrome's temporary download + rename burst
    /// to settle, then update a visible shelf or briefly reveal a hidden one.
    private func arrivalDirectoryDidChange(_ location: ArrivalLocation) {
        pendingArrivalLocations.insert(location)
        arrivalRefreshTask?.cancel()
        arrivalRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard let self, !Task.isCancelled else { return }
            let folders = self.pendingArrivalLocations.map(\.rawValue).sorted()
            self.pendingArrivalLocations = []

            let previousIDs = Set(
                self.arrivals.sessions.flatMap(\.offers).map(\.id)
            )
            self.refreshArrivals()
            let newIDs = Set(
                self.arrivals.sessions.flatMap(\.offers).map(\.id)
            ).subtracting(previousIDs)
            let trace = { (outcome: String) in
                self.traceArrivalScan(folders: folders, newIDs: newIDs, outcome: outcome)
            }
            guard self.arrivals.enabled else { return trace("arrivals off") }
            guard !newIDs.isEmpty else { return trace("nothing new") }

            if self.panel.isVisible {
                // Includes locked free shelves: they never re-enter a reveal path, so
                // the watcher is what makes their ghost rows appear and resize in place.
                self.resizeToFitVisible()
                return trace("shelf already open, rows added")
            }

            guard self.shelvedStrip == nil else {
                return trace("not revealed, shelf is on the strip")
            }
            self.refreshArrivals(markRevealed: true)
            guard !self.arrivals.visibleGhosts.isEmpty else {
                return trace("not revealed, no ghosts left")
            }
            self.arrivalPreviewFollowsPointer = true
            guard self.revealAtNearestEdge(to: NSEvent.mouseLocation),
                  self.panel.isVisible
            else {
                self.arrivalPreviewFollowsPointer = false
                return trace("not revealed, no enabled edge")
            }
            self.scheduleArrivalAutoHide()
            PerchLog.action("shelf shown (new file arrived, \(self.shownEdge))")
            trace("revealed")
        }
    }

    private func traceArrivalScan(folders: [String], newIDs: Set<String>, outcome: String) {
        let names = newIDs.map { ($0 as NSString).lastPathComponent }.sorted()
        var line = folders.joined(separator: ",") + "  " + outcome
        if !names.isEmpty {
            line += "  new=" + names.joined(separator: ", ")
        }
        PerchLog.arrivals.record(line)
        for skip in arrivals.lastScanSkips {
            PerchLog.arrivals.record("  skipped " + skip)
        }
    }

    private func scheduleArrivalAutoHide() {
        arrivalAutoHideTask?.cancel()
        arrivalAutoHideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.arrivalPreviewFollowsPointer = false
            self.arrivalAutoHideTask = nil
            guard self.panel.isVisible,
                  self.shouldAutomaticallyRetractShelf(
                    pointerInKeepAliveRegion: self.pointerInRegion
                  )
            else {
                PerchLog.arrivals.record("preview kept open")
                return
            }
            self.hideShelf(animated: true, reason: "new file preview timed out")
            PerchLog.arrivals.record("preview hid after 5s")
        }
    }

    /// Paths the shelf must never offer: files Perch recently vended, the origins of
    /// owned items, and originals deliberately left in place by reference mode.
    private func arrivalExclusions() -> Set<String> {
        var excluded = Set<String>()
        let cutoff = Date().addingTimeInterval(-RecentArrivals.window - 60)
        for entry in ledger.entries where entry.vendedAt > cutoff {
            excluded.insert(entry.destination)
        }
        for item in store.items {
            excluded.formUnion(item.sourcePaths)
        }
        return excluded.union(savedShelves.pathsHeldByClosedShelves())
    }

    /// Bring an offered file aboard: move it into a fresh item directory (Finder-drop
    /// semantics — ownership moves, origin recorded so ✕ can put it back; copy fallback
    /// if the move is refused) and insert the item at the front.
    @discardableResult
    private func adoptArrival(
        _ offer: ArrivalOffer,
        from session: ArrivalSession,
        copying: Bool = false,
        refreshAfterAdoption: Bool = true,
        recordsInteraction: Bool = true
    ) -> StoredItem? {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: offer.url.path) else {
            refreshArrivals()
            return nil
        }

        let directory = store.newItemDirectory()
        let filesDir = directory.url.appendingPathComponent("files", isDirectory: true)
        let destination = filesDir.appendingPathComponent(offer.name, isDirectory: false)
        var originPaths: [String: String]? = [offer.name: offer.url.path]
        do {
            if copying {
                try fileManager.copyItem(at: offer.url, to: destination)
                originPaths = nil
            } else {
                do {
                    try fileManager.moveItem(at: offer.url, to: destination)
                } catch {
                    NSLog("Perch could not move arrival \(offer.url.path) (\(error)); copying instead")
                    try fileManager.copyItem(at: offer.url, to: destination)
                    originPaths = nil
                }
            }
        } catch {
            NSLog("Perch failed to adopt arrival \(offer.url.path): \(error)")
            try? fileManager.removeItem(at: directory.url)
            return nil
        }

        let contentType = (try? destination.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: destination.pathExtension)
        let metadata = ItemMetadata(
            id: directory.id,
            createdAt: Date(),
            title: offer.name,
            representations: [],
            backingFileNames: [offer.name],
            primaryFileType: contentType?.identifier,
            originPaths: originPaths
        )
        let metaURL = directory.url.appendingPathComponent("meta.json", isDirectory: false)
        do {
            try JSONEncoder().encode(metadata).write(to: metaURL, options: .atomic)
        } catch {
            NSLog("Perch failed to persist adopted arrival metadata: \(error)")
        }

        let item = StoredItem(metadata: metadata, directoryURL: directory.url)
        registerScreenshotPresentationIfNeeded(for: item)
        let prefetchedOCRResult = smartPerch.takeArrivalAnalysis(
            forPath: offer.id,
            adoptingAs: item.id
        )
        store.insert(item, at: nil)
        recordSmartDrop(
            item,
            context: DropRecordingContext(
                batchID: session.id,
                occurredAt: metadata.createdAt,
                sourceApplication: nil
            ),
            payloadKind: .recentArrival,
            screenshotCaptureContexts: [offer.screenshotCaptureContext],
            prefetchedOCRResults: [prefetchedOCRResult]
        )
        if recordsInteraction {
            recordArrivalSessionInteraction(
                session,
                action: .adoptedOne,
                affectedFileCount: 1
            )
        }
        // A copy leaves the original in the folder, and with no origin path recorded
        // nothing else would stop it being offered again.
        if originPaths == nil {
            arrivals.excludePermanently([offer.url.path])
        }
        if refreshAfterAdoption {
            refreshArrivals()
        }
        NSLog("Perch adopted arrival \(offer.name)")
        return item
    }

    private func adoptArrivalSession(
        _ session: ArrivalSession,
        copying: Bool = false
    ) -> [StoredItem] {
        // Each individual insert goes to the front, so process oldest-first to leave
        // the session's newest-first presentation order intact on the shelf.
        let adopted = session.offers.reversed().compactMap { offer in
            adoptArrival(
                offer,
                from: session,
                copying: copying,
                refreshAfterAdoption: false,
                recordsInteraction: false
            )
        }
        refreshArrivals()
        guard !adopted.isEmpty else { return [] }
        recordArrivalSessionInteraction(
            session,
            action: .adoptedAll,
            affectedFileCount: adopted.count
        )
        return adopted
    }

    private func expandArrivalSession(_ session: ArrivalSession) {
        arrivals.expand(session)
        smartPerch.prepareArrivalSmartNames()
        recordArrivalSessionInteraction(
            session,
            action: .expanded,
            affectedFileCount: 0
        )
    }

    private func renameItem(_ item: StoredItem, to text: String) {
        guard let original = item.metadata.backingFileNames.first,
              let filename = ShelfRenamePolicy.filename(for: text, original: original)
        else { return }
        let acceptedSuggestion = smartPerch.plannedRename(of: item, to: filename)
        do {
            let renamed = try store.renameSingleBackingFile(of: item, to: filename)
            if let acceptedSuggestion {
                smartPerch.didAcceptRename(
                    acceptedSuggestion,
                    acceptedFilename: renamed.metadata.title
                )
            } else {
                smartPerch.dismissFilenameSuggestion(for: item)
                smartPerch.smartNames.remove(for: item.id)
            }
            PerchLog.action("renamed an item")
        } catch {
            NSLog("Perch could not rename \(original) to \(filename): \(error)")
            NSSound.beep()
        }
    }

    private func dismissArrival(_ ghost: ArrivalGhost) {
        let session = ghost.session
        switch ghost {
        case let .offer(offer, _):
            arrivals.dismiss(offer)
            recordArrivalSessionInteraction(
                session,
                action: .dismissedOne,
                affectedFileCount: 1
            )
        case .summary:
            arrivals.dismiss(session)
            recordArrivalSessionInteraction(
                session,
                action: .dismissedAll,
                affectedFileCount: session.offers.count
            )
        }
    }

    private func recordArrivalSessionInteraction(
        _ session: ArrivalSession,
        action: ArrivalSessionAction,
        affectedFileCount: Int
    ) {
        smartPerch.recordArrivalSessionInteraction(
            session,
            action: action,
            affectedFileCount: affectedFileCount
        )
    }

    /// Carry out a learned route: move the item's files into the folder it has always
    /// gone to, then let Smart Perch record the trip.
    private func fileItemAtSuggestedRoute(_ item: StoredItem) {
        guard let filing = smartPerch.beginFilingAtSuggestedRoute(item) else {
            return
        }

        let moved = store.fileItems([item], into: filing.folder)
        guard !moved.isEmpty else {
            smartPerch.abandonFiling(filing)
            return
        }

        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
        smartPerch.didFileAtSuggestedRoute(filing)
    }

    /// React to the item list changing: shrink smoothly on removals, and run the
    /// open/retract logic when the empty↔non-empty state actually flips. (Growth on
    /// insertions is driven separately by the SwiftUI content's measured height — see
    /// `contentHeightDidChange`.)
    private func shelfItemsDidChange(_ items: [StoredItem]) {
        let previousCount = lastItemCount
        sizingItems = items
        smartPerch.itemsDidChange(items, countChanged: items.count != previousCount)
        lastItemCount = items.count
        let isEmpty = items.isEmpty && hostView.transformPlaceholderCount == 0
        if items.count < previousCount, !isEmpty {
            animateRemovalResize()
        } else if items.count > previousCount {
            // New content arriving cancels any in-flight removal shrink so the card can
            // grow for it right away.
            endRemovalResize()
            if dropLayoutMutationInFlight {
                dropInsertionResizePending = true
            } else {
                scheduleInsertionResize()
            }
        }
        guard isEmpty != wasEmpty else { return }
        wasEmpty = isEmpty
        shelfContentDidChange(isEmpty: isEmpty)
    }

    /// Grow smoothly from the exact fixed-row estimate whenever items are inserted.
    /// Previously insertion growth either depended solely on SwiftUI's constrained
    /// natural-height preference or snapped the panel directly to its new frame.
    ///
    /// Drops arrive in the drag event-tracking runloop mode, so perform the frame change
    /// in the default mode. While the one deliberate resize animates, measured-height
    /// callbacks are suppressed so they cannot snap the panel to an intermediate frame.
    private func scheduleInsertionResize() {
        insertionResizeGeneration &+= 1
        let generation = insertionResizeGeneration
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.insertionResizeGeneration == generation else {
                    return
                }
                self.suppressMeasuredHeightResizes()
                self.resizeToFitVisible(animated: true)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    self?.hostView.clampScrollToTopIfContentFits()
                }
            }
        }
    }

    private func beginDropLayoutMutation() {
        dropLayoutMutationInFlight = true
    }

    private func endDropLayoutMutation() {
        dropLayoutMutationInFlight = false
        guard dropInsertionResizePending else { return }
        dropInsertionResizePending = false
        scheduleInsertionResize()
    }

    /// The SwiftUI content reported a new natural height — size the visible window to
    /// fit it exactly.
    private func contentHeightDidChange(_ height: CGFloat) {
        guard height > 0 else { return }
        measuredContentHeight = height
        // A drop mid-drag can leave the overflow ScrollView scrolled (see
        // clampScrollToTopIfContentFits) — heal it as soon as the content resizes.
        hostView.clampScrollToTopIfContentFits()
        // A removal already animated the window to its exact final frame; the heights
        // streaming out of the rows' shrink animation must not fight it.
        guard !removalResizeInFlight else { return }
        // Snap, don't animate: this fires when rows are added/removed, and animating the
        // frame there makes the fading row appear to slide as the card re-centers.
        //
        // Deferred to the default runloop mode: a drop landing mid-drag delivers this
        // while the drag session is tearing down (event-tracking mode), and a setFrame
        // issued there double-applies the height delta to the contentView via
        // autoresizing — shearing the card one row upward, permanently. Waiting for the
        // default mode means the window grows a few ms after the drag ends instead.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.removalResizeInFlight else { return }
                self.resizeToFitVisible(animated: false)
            }
        }
    }

    /// Row-removal resize: one smooth window animation to the exact final frame, in step
    /// with the rows' own slide (same duration + ease). The frame keeps the card's *top*
    /// edge where it is — rows above the deleted one don't move at all, the rows below
    /// slide up, and the card's bottom follows the last row — instead of re-centering,
    /// which made every remaining row shift.
    private func animateRemovalResize() {
        guard panel.isVisible, dragOutDockedFrame == nil else { return }
        let target: NSRect
        if revealMode == .free {
            removalResizeInFlight = true
            target = freePanelFrame()
        } else if let screen = Self.liveScreen(shownScreen) {
            removalResizeInFlight = true
            target = removalFrameKeepingTop(on: screen)
        } else {
            return
        }
        removalResizeTask?.cancel()
        removalResizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.endRemovalResize()
        }
        windowController.resize(
            to: target,
            animated: true,
            duration: Self.removalAnimationDuration,
            timing: CAMediaTimingFunction(name: .easeOut)
        )
    }

    /// Matches the rows' removal animation in ShelfContentView (easeOut 0.18s) so the
    /// card's bottom edge and the last row arrive together.
    private static let removalAnimationDuration: CFTimeInterval = 0.18

    /// Ignore the measured heights streaming out of an in-flight SwiftUI layout
    /// animation (the bar fading in on pin, or out on lock): each tick would
    /// snap-resize the window out from under the one deliberate animated resize
    /// running alongside. While suppressed, `fittedContentHeight` sizes from the
    /// estimate — which already reflects the bar's final state — so that resize
    /// targets the exact final frame; `endRemovalResize` trues up once settled.
    private func suppressMeasuredHeightResizes() {
        removalResizeInFlight = true
        removalResizeTask?.cancel()
        removalResizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.endRemovalResize()
        }
    }

    /// The rows have settled — resume measured-height-driven sizing and true-up once
    /// (a no-op when the animation landed where expected).
    private func endRemovalResize() {
        removalResizeTask?.cancel()
        removalResizeTask = nil
        guard removalResizeInFlight else { return }
        removalResizeInFlight = false
        guard panel.isVisible else {
            topStripTransition = nil
            hostView.setTopStrip(desiredTopStrip)
            return
        }
        if let transition = topStripTransition {
            hostView.setTopStrip(transition.target)
            topStripTransition = nil
            measuredContentHeight = nil
            if let bottom = transition.bottom {
                resizeToFitVisible(keepingBottomAt: bottom, animated: false)
                return
            }
        }
        resizeToFitVisible(animated: false)
    }

    /// The docked card's post-removal frame: standard width/x for its edge, but with the
    /// current top edge preserved so the card shrinks from the bottom only. (The notch
    /// card already hangs from the top, so its standard frame is used as-is.)
    private func removalFrameKeepingTop(on screen: NSScreen) -> NSRect {
        var frame = panelFrame(for: screen, edge: shownEdge)
        guard shownEdge != .notch else { return frame }
        let visible = screen.visibleFrame
        let y = panel.frame.maxY - frame.height
        frame.origin.y = min(max(y, lowestCard(above: visible.minY, margin: 12)), visible.maxY - frame.height - 12)
        return frame
    }

    /// Leaves room for the edges of the pile.
    private func lowestCard(above bottom: CGFloat, margin: CGFloat) -> CGFloat {
        ShelfPileLayout.lowestCard(above: bottom, margin: margin, shelves: pile.closedCount)
    }

    /// Re-fit the open window to the current content height + width (e.g. after the
    /// label/compact toggle changes the card's width).
    private func resizeToFitVisible(animated: Bool = true) {
        guard panel.isVisible, !dismissingFreeShelf else { return }
        // Mid drag-to-pin the card is following the cursor — don't refit it to an edge
        // frame out from under the gesture.
        if dragOutDockedFrame != nil { return }
        // Any animated frame change causes SwiftUI to emit intermediate natural-height
        // measurements as its viewport moves. An immediate resize from one of those
        // callbacks would jump the panel to the endpoint and visibly cut the animation
        // short. Size from the exact row estimate during the motion, then true-up once
        // after the content settles.
        if animated, !removalResizeInFlight {
            suppressMeasuredHeightResizes()
        }
        guard let frame = fitFrame() else { return }
        windowController.resize(to: frame, animated: animated)
    }

    private func fitFrame() -> NSRect? {
        if revealMode == .free { return freePanelFrame() }
        return Self.liveScreen(shownScreen).map { panelFrame(for: $0, edge: shownEdge) }
    }

    /// Smart Names arrive independently of the item row. Let the row's short label
    /// transition finish before changing the containing window's width; doing both in
    /// the same frame made screenshot rows appear to jerk sideways.
    private func scheduleAsynchronousNameResize() {
        guard !dragActive else { return }
        asynchronousNameResizeTask?.cancel()
        asynchronousNameResizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled, !self.dragActive else { return }
            self.resizeToFitVisible()
            self.asynchronousNameResizeTask = nil
        }
    }

    /// Which strips belong above the rows right now: the grab handle only under the pointer,
    /// and the name of any shelf but the main one.
    private var desiredTopStrip: TopStripProgress {
        let showsHandle = hostView.isCardHovered
            && themeStore.showsGrabHandle
            && (revealMode != .free || !freeShelfLocked)
        return TopStripProgress(
            grabber: showsHandle ? 1 : 0,
            title: hostView.interaction.showsShelfTitle ? 1 : 0
        )
    }

    /// Open or close the strips above the rows while holding both the panel's bottom edge
    /// and the body viewport fixed. `topStrip` is updated from didResize, not a separate
    /// clock, so SwiftUI consumes exactly the height AppKit adds each frame.
    private func resizeForTopStrip() {
        // Against where the strips are headed: a pointer that only brushes the card leaves
        // before the first frame of the opening it set off.
        guard panel.isVisible, !dismissingFreeShelf,
              (topStripTransition?.target ?? hostView.topStrip) != desiredTopStrip else { return }

        measuredContentHeight = nil
        suppressMeasuredHeightResizes()
        let target: NSRect
        let bottom: CGFloat
        if revealMode == .edge, previewedDockTarget != nil,
           let screen = Self.liveScreen(shownScreen) {
            // A card already traveling into a dock must retain that canonical landing;
            // its deliberate position motion is separate from the strip/body contract.
            target = panelFrame(for: screen, edge: shownEdge)
            bottom = target.minY
        } else {
            bottom = panel.frame.minY
            target = frameToFitVisible(keepingBottomAt: bottom)
        }
        beginTopStripTransition(toHeight: target.height, bottom: bottom)
        windowController.resize(to: target, animated: true)
    }

    /// Let the strips follow the panel to `height`, or just set them when it is already
    /// that tall.
    private func beginTopStripTransition(toHeight height: CGFloat, bottom: CGFloat?) {
        guard abs(height - panel.frame.height) >= 0.001 else {
            hostView.setTopStrip(desiredTopStrip)
            topStripTransition = nil
            return
        }
        topStripTransition = TopStripTransition(
            startHeight: panel.frame.height,
            targetHeight: height,
            start: hostView.topStrip,
            target: desiredTopStrip,
            bottom: bottom
        )
    }

    /// Reconcile the strips after a change that does not itself generate a mouse-enter or
    /// exit event (settings, locking, or re-docking).
    private func reconcileTopStrip() {
        measuredContentHeight = nil
        if hostView.topStrip != desiredTopStrip {
            resizeForTopStrip()
        } else {
            resizeToFitVisible()
        }
    }

    /// Map the panel's current animation height onto the strips. Because both share the
    /// same fraction, the body below remains exactly the same height.
    private func syncTopStripToLivePanelSize() {
        guard let transition = topStripTransition else { return }
        let fraction = (panel.frame.height - transition.startHeight)
            / (transition.targetHeight - transition.startHeight)
        hostView.setTopStrip(transition.start.moved(toward: transition.target, by: fraction))
    }

    private func frameToFitVisible(keepingBottomAt bottom: CGFloat) -> NSRect {
        if revealMode == .free {
            var target = freePanelFrame()
            target.origin.y = bottom
            if let screen = Self.screenForFrame(target) {
                target.origin.y = Self.floatingCardBottom(
                    keeping: bottom,
                    height: target.height,
                    floor: freeBottomFloor(screen: screen, visible: screen.visibleFrame),
                    ceiling: screen.visibleFrame.maxY - 8
                )
            }
            freeTopLeft = NSPoint(x: target.minX, y: target.maxY)
            return target
        }
        guard let screen = Self.liveScreen(shownScreen) else { return panel.frame }
        var target = panelFrame(for: screen, edge: shownEdge)
        target.origin.y = bottom
        return clampedOnScreen(target, on: screen)
    }

    /// Where a floating card's bottom goes when its height changes: nowhere, unless its top
    /// would leave the screen.
    nonisolated static func floatingCardBottom(
        keeping bottom: CGFloat, height: CGFloat, floor: CGFloat, ceiling: CGFloat
    ) -> CGFloat {
        min(bottom, max(floor, ceiling - height))
    }

    /// Keep a frame whose vertical position was pinned — to a held bottom edge, rather
    /// than recomputed — fully on its screen.
    ///
    /// Holding the bottom while the card grows is deliberate (the body viewport must not
    /// jump as the handle lane opens), but on its own it lets a tall card push its top
    /// edge past the menu bar, which is how the first rows ended up off-screen. Clamping
    /// afterwards keeps the contract for every size that fits and gives up the pin only
    /// when honoring it would put content where it cannot be seen. Mirrors the clamp in
    /// `removalFrameKeepingTop`.
    private func clampedOnScreen(_ frame: NSRect, on screen: NSScreen?) -> NSRect {
        guard let screen else { return frame }
        let visible = screen.visibleFrame
        var result = frame
        let lowerBound = lowestCard(above: visible.minY, margin: 12)
        result.size.height = min(result.height, visible.maxY - 12 - lowerBound)
        let upperBound = visible.maxY - result.height - 12
        result.origin.y = min(max(result.minY, lowerBound), max(lowerBound, upperBound))
        return result
    }

    /// The screen a free-floating card is mostly on, so it is clamped against the display
    /// it actually occupies rather than whichever one the shelf last docked to.
    private static func screenForFrame(_ frame: NSRect) -> NSScreen? {
        let overlap: (NSScreen) -> CGFloat = {
            let r = $0.frame.intersection(frame)
            return r.isNull ? 0 : r.width * r.height
        }
        return NSScreen.screens.max { overlap($0) < overlap($1) } ?? NSScreen.main
    }

    private func resizeToFitVisible(keepingBottomAt bottom: CGFloat, animated: Bool) {
        guard panel.isVisible, !dismissingFreeShelf else { return }
        windowController.resize(to: frameToFitVisible(keepingBottomAt: bottom), animated: animated)
    }

    private func setTabsShown(_ shown: Bool) {
        let shown = shown && showsEdgeReminder
        for strip in edgeStrips {
            strip.showsTab = shown
        }
    }

    private func beginEdgeTabReminder() {
        edgeTabReminderTask?.cancel()
        edgeTabReminderVisible = false
        setTabsShown(false)
        guard usesEdgeDock, showsEdgeReminder else { return }

        edgeTabReminderTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            guard let self, self.dragActive, self.usesEdgeDock else { return }
            self.edgeTabReminderVisible = true
            self.showNearestTab(to: NSEvent.mouseLocation)
        }
    }

    private func endEdgeTabReminder() {
        edgeTabReminderTask?.cancel()
        edgeTabReminderTask = nil
        edgeTabReminderVisible = false
        setTabsShown(false)
    }

    private func setDragActive(_ active: Bool) {
        dragActive = active
        if active {
            cancelEdgeShelving()
            cancelEdgeTransfer(resetWallExit: true)
        }
        applyDragMousePolicy()
        // A retract scheduled just before the drag pasteboard became active must not
        // win the next main-loop turn and hide the drop target mid-gesture.
        if active {
            cancelRetract()
        }
        // Ghost rows hide for the drag's duration so the drop geometry never shifts
        // under the cursor.
        setArrivalsSuppressed(active)
        hostView.setDropTarget(active)
        // The drag ended somewhere off the shelf; make sure the outline is cleared even
        // if no draggingExited arrived.
        if !active {
            hostView.setDragOverShelf(false)
        }
        // Keep the panel frame fixed for the whole gesture. In particular, hiding
        // recent-arrival rows must not stack a resize onto the reveal animation.
        // `dragDidEnd` performs one reconciled resize after the visibility hold ends.
    }

    /// Hide (or restore) the ghost rows for a drag. Offers left over from a reveal the
    /// user ignored are still in the model when the shelf retracts, so a drag that
    /// re-reveals the shelf is sized while they are on their way out: the last measured
    /// height still counts them, and it *wins* over the estimate in `fittedContentHeight`
    /// because it is the larger of the two — the card would open at the ghosts' height
    /// and then snap down mid-reveal. Drop the measurement whenever suppression actually
    /// changes what is on the shelf. (The rows themselves leave without animating; see
    /// ShelfContentView's ghost animation.)
    private func setArrivalsSuppressed(_ suppressed: Bool) {
        let changesGhostVisibility = arrivals.suppressed != suppressed
            && !arrivals.visibleGhosts.isEmpty
        if changesGhostVisibility || store.items.isEmpty {
            measuredContentHeight = nil
        }
        arrivals.suppressed = suppressed
    }

    /// Show only the enabled tab nearest the live drag.
    private func showNearestTab(to point: NSPoint) {
        guard usesEdgeDock, showsEdgeReminder else {
            setTabsShown(false)
            return
        }
        guard let nearest = nearestStrip(to: point) else { return }
        for strip in edgeStrips {
            strip.showsTab = (strip === nearest)
        }
    }

    /// Whether *some* drag session is in flight. `dragActive` comes from the global event
    /// monitor, which by design never sees our own app's events, so a vend begun on the
    /// card reports itself separately.
    private var dragSessionLive: Bool {
        dragActive || vendSessionActive
    }

    private func setVendSessionActive(_ active: Bool) {
        vendSessionActive = active
        if active {
            cancelEdgeTransfer(resetWallExit: true)
        }
        applyDragMousePolicy()
    }

    /// Both the card and the catch strips are transparent to the pointer except when they
    /// have a reason not to be, and a live drag is that reason: AppKit routes
    /// dragging-destination messages by window, so a window that ignores mouse events can
    /// be neither dragged to nor dropped on.
    private func applyDragMousePolicy() {
        let live = dragSessionLive
        windowController.dragSessionActive = live
        pile.setDragActive(live)
        let accepts = ShelfMouseEventPolicy.edgeStripAcceptsMouseEvents(dragActive: live)
        for strip in edgeStrips {
            strip.setAcceptsMouseEvents(accepts)
        }
    }

    /// The enabled edge tab whose catch zone is nearest the cursor.
    private func nearestStrip(to point: NSPoint) -> EdgeStripWindow? {
        guard let index = Self.nearestDockIndex(
            to: point,
            frames: edgeStrips.map(\.frame)
        ) else { return nil }
        return edgeStrips[index]
    }

    // MARK: Shelve at the current edge

    private var canToggleEdgeShelf: Bool {
        shelvesOnEdgeTouch && usesEdgeDock
            && !dragSessionLive && dragOutDockedFrame == nil
            && !arrivalPreviewFollowsPointer && !holdsShelfOpen
            && (windowController.isFullyRevealed || shelvedStrip != nil)
    }

    private func cancelEdgeShelving() {
        edgeShelvingTask?.cancel()
        edgeShelvingTask = nil
        armedShelvingStrip = nil
        windowController.cancelShelvingPulse()
    }

    private func edgeShelvingStillArmed(for target: EdgeStripWindow) -> Bool {
        armedShelvingStrip === target
            && canToggleEdgeShelf
            && edgeStrips.contains(where: { $0 === target })
            && target.edge == shownEdge && target.pinnedScreen == shownScreen
            && target.wallContactContains(NSEvent.mouseLocation)
            && isAlongsideShelf(NSEvent.mouseLocation, on: target)
    }

    /// Tucking is aimed at the shelf itself, so only the stretch of wall beside it counts.
    /// The rest of a side wall (the corners, a window's controls) is left alone.
    private func isAlongsideShelf(_ point: NSPoint, on target: EdgeStripWindow) -> Bool {
        guard target.edge != .notch else { return true }
        let shelf = shelvedStrip == nil
            ? panel.frame
            : panelFrame(for: target.pinnedScreen, edge: target.edge)
        return point.y >= shelf.minY && point.y <= shelf.maxY
    }

    private func updateEdgeShelving(to point: NSPoint) -> Bool {
        let target = touchedEdgeTransferStrip(at: point)
        edgeShelvingGesture.updateContact(isTouchingWall: target != nil)
        guard shelvesOnEdgeTouch else {
            cancelEdgeShelving()
            shelvedStrip = nil
            return false
        }
        guard let target else {
            cancelEdgeShelving()
            return false
        }
        guard !edgeShelvingGesture.requiresWallExit else { return true }
        guard canToggleEdgeShelf,
              target.edge == shownEdge, target.pinnedScreen == shownScreen,
              shelvedStrip == nil || shelvedStrip === target,
              isAlongsideShelf(point, on: target) else {
            cancelEdgeShelving()
            return false
        }
        guard armedShelvingStrip !== target else { return true }
        cancelEdgeShelving()
        cancelEdgeTransfer()
        cancelOpen()
        cancelRetract()
        armedShelvingStrip = target
        let tucksAway = shelvedStrip == nil
        edgeShelvingTask = Task { @MainActor [weak self, weak target] in
            do {
                try await Task.sleep(for: tucksAway ? Self.edgeShelvingDwell : Self.edgeTransferDwell)
            } catch { return }
            guard let self, let target, self.edgeShelvingStillArmed(for: target) else {
                self?.cancelEdgeShelving()
                return
            }
            if tucksAway {
                let pulse = self.windowController.pulseTowardEdge()
                do {
                    try await Task.sleep(for: .seconds(pulse))
                } catch { return }
                guard self.edgeShelvingStillArmed(for: target) else {
                    self.cancelEdgeShelving()
                    return
                }
            }
            self.cancelEdgeShelving()
            self.cancelOpen()
            self.edgeShelvingGesture.consumeContact()
            if self.shelvedStrip != nil {
                self.untuckShelf(at: target)
            } else {
                self.shelvedStrip = target
                self.cancelRetract()
                self.stopRetractWatcher()
                self.hostView.resetInteraction()
                self.windowController.hide(animated: true, slidingToEdge: true)
            }
        }
        return true
    }

    private func untuckShelf(at strip: EdgeStripWindow) {
        revealProvenance = .used
        reveal(at: strip, rememberingAsPreferred: true, slidingFromEdge: true)
        startRetractWatcher()
    }

    func edgeStripTuckTabClicked(_ strip: EdgeStripWindow) {
        guard shelvedStrip === strip else { return }
        cancelEdgeShelving()
        cancelOpen()
        // The pointer may be on the wall, which would tuck the shelf straight back in.
        edgeShelvingGesture.consumeContact()
        untuckShelf(at: strip)
    }

    // MARK: Move a populated shelf between edges

    private var canArmEdgeTransfer: Bool {
        EdgeTransferPolicy.canArm(
            enabled: movesOpenShelfBetweenEdges,
            panelVisible: panel.isVisible,
            panelFullyRevealed: windowController.isFullyRevealed,
            usesEdgeDock: usesEdgeDock,
            hasStoredItems: !store.items.isEmpty,
            dragInFlight: dragSessionLive,
            shelfDragInFlight: dragOutDockedFrame != nil,
            arrivalPreviewActive: arrivalPreviewFollowsPointer,
            contextMenuOpen: holdsShelfOpen
        )
    }

    private func touchedEdgeTransferStrip(at point: NSPoint) -> EdgeStripWindow? {
        edgeStrips
            .filter { $0.wallContactContains(point) }
            .min {
                Self.distance(from: point, to: $0.frame)
                    < Self.distance(from: point, to: $1.frame)
            }
    }

    /// Arm a move only while the pointer is pressed against another enabled wall. The
    /// outline appears immediately; a short dwell separates intent from an incidental
    /// edge touch. After a move, the wall must be left before another can arm.
    private func updateEdgeTransfer(to point: NSPoint) {
        guard canArmEdgeTransfer else {
            cancelEdgeTransfer(resetWallExit: true)
            return
        }
        guard let target = touchedEdgeTransferStrip(at: point) else {
            edgeTransferRequiresWallExit = false
            cancelEdgeTransfer()
            return
        }
        guard !edgeTransferRequiresWallExit else { return }
        guard target.edge != shownEdge || target.pinnedScreen != shownScreen else {
            cancelEdgeTransfer()
            return
        }
        guard armedEdgeTransferStrip !== target else { return }

        cancelEdgeTransfer()
        armedEdgeTransferStrip = target
        let targetFrame = panelFrame(for: target.pinnedScreen, edge: target.edge)
        edgeTransferPreview.show(
            at: targetFrame,
            cornerRadius: themeStore.theme.cardCornerRadius,
            toward: NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        )
        edgeTransferTask = Task { @MainActor [weak self, weak target] in
            do {
                try await Task.sleep(for: Self.edgeTransferDwell)
            } catch {
                return
            }
            guard let self, let target,
                  self.armedEdgeTransferStrip === target,
                  self.canArmEdgeTransfer,
                  self.edgeStrips.contains(where: { $0 === target }),
                  target.wallContactContains(NSEvent.mouseLocation),
                  target.edge != self.shownEdge || target.pinnedScreen != self.shownScreen
            else {
                self?.cancelEdgeTransfer()
                return
            }
            self.completeEdgeTransfer(to: target)
        }
    }

    private func completeEdgeTransfer(to target: EdgeStripWindow) {
        edgeTransferTask = nil
        armedEdgeTransferStrip = nil
        edgeTransferRequiresWallExit = true
        revealProvenance = .used
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        reveal(
            at: target,
            rememberingAsPreferred: true,
            transitioningBetweenEdges: true
        )

        edgeTransferPreviewHideTask?.cancel()
        edgeTransferPreviewHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }
            self.edgeTransferPreview.hide()
            self.edgeTransferPreviewHideTask = nil
        }
    }

    private func cancelEdgeTransfer(resetWallExit: Bool = false) {
        edgeTransferTask?.cancel()
        edgeTransferTask = nil
        edgeTransferPreviewHideTask?.cancel()
        edgeTransferPreviewHideTask = nil
        armedEdgeTransferStrip = nil
        edgeTransferPreview.hide()
        if resetWallExit {
            edgeTransferRequiresWallExit = false
        }
    }

    /// "Reveal while dragging": a hidden shelf uses the nearest enabled dock. Only
    /// flagged and retargeted when it was hidden, so a persistent visible shelf is never
    /// teleported across the desktop when another drag begins.
    private func revealForDrag(at point: NSPoint) {
        guard usesEdgeDock else { return }
        if !panel.isVisible {
            revealedForDrag = true
            // A drag reveal is deliberate. An unused hover card that is merely *already*
            // out keeps its provisional status: if the drag lands elsewhere, the pointer
            // leaving still takes the accidental reveal back.
            markRevealUsed()
            if let nearest = nearestStrip(to: point) {
                preferredScreen = nearest.pinnedScreen
                preferredEdge = nearest.edge
            }
        }
        revealIfNeeded(reason: "drag started")
    }

    /// Move a mouse-directed shelf to the nearest enabled dock. Comparing against the
    /// shown location makes the handoff happen exactly once at each nearest-edge boundary.
    private func followNearestEdge(
        to point: NSPoint,
        rememberingAsPreferred: Bool = true
    ) {
        let currentIndex = edgeStrips.firstIndex {
            $0.edge == shownEdge && $0.pinnedScreen == shownScreen
        }
        guard let nearestIndex = Self.nearestDockIndex(
            to: point,
            frames: edgeStrips.map(\.frame),
            keepingCurrent: currentIndex,
            handoffMargin: Self.edgeHandoffHysteresis
        ) else { return }
        let nearest = edgeStrips[nearestIndex]
        guard nearest.edge != shownEdge || nearest.pinnedScreen != shownScreen
        else { return }
        reveal(
            at: nearest,
            rememberingAsPreferred: rememberingAsPreferred,
            transitioningBetweenEdges: true
        )
    }

    static func nearestDockIndex(
        to point: NSPoint,
        frames: [NSRect],
        keepingCurrent currentIndex: Int? = nil,
        handoffMargin: CGFloat = 0
    ) -> Int? {
        guard let nearest = frames.indices.min(by: {
            Self.distance(from: point, to: frames[$0])
                < Self.distance(from: point, to: frames[$1])
        }) else { return nil }
        guard let currentIndex,
              frames.indices.contains(currentIndex),
              currentIndex != nearest else { return nearest }
        let currentDistance = Self.distance(from: point, to: frames[currentIndex])
        let nearestDistance = Self.distance(from: point, to: frames[nearest])
        return nearestDistance + handoffMargin < currentDistance ? nearest : currentIndex
    }

    /// End of a drag: release the global visibility hold, rebuild pointer ownership
    /// from the real cursor, and only then allow an empty edge shelf to retract.
    private func dragDidEnd() {
        revealedForDrag = false
        guard panel.isVisible else { return }
        guard revealMode == .edge else {
            resizeToFitVisible()
            return
        }

        let pointerIsOverShelf = pointerOverShelfOrTab(NSEvent.mouseLocation)
        pointerInRegion = pointerIsOverShelf
        guard shouldAutomaticallyRetractShelf(
            pointerInKeepAliveRegion: pointerIsOverShelf
        ) else {
            resizeToFitVisible()
            return
        }
        hostView.resetInteraction()
        windowController.hide(animated: true, reason: "drag ended")
    }

    // MARK: Cursor summon (free-floating shelf)

    /// Shake-to-summon: bring the shelf to the cursor as a free-floating, movable card.
    /// Works whether the shelf is currently hidden or already docked at an edge. A
    /// locked free shelf is a fixture — the summon must not yank it from its spot.
    private func summonAtCursor(_ point: NSPoint) {
        dismissedUnderPointer = false
        if revealMode == .free, freeShelfLocked, panel.isVisible { return }
        shelvedStrip = nil
        cancelEdgeShelving()
        // Summoning is as deliberate as it gets.
        markRevealUsed()
        detachFromSystemDock(makeVisible: false)
        // A deliberate summon adopts any preview shelf (the settings closure re-flags).
        shelfIsSettingsPreview = false
        // A summon within the dismissal fade must lift the resize hold, or the fresh
        // shelf keeps its stale size until the old dismissal's timer clears the flag.
        dismissingFreeShelfResetTask?.cancel()
        dismissingFreeShelfResetTask = nil
        dismissingFreeShelf = false
        if !panel.isVisible {
            refreshArrivals(markRevealed: true)
        }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) })
            ?? NSScreen.main ?? NSScreen.screens.first
        summonScreen = screen
        revealMode = .free
        freeSourceEdge = .right
        revealedForDrag = false
        setTabsShown(false)
        hostView.setFreeMode(true)
        // Don't let an in-flight edge retract pull the freshly summoned shelf away.
        cancelOpen()
        cancelRetract()
        stopRetractWatcher()
        pointerInRegion = false

        // Anchor the card just down-right of the cursor (menu-like), then clamp on-screen.
        freeTopLeft = NSPoint(x: point.x - 24, y: point.y + 12)
        let frame = freePanelFrame()
        freeTopLeft = NSPoint(x: frame.minX, y: frame.maxY)

        if panel.isVisible {
            // Docked → free: the bar may be fading in as the card flies to the cursor;
            // same snap-suppression as pinning.
            suppressMeasuredHeightResizes()
            windowController.usesFreeAnimation = true
            windowController.resize(to: frame)
        } else {
            windowController.revealFromCursor(animated: true, targetFrame: frame)
            PerchLog.action("shelf shown (at pointer)")
        }
    }

    /// The free-floating card frame: sized exactly like the docked card (same width
    /// rules, same content-hugging height, same empty strip), positioned at
    /// `freeTopLeft` clamped fully onto its screen.
    private func freePanelFrame() -> NSRect {
        let screen = Self.liveScreen(summonScreen)
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let width = min(cardWidth(for: freeSourceEdge), visible.width - 16)
        let usable = visible.maxY - 12 - lowestCard(above: visible.minY, margin: 12)
        let height = min(
            usesSquareStack ? width : max(fittedContentHeight(), themeStore.heightFraction * usable),
            usable
        )
        let size = NSSize(width: width, height: height)

        if let dockAttachment,
           let attached = systemDockFrames(for: size, followsVisibility: true)
            .first(where: { $0.kind == dockAttachment }) {
            return attached.frame
        }

        let anchor = freeTopLeft ?? NSPoint(x: visible.midX - width / 2, y: visible.midY + height / 2)
        let x = min(max(anchor.x, visible.minX + 8), visible.maxX - width - 8)
        // freeTopLeft is the top edge; convert to a bottom-left origin and clamp.
        // The floor is the *screen* edge, not the visible frame: a hand-placed card
        // may sit level with the Dock, beside it (overlapping the Dock itself just
        // puts the card behind it — still the user's call). The ceiling keeps the
        // visible frame so the card never slides under the menu bar.
        let y = min(max(anchor.y - height, freeBottomFloor(screen: screen, visible: visible)),
                    visible.maxY - height - 8)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    /// The lowest y a free card may occupy: 8pt above the true screen bottom, so
    /// "next to the Dock, at its level" is a valid parking spot. Shared by
    /// `freePanelFrame` and the lock re-fit so they can never disagree. Higher when there is a
    /// pile to fit underneath.
    private func freeBottomFloor(screen: NSScreen?, visible: NSRect) -> CGFloat {
        lowestCard(above: screen?.frame.minY ?? visible.minY, margin: 8)
    }

    /// Remember the user's chosen position after they drag the free shelf by its handle.
    private func captureFreeOrigin() {
        guard revealMode == .free, dockAttachment == nil, panel.isVisible,
              cardPull.restingFrame == nil else { return }
        freeTopLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    // MARK: Drag-to-pin (tear the docked card off its edge)

    /// How close the center of a free shelf must be to its canonical docked position
    /// when released for it to snap home. Center distance works consistently for side
    /// and notch docks, including when their widths differ.
    private static let dockSnapDistance: CGFloat = 120
    /// Once the outline is visible, a small release buffer prevents tiny pointer
    /// movements around the threshold from flickering it on and off.
    private static let dockPreviewExitDistance: CGFloat = 145

    private enum DockSnapTargetKind: Equatable {
        case edge(ShelfEdge)
        case dockLeading
        case dockTrailing
    }

    private struct DockSnapTarget {
        let screen: NSScreen
        let kind: DockSnapTargetKind
        let frame: NSRect
        let distance: CGFloat
    }

    /// How far the card must travel from its docked frame to detach; released closer
    /// than this it snaps back to the edge and stays docked.
    private static let pinDetachDistance: CGFloat = 40

    /// Mouse-up on a drag-to-pin gesture: released over another target the card snaps
    /// straight there; far enough from the docked frame it pins where it was dropped as
    /// a free-floating shelf (the same persistence as shake-to-summon); otherwise it
    /// snaps back to its edge. A shelf that was already free gets the same choice.
    private func shelfDragDidEnd() {
        if revealMode == .free {
            let target = refreshedPreviewedDockTarget() ?? nearestDockSnapTarget()
            if let target {
                snapFreeShelf(to: target)
            } else {
                clearDockSnapPreview()
            }
            return
        }
        guard let docked = dragOutDockedFrame else {
            clearDockSnapPreview()
            return
        }
        let moved = hypot(panel.frame.minX - docked.minX, panel.frame.minY - docked.minY)
        guard moved >= Self.pinDetachDistance else {
            dragOutDockedFrame = nil
            clearDockSnapPreview()
            windowController.resize(to: docked)
            return
        }
        // Resolved while `dragOutDockedFrame` still marks the source edge, so the card's
        // own home stays out of the candidates.
        let target = refreshedPreviewedDockTarget() ?? nearestDockSnapTarget()
        dragOutDockedFrame = nil
        guard let target else {
            clearDockSnapPreview()
            pinShelfAtCurrentPosition()
            return
        }
        if case .edge = target.kind {
            snapFreeShelf(to: target)
            return
        }
        // Landing beside the system Dock keeps the free-card layout, so the docked shelf
        // has to become a free one before it flies there — otherwise it arrives with edge
        // behavior (tabs, auto-retract) still attached.
        enterFreeMode()
        snapFreeShelfBesideDock(to: target)
    }

    /// The closest enabled, physically reachable dock whose resting frame is near the
    /// free card. `edgeStrips` already excludes disabled edges, notch docks on screens
    /// without a notch, and side edges that are internal seams between displays.
    private func nearestDockSnapTarget() -> DockSnapTarget? {
        availableDockSnapTargets()
            .filter { $0.distance <= Self.dockSnapDistance }
            .min { $0.distance < $1.distance }
    }

    private func availableDockSnapTargets() -> [DockSnapTarget] {
        let source = dragOutSourceTarget
        let edgeTargets = edgeStrips.compactMap { strip -> DockSnapTarget? in
            if let source, strip.pinnedScreen == source.screen, source.kind == .edge(strip.edge) {
                return nil
            }
            let frame = panelFrame(for: strip.pinnedScreen, edge: strip.edge)
            let distance = hypot(panel.frame.midX - frame.midX, panel.frame.midY - frame.midY)
            return DockSnapTarget(
                screen: strip.pinnedScreen,
                kind: .edge(strip.edge),
                frame: frame,
                distance: distance
            )
        }
        return edgeTargets + dockAdjacentSnapTargets()
    }

    /// Two live targets at the Dock's ends. Horizontal Docks get left/right targets;
    /// vertical Docks get below/above targets. Geometry comes from Accessibility so the
    /// positions follow the actual item-dependent Dock length instead of an estimate.
    private func dockAdjacentSnapTargets() -> [DockSnapTarget] {
        systemDockFrames(for: panel.frame.size, followsVisibility: false).map { placement in
            DockSnapTarget(
                screen: placement.screen,
                kind: placement.kind,
                frame: placement.frame,
                distance: hypot(
                    panel.frame.midX - placement.frame.midX,
                    panel.frame.midY - placement.frame.midY
                )
            )
        }
    }

    private struct SystemDockPlacement {
        let screen: NSScreen
        let kind: DockSnapTargetKind
        let frame: NSRect
    }

    /// Frames beside the Dock at its fully shown position, or translated off-screen by
    /// the Dock's current auto-hide progress. The card travels its own full dimension
    /// while the smaller Dock travels its full thickness, so both disappear together.
    private func systemDockFrames(
        for size: NSSize,
        followsVisibility: Bool,
        requireFeatureEnabled: Bool = true
    ) -> [SystemDockPlacement] {
        guard let dock = DockGeometryReader.currentGeometry(
            useCache: !followsVisibility,
            requireFeatureEnabled: requireFeatureEnabled
        ) else { return [] }
        let gap: CGFloat = 12
        let inset: CGFloat = 8
        let screen = dock.screen.frame
        let shownCandidates: [(DockSnapTargetKind, NSPoint)]
        let visibility: CGFloat

        switch dock.orientation {
        case .horizontal:
            let y = lowestCard(above: screen.minY, margin: inset)
            shownCandidates = [
                (.dockLeading, NSPoint(x: dock.frame.minX - gap - size.width, y: y)),
                (.dockTrailing, NSPoint(x: dock.frame.maxX + gap, y: y))
            ]
            let hiddenTop = screen.minY + 4
            visibility = min(max(
                (dock.frame.maxY - hiddenTop) / max(1, dock.frame.height + 4),
                0
            ), 1)
        case .vertical:
            let dockIsLeft = dock.frame.midX < screen.midX
            let x = dockIsLeft
                ? dock.frame.maxX + gap
                : dock.frame.minX - gap - size.width
            shownCandidates = [
                (.dockLeading, NSPoint(x: x, y: dock.frame.minY - gap - size.height)),
                (.dockTrailing, NSPoint(x: x, y: dock.frame.maxY + gap))
            ]
            let visibleThickness = dockIsLeft
                ? dock.frame.maxX - (screen.minX + 4)
                : (screen.maxX - 4) - dock.frame.minX
            visibility = min(max(visibleThickness / max(1, dock.frame.width + 4), 0), 1)
        }

        return shownCandidates.compactMap { kind, shownOrigin in
            let shownFrame = NSRect(origin: shownOrigin, size: size)
            guard shownFrame.minX >= screen.minX + inset,
                  shownFrame.maxX <= screen.maxX - inset,
                  shownFrame.minY >= screen.minY + inset,
                  shownFrame.maxY <= screen.maxY - inset
            else { return nil }

            var liveOrigin = shownOrigin
            if followsVisibility {
                switch dock.orientation {
                case .horizontal:
                    let hiddenY = screen.minY - size.height
                    liveOrigin.y = hiddenY + (shownOrigin.y - hiddenY) * visibility
                case .vertical:
                    let dockIsLeft = dock.frame.midX < screen.midX
                    let hiddenX = dockIsLeft ? screen.minX - size.width : screen.maxX
                    liveOrigin.x = hiddenX + (shownOrigin.x - hiddenX) * visibility
                }
            }
            return SystemDockPlacement(
                screen: dock.screen,
                kind: kind,
                frame: NSRect(origin: liveOrigin, size: size)
            )
        }
    }

    /// Recompute the latched preview target using the slightly wider exit radius. This
    /// keeps the indicator and release behavior in agreement throughout the buffer.
    private func refreshedPreviewedDockTarget() -> DockSnapTarget? {
        guard let previewedDockTarget,
              let refreshed = availableDockSnapTargets().first(where: {
                  $0.screen == previewedDockTarget.screen && $0.kind == previewedDockTarget.kind
              }),
              refreshed.distance <= Self.dockPreviewExitDistance
        else { return nil }
        return refreshed
    }

    /// Reveal the exact landing frame while a dragged shelf is inside the snap radius —
    /// for a free card, and for one being torn off its edge, which can land on any other
    /// target without being set down first. Moving away removes the preview immediately.
    private func updateDockSnapPreview() {
        guard revealMode == .free || dragOutDockedFrame != nil else {
            clearDockSnapPreview()
            return
        }
        let target = refreshedPreviewedDockTarget() ?? nearestDockSnapTarget()
        guard let target else {
            clearDockSnapPreview()
            return
        }
        dockSnapPreviewHideTask?.cancel()
        dockSnapPreviewHideTask = nil
        previewedDockTarget = target
        dockSnapPreview.show(
            at: target.frame,
            cornerRadius: themeStore.theme.cardCornerRadius,
            toward: NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        )
    }

    /// Match the preview to the real panel's presentation size on every AppKit resize
    /// tick. Only its origin is recomputed for the dock anchor, so width and height are
    /// never approximated by a second independent animation.
    private func syncDockPreviewToLivePanelSize() {
        guard revealMode == .edge,
              let previewedDockTarget,
              case let .edge(edge) = previewedDockTarget.kind
        else { return }
        let frame = Self.panelFrame(
            for: previewedDockTarget.screen,
            edge: edge,
            contentHeight: panel.frame.height,
            width: panel.frame.width,
            centerY: nil,
            shelvesUnderneath: pile.closedCount
        )
        self.previewedDockTarget = DockSnapTarget(
            screen: previewedDockTarget.screen,
            kind: previewedDockTarget.kind,
            frame: frame,
            distance: previewedDockTarget.distance
        )
        dockSnapPreview.show(
            at: frame,
            cornerRadius: themeStore.theme.cardCornerRadius,
            toward: NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        )
    }

    private func clearDockSnapPreview() {
        dockSnapPreviewHideTask?.cancel()
        dockSnapPreviewHideTask = nil
        previewedDockTarget = nil
        dockSnapPreview.hide()
    }

    /// Animate a free shelf into an enabled dock and restore the ordinary edge lifecycle:
    /// enabled tab behavior, empty-shelf auto-retraction, and future edge reveals.
    private func snapFreeShelf(to target: DockSnapTarget) {
        if case .dockLeading = target.kind {
            snapFreeShelfBesideDock(to: target)
            return
        }
        if case .dockTrailing = target.kind {
            snapFreeShelfBesideDock(to: target)
            return
        }
        guard case let .edge(edge) = target.kind else { return }
        clearSystemDockAttachment()

        // Keep the destination ghost in place while the real card travels toward it,
        // then remove it just before the card finishes covering the target.
        previewedDockTarget = target
        dockSnapPreviewHideTask?.cancel()
        dockSnapPreviewHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.dockSnapPreview.hide()
            self?.previewedDockTarget = nil
            self?.dockSnapPreviewHideTask = nil
        }
        shelfIsSettingsPreview = false
        revealMode = .edge
        freeShelfLocked = false
        freeTopLeft = nil
        summonScreen = nil
        freeSourceEdge = edge
        preferredScreen = target.screen
        shownScreen = target.screen
        preferredEdge = edge
        shownEdge = edge
        persistPreferredEdge()
        revealedForDrag = false
        dragOutDockedFrame = nil
        pointerInRegion = false
        hostView.setLockedInPlace(false)
        hostView.setFreeMode(false)
        setTabsShown(false)
        cancelOpen()
        cancelRetract()
        stopRetractWatcher()
        windowController.usesFreeAnimation = false
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        // Establish the dock anchor with the card's exact starting size before AppKit
        // begins streaming the remaining animation frames through didResize.
        syncDockPreviewToLivePanelSize()
        windowController.resize(
            to: target.frame,
            animated: true,
            duration: 0.36,
            timing: CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        )
        // Let an empty card visibly finish landing before normal pointer-out behavior
        // gets a chance to retract it back to its tab.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard let self,
                  self.panel.isVisible,
                  self.revealMode == .edge,
                  self.shownScreen == target.screen,
                  self.shownEdge == edge else { return }
            self.reconcileTopStrip()
            self.startRetractWatcher()
        }
        NSLog("Perch snapped free shelf to \(edge.rawValue) edge")
    }

    /// Land at one end of the live system Dock and adopt its visibility lifecycle.
    /// Perch remains a free-layout card, but its origin follows the Dock until the user
    /// grabs it again or snaps it to a screen edge.
    private func snapFreeShelfBesideDock(to target: DockSnapTarget) {
        previewedDockTarget = target
        dockSnapPreviewHideTask?.cancel()
        dockSnapPreviewHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.dockSnapPreview.hide()
            self?.previewedDockTarget = nil
            self?.dockSnapPreviewHideTask = nil
        }
        shelfIsSettingsPreview = false
        freeShelfLocked = false
        summonScreen = target.screen
        freeTopLeft = nil
        dockAttachment = target.kind
        hostView.setLockedInPlace(false)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        windowController.usesFreeAnimation = true
        windowController.resize(
            to: target.frame,
            animated: true,
            duration: 0.36,
            timing: CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        )
        startSystemDockTracking()
        NSLog("Perch snapped free shelf beside the Dock")
    }

    /// Fast enough to ride the Dock's auto-hide animation frame for frame.
    private static let dockTrackingActiveInterval: Duration = .milliseconds(16)
    /// A Dock the cursor is nowhere near cannot start animating, so it can be sampled
    /// far more cheaply — each sample is a synchronous cross-process Accessibility read
    /// on the main actor.
    private static let dockTrackingIdleInterval: Duration = .milliseconds(200)
    /// Keep sampling fast for a beat after the last movement so the tail of an
    /// animation is never truncated by an early back-off.
    private static let dockTrackingCoastTicks = 40
    /// How close the cursor must come to the Dock's shown position to re-arm fast
    /// sampling — generous, because the reveal begins before the pointer lands.
    private static let dockTrackingWakeDistance: CGFloat = 260

    private func startSystemDockTracking() {
        dockTrackingTask?.cancel()
        guard let attachment = dockAttachment else { return }
        dockTrackingTask = Task { @MainActor [weak self] in
            var lastOrigin: NSPoint?
            var coastingTicks = 0
            while !Task.isCancelled {
                guard let self, self.dockAttachment == attachment else { return }
                if !PerchSettings.labsFlag(PerchSettings.snapBesideDock) {
                    self.detachFromSystemDock(makeVisible: true)
                    return
                }
                if let placement = self.systemDockFrames(
                    for: self.panel.frame.size,
                    followsVisibility: true
                ).first(where: { $0.kind == attachment }) {
                    if placement.frame.origin != lastOrigin {
                        lastOrigin = placement.frame.origin
                        coastingTicks = Self.dockTrackingCoastTicks
                        // Direct origin updates preserve the Dock's live timing instead
                        // of layering a second AppKit animation on top of it.
                        self.panel.setFrameOrigin(placement.frame.origin)
                    } else if coastingTicks > 0 {
                        coastingTicks -= 1
                    }
                }
                try? await Task.sleep(
                    for: coastingTicks > 0 || self.cursorCouldWakeSystemDock(attachment)
                        ? Self.dockTrackingActiveInterval
                        : Self.dockTrackingIdleInterval
                )
            }
        }
    }

    /// Whether the cursor is near enough to the Dock's *shown* frame to trigger a
    /// reveal. The shown frame — not the panel's current position — is the anchor: a
    /// hidden Dock has carried the panel off-screen, and the cursor approaching the
    /// screen edge is exactly the moment fast sampling has to resume.
    private func cursorCouldWakeSystemDock(_ attachment: DockSnapTargetKind) -> Bool {
        // Reads through DockGeometryReader's short cache, which the live sample above
        // has just refreshed — no extra Accessibility round trip.
        guard let shown = systemDockFrames(
            for: panel.frame.size,
            followsVisibility: false
        ).first(where: { $0.kind == attachment })?.frame else {
            return true
        }
        return Self.distance(from: NSEvent.mouseLocation, to: shown)
            <= Self.dockTrackingWakeDistance
    }

    /// Stop following the Dock. A user-initiated drag keeps the current presentation
    /// position; disabling the feature restores the fully shown adjacent position.
    private func detachFromSystemDock(makeVisible: Bool) {
        guard let attachment = dockAttachment else { return }
        if makeVisible,
           let placement = systemDockFrames(
            for: panel.frame.size,
            followsVisibility: false,
            requireFeatureEnabled: false
           )
            .first(where: { $0.kind == attachment }) {
            panel.setFrameOrigin(placement.frame.origin)
        }
        clearSystemDockAttachment()
        summonScreen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) })
            ?? summonScreen
        freeTopLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    private func clearSystemDockAttachment() {
        dockAttachment = nil
        dockTrackingTask?.cancel()
        dockTrackingTask = nil
    }

    /// Convert the dragged-out card into a free-floating shelf pinned at its current
    /// position — the drag-out twin of `summonAtCursor`.
    private func pinShelfAtCurrentPosition() {
        enterFreeMode()
        windowController.resize(to: freePanelFrame())
    }

    /// Adopt the free-card lifecycle at the card's current position without moving it:
    /// the shared half of pinning and of snapping a torn-off card beside the Dock, which
    /// supplies its own destination frame.
    private func enterFreeMode() {
        cancelEdgeTransfer(resetWallExit: true)
        clearSystemDockAttachment()
        summonScreen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) })
            ?? NSScreen.main ?? NSScreen.screens.first
        revealMode = .free
        freeSourceEdge = shownEdge
        revealedForDrag = false
        setTabsShown(false)
        hostView.setFreeMode(true)
        cancelOpen()
        cancelRetract()
        stopRetractWatcher()
        pointerInRegion = false
        // Keep the card's top-left where the user dropped it; the free frame grows
        // downward from there and clamps on-screen.
        freeTopLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        // The bar stays in the layout under the pointer as the card pins; its height
        // ticks must not snap-resize the window mid-pin.
        suppressMeasuredHeightResizes()
        windowController.usesFreeAnimation = true
    }

    /// Toggle "Lock Position" on the free shelf. Reconcile through the same live
    /// progress path as hover so locking while the bar is visible retracts only the
    /// top lane while the body and bottom edge remain stationary.
    private func toggleFreeShelfLock() {
        guard revealMode == .free else { return }
        freeShelfLocked.toggle()
        if freeShelfLocked { shelfIsSettingsPreview = false }
        hostView.setLockedInPlace(freeShelfLocked)
        reconcileTopStrip()
    }

    /// Clear away a shelf that exists only as the settings Appearance preview (the tab
    /// was deselected or the window closed). A shelf the user adopted — locked, put
    /// items on, or that was already on screen before the preview — stays put.
    private func clearSettingsPreviewShelf() {
        guard shelfIsSettingsPreview else { return }
        shelfIsSettingsPreview = false
        guard revealMode == .free, !freeShelfLocked, store.items.isEmpty else { return }
        dismissFreeShelf()
    }

    /// Tear down the free-floating shelf (✕ pressed, or it emptied out) and return to
    /// edge-docked behavior. Items, if any, stay in the store. Closing also releases
    /// the position lock — the next free shelf starts movable.
    private func dismissFreeShelf(popping: Bool = false) {
        dismissingFreeShelf = true
        clearSystemDockAttachment()
        clearDockSnapPreview()
        revealMode = .edge
        freeShelfLocked = false
        shelfIsSettingsPreview = false
        hostView.setLockedInPlace(false)
        freeTopLeft = nil
        summonScreen = nil
        pointerInRegion = false
        stopRetractWatcher()
        cancelRetract()
        hostView.resetInteraction()
        windowController.hide(animated: true, popping: popping)
        // The host's free-mode behaviors are reset when the shelf next docks at an edge.
        windowController.usesFreeAnimation = false
        dismissingFreeShelfResetTask?.cancel()
        dismissingFreeShelfResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            self?.dismissingFreeShelf = false
        }
    }

    private static func distance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }

    // MARK: ShelfDropHandling

    func handleDrop(_ pasteboard: NSPasteboard, fromPerch: Bool) -> Bool {
        // Dropping an in-flight Perch drag back onto Perch means "put these back."
        // The originals are still in the store, so accepting without snapshotting
        // preserves every selected row and avoids round-tripping
        // our own concrete URLs + file promises into one compound replacement item.
        if fromPerch {
            cancelOpen()
            cancelRetract()
            NSLog("Perch internal drag returned to shelf")
            PerchLog.action("dragged items back onto shelf")
            return true
        }

        if menuBarPinned {
            menuBarPinReceivedItem = true
        }
        guard stash(from: SourceApplicationCapture.current(), {
            try snapshotter.snapshot(pasteboard, into: store)
        }) else { return false }

        // Keep the shelf open after a drop (the pointer is over it); it closes
        // when the pointer leaves. A drop is the clearest possible use of the card,
        // so a hover that revealed it is no longer provisional.
        markRevealUsed()
        cancelOpen()
        cancelRetract()
        return true
    }

    private func pinClip(_ clip: NSPasteboard, movesFiles: Bool) -> Bool {
        stash(from: nil) { try snapshotter.snapshotClip(clip, into: store, movesFiles: movesFiles) }
    }

    /// Everything that follows a snapshot onto the shelf, whether it was dropped or pinned.
    private func stash(
        from sourceApplication: SourceApplicationContext?,
        _ snapshot: () throws -> [PasteboardSnapshotResult]
    ) -> Bool {
        let beforeCount = store.items.count
        let batchID = UUID()
        let droppedAt = Date()

        do {
            beginDropLayoutMutation()
            defer { endDropLayoutMutation() }

            let results = try snapshot()
            for result in results {
                registerScreenshotPresentationIfNeeded(for: result.item)
            }
            let sourcePaths = results.flatMap { result -> [String] in
                let origins = result.item.metadata.originPaths?.values.map { $0 } ?? []
                let references = result.item.metadata.referencedFiles?.values.map(\.originalPath) ?? []
                return origins + references
            }
            arrivals.excludePermanently(sourcePaths)

            let afterCount = store.items.count
            let backingFiles = results.flatMap { $0.item.backingFileURLs() }.map(\.lastPathComponent).joined(separator: ",")

            NSLog(
                "Perch drop stored \(results.count) item(s); count \(beforeCount)->\(afterCount); files [\(backingFiles)]"
            )
            PerchLog.action("dropped \(results.count) item(s) onto shelf"
                + (sourceApplication.flatMap { $0.displayName ?? $0.bundleIdentifier }.map { " from \($0)" } ?? ""))

            for result in results {
                let recordingContext = DropRecordingContext(
                    batchID: batchID,
                    occurredAt: droppedAt,
                    sourceApplication: sourceApplication
                )
                finalizeDrop(
                    result,
                    initialCount: beforeCount,
                    recordingContext: recordingContext
                )
            }
            return true
        } catch {
            NSLog("Perch drop failed: \(error)")
            return false
        }
    }

    func pointerDidEnterShelf() {
        if dismissedUnderPointer, !dragActive { return }
        // Pointer (hover or drag) is inside the panel — keep it open.
        enterRegion(immediate: true)
    }

    func pointerDidExitShelf(duringDrag: Bool) {
        exitRegion(duringDrag: duringDrag)
    }

    func dragOverShelfDidChange(_ over: Bool) {
        hostView.setDragOverShelf(over)
    }

    // MARK: EdgeStripDelegate

    func edgeStrip(_ strip: EdgeStripWindow, pointerDidEnterViaDrag viaDrag: Bool) {
        guard usesEdgeDock else {
            setTabsShown(false)
            return
        }
        if viaDrag {
            cancelEdgeTransfer(resetWallExit: true)
            if !panel.isVisible {
                revealedForDrag = true
                markRevealUsed()
            }
            preferredScreen = strip.pinnedScreen
            preferredEdge = strip.edge
            enterRegion(immediate: true)
            return
        }

        if shelvesOnEdgeTouch,
           edgeShelvingGesture.requiresWallExit || edgeShelvingTask != nil || shelvedStrip === strip {
            return
        }

        // With edge transfer enabled, an open populated shelf owns this hover. Merely
        // approaching the wall must not re-home it before the destination outline's
        // confirmation dwell completes.
        if movesOpenShelfBetweenEdges,
           panel.isVisible,
           usesEdgeDock,
           !store.items.isEmpty,
           strip.edge != shownEdge || strip.pinnedScreen != shownScreen {
            return
        }

        // With hover reveal off and Control not held, a pass over the edge does nothing at
        // all — in particular it does not re-home the shelf, which would otherwise let an
        // incidental sweep along the left edge move the dock the user had settled on the
        // right. Holding Control is a deliberate hover, as if the setting were on. A live
        // ghost still lets the hover through, but only to bring the shelf back: the
        // edge it opens on is not saved as the shelf's home.
        let hoverRevealEnabled = hoverRevealRequested
        guard HoverRevealPolicy.armsReveal(
            revealOnHoverEnabled: hoverRevealEnabled,
            hasLiveGhosts: arrivals.hasLiveGhosts,
            usesEdgeDock: usesEdgeDock
        ) else {
            watchForControlReveal(at: strip)
            return
        }

        // A deliberate ordinary hover selects this as the shelf's future home.
        preferredScreen = strip.pinnedScreen
        preferredEdge = strip.edge
        if hoverRevealEnabled {
            persistPreferredEdge()
        }
        enterRegion(immediate: false)
    }

    /// Pressing Control with the pointer already resting at the edge counts as arriving
    /// with it held, and so does resting there for `restRevealDelay`. Polls
    /// `NSEvent.modifierFlags` rather than monitoring key events, which would need
    /// Accessibility permission; the watch ends when the pointer leaves this strip.
    private func watchForControlReveal(at strip: EdgeStripWindow) {
        controlRevealWatch?.cancel()
        controlRevealWatch = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            var restStart = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, !Task.isCancelled, self.hoveredStrip === strip else { return }
                guard !self.panel.isVisible else {
                    restStart = clock.now
                    continue
                }
                let rested = HoverRevealPolicy.restReveals(after: clock.now - restStart, isOn: self.revealOnRest)
                if rested || NSEvent.modifierFlags.contains(.control) {
                    if rested {
                        self.restRevealGranted = true
                    }
                    self.controlRevealWatch = nil
                    self.edgeStrip(strip, pointerDidEnterViaDrag: false)
                    return
                }
            }
        }
    }

    func edgeStripPointerDidExit(_ strip: EdgeStripWindow, duringDrag: Bool) {
        restRevealGranted = false
        guard usesEdgeDock else { return }
        exitRegion(duringDrag: duringDrag)
    }

    /// Which catch zone the pointer is in, tracked from the global pointer and drag
    /// samples. The strips are click-through, so AppKit no longer sends them enter/exit;
    /// matching their catch zones here runs the same entry and exit paths the tracking
    /// areas used to, and makes the drag case independent of whether flipping
    /// `ignoresMouseEvents` mid-session got them into an in-flight drag's destination set.
    ///
    /// Transitions only: `enterRegion` reasserts the panel's presentation, which should not
    /// run per sample.
    private func pointerDidMove(to point: NSPoint, duringDrag: Bool) {
        let strip = usesEdgeDock ? edgeStrips.first { $0.catchZoneContains(point) } : nil
        guard strip !== hoveredStrip else { return }
        let previous = hoveredStrip
        hoveredStrip = strip
        if let strip {
            edgeStrip(strip, pointerDidEnterViaDrag: duringDrag)
        } else if let previous {
            edgeStripPointerDidExit(previous, duringDrag: duringDrag)
        }
    }

    /// Height of the empty drop target — also the card's minimum size.
    private static let emptyStateHeight: CGFloat = 64
    /// The empty shelf no longer grows while a drag is in flight (it drowned out the
    /// row's landing thunk), so this matches the resting empty-state height.
    private static let dropTargetHeight: CGFloat = 64

    private static func initialPanelFrame() -> NSRect {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return NSRect(x: 0, y: 0, width: 300, height: emptyStateHeight)
        }
        return panelFrame(for: screen, edge: .left, contentHeight: emptyStateHeight, width: 300, centerY: nil)
    }

    /// The card height that hugs every rendered row: stored items plus recent-arrival
    /// ghosts. Counting only stored items lets a ghost adoption briefly floor the panel
    /// at one row, trapping the remaining ghosts inside a constrained ScrollView.
    private func contentHeight(for itemCount: Int) -> CGFloat {
        // This is the desired final height; live intermediate geometry comes from
        // `topStrip` synchronized with the window animation.
        let topStrip = desiredTopStrip.height
        let ghostCount = arrivals.suppressed ? 0 : arrivals.visibleGhosts.count
        let rowCount = itemCount + ghostCount + hostView.transformPlaceholderCount
        guard rowCount > 0 else {
            return (dragActive ? Self.dropTargetHeight : Self.emptyStateHeight) + topStrip
        }
        let theme = themeStore.theme
        if themeStore.stacksItems {
            return theme.contentPadding * 2 + topStrip + theme.rowHeight
        }
        let rows = CGFloat(rowCount) * theme.rowHeight
            + CGFloat(rowCount - 1) * theme.rowSpacing
        return theme.contentPadding * 2 + topStrip + rows
    }

    /// The content-hugging card frame on a screen + edge. Prefers the actual measured
    /// SwiftUI height; falls back to a per-item estimate before the first measurement.
    private func panelFrame(for screen: NSScreen, edge: ShelfEdge) -> NSRect {
        let width = cardWidth(for: edge)
        let height = usesSquareStack ? width : flooredContentHeight(on: screen, edge: edge)
        if edge == .notch, !themeStore.keepsBigNotchCardVertical, themeStore.heightFraction >= 0.4 {
            return Self.panelFrame(
                for: screen,
                edge: edge,
                contentHeight: width,
                width: height,
                centerY: nil
            )
        }
        return Self.panelFrame(
            for: screen,
            edge: edge,
            contentHeight: height,
            width: width,
            centerY: nil,
            shelvesUnderneath: pile.closedCount
        )
    }

    /// The Square size becomes a true square deck when stacking is on. The other sizes
    /// stack as well; they simply keep their own proportions rather than being forced
    /// to a square.
    private var usesSquareStack: Bool {
        themeStore.stacksItems && themeStore.sizePreset == .square
    }

    /// The content height with the user's Height slider applied: a floor at that
    /// fraction of the screen's usable height, so the card can be made taller than its
    /// contents — the extra space is all drop target. Zero floors nothing (hug content).
    /// Uses the same usable-height bounds as `panelFrame`, so the floor and the cap agree.
    private func flooredContentHeight(on screen: NSScreen, edge: ShelfEdge) -> CGFloat {
        let usable = screen.visibleFrame.height - (edge == .notch ? 40 : 24)
        return max(fittedContentHeight(), themeStore.heightFraction * usable)
    }

    /// The content height the card should hug: the measured SwiftUI height, floored at
    /// the per-item estimate. Rows are fixed-height so the estimate is exact — the floor
    /// keeps a stale or mid-transition measurement from ever shrinking the card below
    /// what the current item count needs. During a removal animation the measurement is
    /// mid-shrink (still *above* the estimate), so the estimate alone is the target.
    ///
    /// Counts from `lastItemCount`, not `store.items`: `@Published` emits on willSet, so
    /// while the items sink is running `store.items` still holds the *old* list — sizing
    /// from it would target the pre-removal height and the shrink would never move.
    private func fittedContentHeight() -> CGFloat {
        let estimate = contentHeight(for: lastItemCount)
        if removalResizeInFlight { return estimate }
        return max(measuredContentHeight ?? estimate, estimate)
    }

    /// The card's width on a given edge, with room for the shelf's name.
    private func cardWidth(for edge: ShelfEdge) -> CGFloat {
        max(
            rowsWidth(for: edge),
            RowMetrics.minimumCardWidth(shelfTitle: hostView.interaction.shelfTitle)
        )
    }

    /// The width the rows call for. Empty (and icons-only) it stays a compact strip.
    /// Named item rows hug the widest visible title; the Width setting is their ceiling
    /// rather than a fixed amount of empty card.
    private func rowsWidth(for edge: ShelfEdge) -> CGFloat {
        let showsGhosts = !arrivals.suppressed && !arrivals.visibleGhosts.isEmpty
        if sizingItems.isEmpty && hostView.transformPlaceholderCount == 0 && !showsGhosts {
            return Self.emptyCardWidth * themeStore.widthScale
        }
        let resultDetails = hostView.interaction.transformResultDetails
        guard themeStore.showsLabels || !resultDetails.isEmpty else {
            return compactCardWidth * themeStore.widthScale
        }

        let maximumListWidth = (edge == .notch ? 360 : 300)
            * themeStore.widthScale
        let theme = themeStore.theme
        let itemRows = sizingItems.compactMap { item
            -> (title: String, showsAction: Bool, showsRouteAction: Bool)? in
            guard themeStore.showsLabels || resultDetails[item.id] != nil else {
                return nil
            }
            let name = smartPerch.smartNames.presentation(
                for: item.id,
                originalTitle: item.metadata.title
            )
            return (
                title: name.title,
                showsAction: theme.showsDeleteButton && themeStore.showsLabels,
                showsRouteAction: themeStore.showsLabels
                    && smartPerch.routeSuggestions.suggestion(for: item.id) != nil
            )
        }
        let ghostRows = showsGhosts && themeStore.showsLabels ? arrivals.visibleGhosts.compactMap {
            ghost -> (title: String, showsAction: Bool, showsRouteAction: Bool)? in
            return (
                title: ghost.displayTitle(
                    smartName: smartPerch.smartNames.isEnabled
                        ? ghost.offer.flatMap { arrivals.smartName(for: $0) }
                        : nil,
                    usesScreenshotPlaceholder: smartPerch.smartNames.isEnabled
                ),
                // Match an adopted row's stable trailing slot. The ghost does not draw
                // the arrow yet, but reserving its room prevents title truncation and
                // keeps the card from changing width when clicked.
                showsAction: theme.showsDeleteButton,
                // A ghost has no drop record yet, so it can never carry a learned route.
                showsRouteAction: false
            )
        } : []
        let transformRows = themeStore.showsLabels ? hostView.interaction.transformPlaceholders.map {
            (title: $0.title, showsAction: false, showsRouteAction: false)
        } : []
        let resultRows = resultDetails.values.map {
            (title: $0, showsAction: false, showsRouteAction: false)
        }
        return RowMetrics.contentHuggingCardWidth(
            rows: itemRows + transformRows + resultRows + ghostRows,
            theme: theme,
            maximumWidth: maximumListWidth
        )
    }

    /// Width of the empty drop tile at 100% size. Style-independent — the tile's artwork
    /// (a fixed-size symbol) is identical in both styles, so the card must not change
    /// size when the style switches — but it does follow the user's size slider, like
    /// everything else.
    private static let emptyCardWidth: CGFloat = 80

    /// Width of the compact (icon-sized) card, for the empty drop target and icons-only mode.
    private var compactCardWidth: CGFloat {
        let theme = themeStore.theme
        return theme.contentPadding * 2 + 20 + theme.iconSize + 14
    }

    /// The floating-card frame on a given screen + edge: inset from that edge so the
    /// edge tab's catch zone (wider than the margin) still overlaps the panel — no
    /// dead zone on the hand-off. Height tracks the content, capped to the screen.
    private static func panelFrame(
        for screen: NSScreen, edge: ShelfEdge, contentHeight: CGFloat, width: CGFloat, centerY: CGFloat?,
        shelvesUnderneath: Int = 0
    ) -> NSRect {
        let visibleFrame = screen.visibleFrame

        if edge == .notch {
            // A card hanging from the notch: centered on it, dropping down from just
            // below the menu bar.
            let width = min(width, visibleFrame.width - 16)
            let height = min(contentHeight, visibleFrame.height - 40)
            let interval = EdgeStripWindow.notchXInterval(for: screen)
            let centerX = (interval.min + interval.max) / 2
            let x = min(max(centerX - width / 2, visibleFrame.minX + 8), visibleFrame.maxX - width - 8)
            let y = visibleFrame.maxY - height
            return NSRect(x: x, y: y, width: width, height: height)
        }

        let margin: CGFloat = 12
        let width = min(width, visibleFrame.width - margin)
        // Grow freely to fit the contents; only the physical screen height bounds it.
        let lowerBound = ShelfPileLayout.lowestCard(
            above: visibleFrame.minY, margin: 12, shelves: shelvesUnderneath
        )
        let height = min(contentHeight, visibleFrame.maxY - 12 - lowerBound)
        // Anchor on the cursor's Y when we have one (so the card opens beside the drag),
        // clamped to stay fully on-screen; otherwise fall back to vertical center.
        let y: CGFloat
        if let centerY {
            let upperBound = visibleFrame.maxY - height - 12
            y = min(max(centerY - height / 2, lowerBound), max(lowerBound, upperBound))
        } else {
            y = max(visibleFrame.minY + (visibleFrame.height - height) / 2, lowerBound)
        }
        let x = edge == .left ? visibleFrame.minX + margin : visibleFrame.maxX - width - margin

        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func installEdgeStripIfNeeded() {
        guard edgeStrips.isEmpty else {
            return
        }

        guard !NSScreen.screens.isEmpty else {
            NSLog("Perch edge tab not installed: no screen available")
            return
        }

        var strips: [EdgeStripWindow] = []
        if edgeSettings.isEnabled(.right) {
            for screen in Self.screensWithOuterEdge(.right) {
                strips.append(makeStrip(on: screen, edge: .right))
            }
        }
        if edgeSettings.isEnabled(.left) {
            for screen in Self.screensWithOuterEdge(.left) {
                strips.append(makeStrip(on: screen, edge: .left))
            }
        }
        if edgeSettings.isEnabled(.notch) {
            for screen in NSScreen.screens where EdgeStripWindow.hasNotch(screen) {
                strips.append(makeStrip(on: screen, edge: .notch))
            }
        }
        edgeStrips = strips
        NSLog("Perch installed \(strips.count) edge tab(s) across \(NSScreen.screens.count) screen(s)")
    }

    /// Tear down and recreate the edge tabs for the current screen layout. If the shelf
    /// is open on a display that's gone, retract it so it can't be stranded off-screen.
    private func rebuildEdgeStrips() {
        let shelvedEdge = shelvedStrip?.edge
        let shelvedScreen = Self.liveScreen(shelvedStrip?.pinnedScreen)
        shelvedStrip = nil
        cancelEdgeShelving()
        cancelEdgeTransfer(resetWallExit: true)
        for strip in edgeStrips {
            strip.orderOut(nil)
        }
        edgeStrips.removeAll()
        hoveredStrip = nil
        installEdgeStripIfNeeded()
        if let shelvedEdge, let shelvedScreen {
            shelvedStrip = edgeStrips.first {
                $0.edge == shelvedEdge && $0.pinnedScreen == shelvedScreen
            }
            if shelvedStrip != nil {
                shownScreen = shelvedScreen
            }
        }

        // Retract if the shelf is open on a screen that's gone or an edge now disabled.
        let screenGone = shownScreen.map { !NSScreen.screens.contains($0) } ?? false
        if panel.isVisible, revealMode == .edge, screenGone || !edgeSettings.isEnabled(shownEdge) {
            if screenGone {
                preferredScreen = nil
                shownScreen = nil
            }
            hideShelf(animated: false, reason: screenGone ? "screen disconnected" : "edge turned off")
        }
        relocateStrandedFreeShelf()
        NSLog("Perch rebuilt edge tabs (\(NSScreen.screens.count) screen(s), edges \(edgeSettings.enabledEdges.map(\.rawValue).sorted()))")
    }

    /// A free-floating shelf pinned on a display that's gone (or rearranged away) would
    /// otherwise stay "visible" at coordinates outside every live screen — unreachable
    /// forever, because a visible panel blocks every reveal path, the edge tabs are inert
    /// in free mode, and a free shelf never auto-retracts. Re-pin it onto a live screen,
    /// centered (the dead display's coordinates mean nothing on this one).
    private func relocateStrandedFreeShelf() {
        guard revealMode == .free, panel.isVisible else { return }
        if let pinned = summonScreen, !NSScreen.screens.contains(pinned) {
            summonScreen = NSScreen.screens.first(where: { $0.frame.intersects(panel.frame) })
                ?? NSScreen.main ?? NSScreen.screens.first
        }
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(panel.frame) }) else { return }
        NSLog("Perch relocating stranded free shelf from \(NSStringFromRect(panel.frame))")
        summonScreen = NSScreen.main ?? NSScreen.screens.first
        freeTopLeft = nil
        windowController.resize(to: freePanelFrame(), animated: false)
        freeTopLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
    }

    /// Reopening the app (Finder/Dock double-click) is the one affordance left when the
    /// shelf is unreachable — rescue anything stranded and bring the shelf into view.
    func handleReopen() {
        if revealMode == .free {
            relocateStrandedFreeShelf()
            windowController.ensurePresented()
            return
        }
        // Reopen is also the recovery affordance for a panel whose AppKit visibility,
        // render state, and interaction state diverged during menu tracking. Clear all
        // transient holds and perform a real reveal even if `isVisible` claims the
        // panel is already open; the reveal invalidates any stale hide completion and
        // restores the canonical edge frame/alpha/front ordering.
        cancelOpen()
        cancelRetract()
        stopRetractWatcher()
        pointerInRegion = false
        revealedForDrag = false
        dragOutDockedFrame = nil
        hostView.resetInteraction()
        preferredScreen = Self.liveScreen(shownScreen ?? preferredScreen)
        preferredEdge = shownEdge
        revealAtPreferredEdge()
        startRetractWatcher()
    }

    /// Adopt the edges chosen during first run, then show them off. Applying the
    /// selection first means the tabs are already rebuilt by the time they are lit.
    var showsItemNames: Bool { themeStore.showsLabels }

    /// Reopens the welcome window, seeded with the current settings.
    var onShowWelcome: (() -> Void)?

    func showShortcuts() {
        shortcutsWindow.show()
    }

    /// Applies what the welcome window asked, besides the edges.
    func adopt(showsItemNames: Bool, presence: ShelfPresence?) {
        themeStore.showsLabels = showsItemNames
        presence?.apply(to: themeStore)
    }

    /// How much Perch shows up, or nil for a mix no choice makes.
    var presence: ShelfPresence? { ShelfPresence(themeStore: themeStore) }

    func completeFirstRun(enabling edges: Set<ShelfEdge>) {
        edgeSettings.setEnabledEdges(edges)
        // Only retarget when the current home is no longer on offer. A returning user
        // taking the tour again has a home edge they chose long ago; picking a new one
        // out from under them because `homeEdge` prefers the left would move a shelf
        // they never asked to move.
        if !edges.contains(preferredEdge) {
            preferredEdge = Self.homeEdge(among: edges)
        }
        demonstrateShelfLocation()
    }

    /// The edges currently enabled, for seeding a revisited welcome window with what the
    /// user already has rather than with Perch's defaults.
    var currentEnabledEdges: Set<ShelfEdge> { edgeSettings.enabledEdges }

    /// Which of the chosen edges the card itself comes out of. `revealAtPreferredEdge`
    /// would otherwise fall back to whichever dock happens to be nearest the pointer —
    /// fine for a stale preference mid-session, but on first run it would seat the shelf
    /// wherever the welcome window left the mouse. Left is the default home; the order
    /// below is only consulted when the user turned left off.
    static func homeEdge(among edges: Set<ShelfEdge>) -> ShelfEdge {
        [.left, .right, .notch].first(where: edges.contains) ?? .left
    }

    /// The last beat of first run: light every enabled edge tab at once, slide the card
    /// out at the shelf's home edge, hold both long enough to be seen, then put
    /// everything back and resume ordinary behavior. Words in a window cannot convey
    /// *where* an invisible app lives; seeing its edges light up can.
    ///
    /// Only one card exists, so it can only *be* at one edge at a time. The other chosen
    /// edges get a still copy of it (`ShelfGhostCardWindow`) at the frame the shelf would
    /// occupy there, so every edge the user picked shows a shelf at the same moment.
    ///
    /// Mirrors the arrival reveal rather than `revealIfNeeded`: no retract watcher is
    /// started, because the card is empty and the watcher would pull it back within a
    /// frame or two of appearing. One scheduled hide replaces it.
    func demonstrateShelfLocation() {
        guard !panel.isVisible else { return }
        NSLog("Perch is showing a first-run reveal at the \(preferredEdge.rawValue) edge")
        // Not a hover, so the pointer wandering nearby must not take the reveal back
        // before the user has looked at it.
        markRevealUsed()
        revealAtPreferredEdge()
        // Every tab, not just the shelf's home one: the point is to show the user each
        // edge they picked. Normal behavior shows only the nearest tab, and only mid-drag.
        setTabsShown(true)
        showFirstRunEdgeGhosts()

        firstRunDemoTask?.cancel()
        firstRunDemoTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard let self, !Task.isCancelled else { return }
            self.firstRunDemoTask = nil
            // Back to normal: tabs are a drag-time reminder, not permanent furniture.
            // This runs even when the user has already adopted the card below, because
            // the tabs and the outlines are the demonstration's alone to clean up.
            if !self.dragActive {
                self.setTabsShown(false)
            }
            self.clearFirstRunEdgeGhosts()
            // Anything the user did in the meantime — dropping something on it, tearing
            // it off its edge, locking it — outranks the demonstration's own cleanup.
            guard self.panel.isVisible,
                  self.revealMode == .edge,
                  self.store.items.isEmpty
            else { return }
            self.hideShelf(animated: true)
        }
    }

    /// Put a copy of the card at each *other* enabled edge on the screen the
    /// demonstration is playing on, so every edge the user chose shows a shelf and not
    /// just a tab. Same screen only: filling every dock on a three-monitor desk would
    /// say "Perch is everywhere" instead of "here is where yours lives", and the real
    /// card the copies are standing in for is on this screen.
    private func showFirstRunEdgeGhosts() {
        clearFirstRunEdgeGhosts()
        guard let screen = Self.liveScreen(shownScreen) else { return }
        let otherEdges = Set(
            edgeStrips
                .filter { $0.pinnedScreen == screen && $0.edge != shownEdge }
                .map(\.edge)
        )
        for edge in otherEdges {
            let ghost = ShelfGhostCardWindow(
                theme: themeStore.theme,
                frame: panelFrame(for: screen, edge: edge)
            )
            ghost.reveal()
            firstRunEdgeGhosts.append(ghost)
        }
        NSLog("Perch is showing \(otherEdges.count) first-run card copies at \(otherEdges.map(\.rawValue).sorted())")
    }

    private func clearFirstRunEdgeGhosts() {
        for ghost in firstRunEdgeGhosts {
            ghost.dismiss()
        }
        firstRunEdgeGhosts.removeAll()
    }

    /// Menu tracking may consume the mouse exit/up that normally clears hover and drag
    /// holds. Rebuild the keep-open decision from the actual cursor when it ends.
    private func contextMenuDidClose() {
        guard revealMode == .edge, panel.isVisible else { return }
        let overShelf = pointerOverShelfOrTab(NSEvent.mouseLocation)
        pointerInRegion = overShelf
        if !dragActive {
            revealedForDrag = false
            dragOutDockedFrame = nil
        }
        startRetractWatcher()
        guard !overShelf, store.items.isEmpty else { return }
        scheduleRetract(immediate: true)
    }

    /// `screen` if it's still attached, else the main/first live screen. Stale NSScreen
    /// references (kept across a display disconnect) answer frame queries in a dead
    /// coordinate space, which is how a card ends up outside every live screen.
    private static func liveScreen(_ screen: NSScreen?) -> NSScreen? {
        if let screen, NSScreen.screens.contains(screen) { return screen }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func makeStrip(on screen: NSScreen, edge: ShelfEdge) -> EdgeStripWindow {
        let strip = EdgeStripWindow(screen: screen, edge: edge, themeStore: themeStore)
        strip.stripDelegate = self
        // A strip built mid-drag (a display change during one) has to match the others.
        strip.setAcceptsMouseEvents(
            ShelfMouseEventPolicy.edgeStripAcceptsMouseEvents(dragActive: dragSessionLive)
        )
        strip.orderFrontRegardless()
        NSLog("Perch edge tab (\(edge)) installed at frame \(NSStringFromRect(strip.frame))")
        return strip
    }

    /// Screens whose given edge is a true outer edge of the desktop — i.e. no other
    /// screen sits immediately beyond it (which would make the edge an internal seam
    /// and put a useless tab in the middle of the desktop).
    private static func screensWithOuterEdge(_ edge: ShelfEdge) -> [NSScreen] {
        let screens = NSScreen.screens
        return screens.filter { screen in
            let edgeX = edge == .left ? screen.frame.minX : screen.frame.maxX
            let hasNeighborBeyond = screens.contains { other in
                guard other != screen,
                      other.frame.minY < screen.frame.maxY,
                      other.frame.maxY > screen.frame.minY else {
                    return false
                }
                return edge == .left
                    ? abs(other.frame.maxX - edgeX) < 1
                    : abs(other.frame.minX - edgeX) < 1
            }
            return !hasNeighborBeyond
        }
    }

    /// The pointer (hover or drag) entered the tab or panel. Drags reveal at once;
    /// a plain hover waits briefly so brushing past the edge does not pop it open.
    private func enterRegion(immediate: Bool) {
        if !immediate, shelvesOnEdgeTouch,
           shelvedStrip != nil || edgeShelvingTask != nil { return }
        cancelRetract()

        if immediate {
            cancelOpen()
            pointerInRegion = true
            revealIfNeeded()
            return
        }

        cancelOpen()
        // A quick Control tap arms the reveal; it need not still be held when the dwell ends.
        let controlHeldAtArm = NSEvent.modifierFlags.contains(.control)
        let peeks = !panel.isVisible && HoverRevealPolicy.peeks(
            peekEnabled: peekOnHover,
            revealOnHoverEnabled: revealOnHover,
            deliberate: controlHeldAtArm || restRevealGranted,
            hasLiveGhosts: arrivals.hasLiveGhosts
        )
        // A waiting new file is worth showing outright, solid and without the dwell.
        let showsAtOnce = peeks || arrivals.hasLiveGhosts
        // Never peek over a pointer that is busy: a held button is a scrollbar drag or a
        // text selection running along the edge, not a reach for the shelf.
        if peeks, NSEvent.pressedMouseButtons != 0 { return }
        openTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                for: showsAtOnce ? HoverRevealPolicy.peekRevealDwell : HoverRevealPolicy.solidRevealDwell
            )
            guard let self, !Task.isCancelled else { return }
            // The pointer has to have *stayed* at the edge. Nothing used to re-check this,
            // so brushing past on the way somewhere else was enough to drop a card under
            // the cursor — which is the dwell requirement, at no cost in new state: the
            // real cursor is authoritative, and the delay above is the dwell.
            guard HoverRevealPolicy.completesArmedReveal(
                revealOnHoverEnabled: controlHeldAtArm || self.hoverRevealRequested,
                hasLiveGhosts: self.arrivals.hasLiveGhosts,
                pointerStillInCatchZone: self.pointerOverEdgeCatchZone(NSEvent.mouseLocation)
            ) else {
                self.openTask = nil
                return
            }
            // A reveal this hover is about to perform is provisional: if the pointer
            // leaves again with nothing done, it is taken back.
            if !self.panel.isVisible {
                self.revealProvenance = .unusedHover
            }
            self.pointerInRegion = true
            let peeking = peeks && !self.panel.isVisible && NSEvent.pressedMouseButtons == 0
            if peeking {
                self.windowController.setPeeking(true)
            }
            // Going back for a ghost with hover reveal off is the user fetching an offer,
            // not the shelf offering it again — it must not spend the ghost's reveals.
            self.revealIfNeeded(
                spendingArrivalOffers: controlHeldAtArm || self.hoverRevealRequested,
                reason: controlHeldAtArm ? "control"
                    : self.restRevealGranted ? "rested at edge" : "hover"
            )
            if peeking {
                self.startPeekWatch()
            }
            self.openTask = nil
        }
    }

    /// The user did something with the card, so it is no longer a provisional hover reveal
    /// and stays out until it empties (or is dismissed) as before.
    private func markRevealUsed() {
        revealProvenance = .used
        cancelEdgeTransfer(resetWallExit: true)
        arrivalAutoHideTask?.cancel()
        arrivalAutoHideTask = nil
        arrivalPreviewFollowsPointer = false
    }

    /// The pointer left the region. A plain hover exit retracts immediately. Drag exits
    /// are *ignored* here: the card emits spurious exit events while it animates and
    /// resizes in, which would yank an empty shelf out from under an in-flight drop —
    /// the retract watcher governs the drag case from the real cursor position instead.
    private func exitRegion(duringDrag: Bool) {
        cancelOpen()
        // A free-floating shelf is persistent — it ignores pointer-out and manages its
        // own dismissal (✕ or emptying out).
        if revealMode == .free { return }
        // A fast drag-to-pin can outrun the card between drag events; don't let the
        // momentary exit retract an empty card mid-gesture.
        if dragOutDockedFrame != nil { return }
        // Tracking areas can report an ordinary mouse exit while AppKit is actually
        // routing a system drag. The controller's global drag state is authoritative.
        if duringDrag || dragActive { return }
        pointerInRegion = false
        // A context menu open over the shelf keeps it alive even as the pointer wanders
        // into submenus outside the card.
        if holdsShelfOpen { return }
        // An empty card has nothing holding it out, and an unused hover reveal is taken
        // back however much sits on it. `scheduleRetract` re-checks the full policy.
        guard store.items.isEmpty || revealProvenance == .unusedHover else { return }
        // Moving off the (centered) card toward the tab still reads as a card-exit, but
        // it's really a hand-off across the gap — only retract instantly when the pointer
        // has actually left the whole tab↔card corridor; otherwise let the watcher decide.
        if pointerOverShelfOrTab(NSEvent.mouseLocation) { return }
        scheduleRetract(immediate: true)
    }

    /// While the shelf is open, poll the real cursor position and retract once it's
    /// empty and the pointer has left both the card and the tab. Polling (rather than
    /// the panel's own enter/exit events) stays correct across the reveal animation,
    /// the resize-to-fit, and drops that swallow the mouse-up — all of which make the
    /// per-window drag events unreliable.
    private func startRetractWatcher() {
        retractWatcher?.cancel()
        retractWatcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self, !Task.isCancelled, self.panel.isVisible else { return }
                // Self-heal a stuck overflow-scroll offset while the shelf is open (a
                // drop mid-drag can defer the resize past the clamp in
                // contentHeightDidChange), and a sheared contentView (see
                // healContentViewShear) no matter what produced it.
                self.hostView.clampScrollToTopIfContentFits()
                self.windowController.healContentViewShear()
                let pointerIsOverShelf = self.pointerOverShelfOrTab(
                    NSEvent.mouseLocation
                )
                guard self.shouldAutomaticallyRetractShelf(
                    pointerInKeepAliveRegion: pointerIsOverShelf
                ) else {
                    continue
                }
                self.hostView.resetInteraction()
                self.cancelEdgeTransfer(resetWallExit: true)
                self.windowController.hide(animated: true, reason: "pointer left")
                return
            }
        }
    }

    private func stopRetractWatcher() {
        retractWatcher?.cancel()
        retractWatcher = nil
    }

    /// Whether the cursor is within the keep-open corridor: the card, its pile, any tab, or the
    /// span bridging the active tab to the (centered) card — so carrying a drag from the
    /// tab across the gap to the card never reads as "left the shelf" (screen coords).
    private func pointerOverShelfOrTab(_ point: NSPoint) -> Bool {
        if keepAliveRegion().contains(point) || pile.occupiedFrames.contains(where: { $0.contains(point) }) {
            return true
        }
        return pointerOverEdgeCatchZone(point)
    }

    /// Whether the cursor is inside any enabled edge dock's catch zone (screen coords).
    private func pointerOverEdgeCatchZone(_ point: NSPoint) -> Bool {
        edgeStrips.contains { $0.catchZoneContains(point) }
    }

    /// The card's frame unioned with the active edge's tab, so the rectangle spans the
    /// whole corridor between the tab and the centered card.
    private func keepAliveRegion() -> NSRect {
        var region = panel.frame.insetBy(dx: -14, dy: -14)
        if let tab = edgeStrips.first(where: { $0.edge == shownEdge }) {
            region = region.union(tab.frame)
        }
        return region
    }

    /// Open and stay open while the shelf holds items; retract once empty (unless the
    /// pointer is hovering it).
    private func shelfContentDidChange(isEmpty: Bool) {
        if isEmpty {
            guard !openingAnotherShelf, !savedShelves.showsMainOnceEmptied else { return }
            // A free shelf lives until it empties (the last item left) — then it's done,
            // unless "Keep Open When Empty" pins it in place as the empty drop tile.
            if revealMode == .free {
                if keepsEmptyFreeShelf {
                    // The last measurement still reflects the departed rows; drop it so
                    // the card animates down to the empty tile's estimated size.
                    measuredContentHeight = nil
                    resizeToFitVisible()
                } else {
                    dismissFreeShelf()
                }
            } else if !pointerInRegion {
                scheduleRetract()
            }
        } else if !savedShelves.isLeavingEmptied || panel.isVisible {
            // Content arriving on the shelf is a reason for it to be out in its own right,
            // whatever opened it.
            markRevealUsed()
            cancelRetract()
            revealIfNeeded(reason: "content arrived")
        }
    }

    private func revealIfNeeded(spendingArrivalOffers: Bool = true, reason: String = "edge") {
        if !panel.isVisible {
            menuBarPinned = false
            dismissedUnderPointer = false
        }
        shelvedStrip = nil
        cancelEdgeShelving()
        cancelRetract()
        startRetractWatcher()
        guard !panel.isVisible else {
            // Treat edge activation as a repair signal too. AppKit can report a panel
            // visible after menu/animation races even though its alpha, content layer,
            // or ordering no longer matches that state.
            windowController.ensurePresented()
            return
        }
        refreshArrivals(markRevealed: spendingArrivalOffers)
        revealAtPreferredEdge()
        if panel.isVisible {
            PerchLog.action("shelf shown (\(reason), \(shownEdge))" + (windowController.isPeeking ? " faded" : ""))
        }
    }

    /// Reveal (or reposition) the panel at the current preferred screen + edge.
    private func revealAtPreferredEdge(
        transitioningBetweenEdges: Bool = false
    ) {
        // `preferredEdge` can be stale (including its launch default of `.left`) after
        // settings change. Resolve it through the installed strips—the authoritative
        // set of enabled, physically available docks—before any reveal. This keeps
        // automatic arrival/screenshot reveals off disabled edges too.
        guard let strip = resolvedPreferredStrip() else {
            NSLog("Perch reveal skipped: no enabled edge dock is available")
            return
        }
        reveal(
            at: strip,
            rememberingAsPreferred: true,
            transitioningBetweenEdges: transitioningBetweenEdges
        )
    }

    /// A recent-arrival ghost is a temporary preview, so choose its edge from the live
    /// pointer without changing the user's normal home edge.
    @discardableResult
    private func revealAtNearestEdge(to point: NSPoint) -> Bool {
        guard let strip = nearestStrip(to: point) else {
            NSLog("Perch arrival reveal skipped: no enabled edge dock is available")
            return false
        }
        reveal(at: strip, rememberingAsPreferred: false)
        return true
    }

    private func reveal(
        at strip: EdgeStripWindow,
        rememberingAsPreferred: Bool,
        transitioningBetweenEdges: Bool = false,
        slidingFromEdge: Bool = false
    ) {
        dismissedUnderPointer = false
        shelvedStrip = nil
        cancelEdgeShelving()
        if strip.wallContactContains(NSEvent.mouseLocation) {
            edgeShelvingGesture.consumeContact()
        }
        if rememberingAsPreferred {
            preferredScreen = strip.pinnedScreen
            preferredEdge = strip.edge
            persistPreferredEdge()
        }
        clearSystemDockAttachment()

        // Docking at an edge clears any leftover free-mode layout, including the lock.
        dismissingFreeShelfResetTask?.cancel()
        dismissingFreeShelfResetTask = nil
        dismissingFreeShelf = false
        revealMode = .edge
        freeShelfLocked = false
        hostView.setLockedInPlace(false)
        hostView.setFreeMode(false)
        let screen = Self.liveScreen(strip.pinnedScreen)
        let edge = strip.edge
        shownScreen = screen
        shownEdge = edge
        let frame = screen.map { panelFrame(for: $0, edge: edge) } ?? Self.initialPanelFrame()
        if transitioningBetweenEdges {
            windowController.retargetAcrossEdges(to: frame, edge: edge)
        } else {
            windowController.reveal(
                animated: true,
                targetFrame: frame,
                edge: edge,
                slidingFromEdge: slidingFromEdge
            )
        }
    }

    /// Preserve the current preference when it still names an installed dock. If its
    /// edge was disabled or its screen disappeared, fall back to the closest enabled
    /// strip instead of silently drawing the shelf on the stale edge.
    private func resolvedPreferredStrip() -> EdgeStripWindow? {
        if let preferredScreen,
           let exact = edgeStrips.first(where: {
               $0.edge == preferredEdge && $0.pinnedScreen == preferredScreen
           }) {
            return exact
        }

        let point = NSEvent.mouseLocation
        let sameEdge = edgeStrips.filter { $0.edge == preferredEdge }
        if let nearestOnPreferredEdge = sameEdge.min(by: {
            Self.distance(from: point, to: $0.frame) < Self.distance(from: point, to: $1.frame)
        }) {
            return nearestOnPreferredEdge
        }
        return nearestStrip(to: point)
    }

    private func persistPreferredEdge() {
        UserDefaults.standard.set(
            preferredEdge.rawValue,
            forKey: Self.preferredEdgeKey
        )
    }

    private func cancelOpen() {
        openTask?.cancel()
        openTask = nil
    }

    /// While the shelf peeks, solidify it once the pointer has rested on the card for
    /// `peekCommitDelay`, or at once for a drag or a held Control. Leaving needs nothing
    /// here: the retract watcher reads the real cursor, which a click-through window
    /// does not change, and takes back an unused hover reveal as usual.
    private func startPeekWatch() {
        peekWatch?.cancel()
        peekWatch = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            var restingSince: ContinuousClock.Instant?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(30))
                guard let self, !Task.isCancelled,
                      self.panel.isVisible, self.windowController.isPeeking else { return }
                if self.dragActive || NSEvent.modifierFlags.contains(.control) {
                    self.windowController.setPeeking(false)
                    return
                }
                guard self.panel.frame.contains(NSEvent.mouseLocation) else {
                    restingSince = nil
                    continue
                }
                let start = restingSince ?? clock.now
                restingSince = start
                if clock.now - start >= HoverRevealPolicy.peekCommitDelay {
                    self.windowController.setPeeking(false)
                    return
                }
            }
        }
    }

    private func cancelRetract() {
        retractTask?.cancel()
        retractTask = nil
    }

    /// Retract the shelf back to the tab. A hover exit passes `immediate` for a
    /// zero-delay dismissal; a drag exit keeps a brief grace so the tab↔panel
    /// hand-off (which fires a spurious exit then re-enter) isn't cut off. Either way
    /// a re-enter or new content cancels it.
    private func scheduleRetract(immediate: Bool = false) {
        cancelRetract()
        retractTask = Task { @MainActor [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 130_000_000)
            }
            guard let self, !Task.isCancelled else { return }
            // Re-check every visibility hold, including a system drag that may have
            // begun after this task was scheduled.
            guard self.shouldAutomaticallyRetractShelf(
                pointerInKeepAliveRegion: self.pointerInRegion
            ) else {
                self.retractTask = nil
                return
            }
            self.hostView.resetInteraction()
            self.cancelEdgeTransfer(resetWallExit: true)
            self.windowController.hide(animated: true, reason: "pointer left")
            self.retractTask = nil
        }
    }

    private func shouldAutomaticallyRetractShelf(
        pointerInKeepAliveRegion: Bool
    ) -> Bool {
        if menuBarPinned, panel.isVisible { return false }
        return ShelfRetractionPolicy.shouldRetractShelf(
            reveal: revealProvenance,
            dragActive: dragActive || edgeTransferTask != nil || edgeShelvingTask != nil,
            shelfDragActive: dragOutDockedFrame != nil,
            isFreeFloating: revealMode == .free,
            isEmpty: store.items.isEmpty,
            pointerInKeepAliveRegion: pointerInKeepAliveRegion,
            contextMenuOpen: holdsShelfOpen
        )
    }

    private var holdsShelfOpen: Bool { hostView.holdsShelfOpen || pile.holdsShelfOpen }

    // MARK: Saved shelves

    private func connectSavedShelves() {
        savedShelves.prompts = .alerts
        savedShelves.isBusy = { [weak self] in
            guard let self else { return true }
            return self.pendingDeliveries > 0
                || self.transformCoordinator.isRunning
                || self.mergePDFWindow.isOpen
                || self.splitPDFWindow.isOpen
                || self.dragActive
                || self.vendSessionActive
                || !self.hostView.interaction.deletingItemIDs.isEmpty
                || !self.hostView.interaction.vendingItemIDs.isEmpty
        }
        savedShelves.willSwitch = { [weak self] keepsShelfUp in
            guard let self else { return }
            // First, since saving a name still being typed ends in a `didSwitch` of its own.
            self.hostView.prepareForShelfSwitch()
            self.openingAnotherShelf = keepsShelfUp
        }
        savedShelves.didSwitch = { [weak self] keepsShelfUp in
            self?.shelfDidSwitch(keepsShelfUp: keepsShelfUp)
        }
        savedShelves.titleChanged = { [weak self] title in
            self?.hostView.interaction.shelfTitle = title
        }
        savedShelves.renameInPlace = { [weak self] in self?.hostView.beginShelfRename() ?? false }
        savedShelves.pileChanged = { [weak self] in self?.pile.reload() }
        savedShelves.didMoveItems = { [weak self] in self?.clipboard.shelfItemsMoved($0) }
        hostView.onRenameShelfRequested = { [weak self] in self?.savedShelves.renameOpenShelf() }
        hostView.onRenameShelf = { [weak self] name in self?.savedShelves.renameOpenShelf(to: name) }
        connectPile()
        let makeItem = { [weak self] () -> NSMenuItem? in
            self.flatMap { SavedShelvesMenu.makeItem(for: $0.savedShelves) }
        }
        savedShelvesSettingObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.savedShelves.settingsDidChange() }
        }
        hostView.makeShelvesMenuItem = makeItem
        menuBarIcon.makeShelvesMenuItem = makeItem
    }

    private func connectPile() {
        pile.shelves = { [weak self] in self?.savedShelves.pile() ?? [] }
        pile.button = { [weak self] in
            self.flatMap { $0.hostView.interaction.shelfButton(isEmpty: $0.store.items.isEmpty) }
        }
        pile.isHovered = { [weak self] in self?.hostView.interaction.isCardHovered ?? false }
        pile.side = { [weak self] in
            guard let self, self.revealMode == .edge else { return .center }
            switch self.shownEdge {
            case .left: return .left
            case .right: return .right
            case .notch: return .center
            }
        }
        pile.onButton = { [weak self] in self?.pressShelfButton($0) }
        pile.onOpen = { [weak self] id in
            guard let self, !self.beepsIfBusy() else { return }
            self.markRevealUsed()
            // The list is about to go from under the pointer, which mustn't hide the shelf.
            let clicked = self.panel.frame.union(self.pile.pilePanel.frame)
            self.savedShelves.open(id)
            self.hostView.shelfChangedUnderClick(renamesOnDoubleClick: id != nil)
            self.pile.holdPointer(at: clicked, catchesScrolls: false)
        }
        pile.onRename = { [weak self] in self?.savedShelves.rename($0, to: $1) }
        pile.onRenameOpenShelf = { [weak self] in self?.savedShelves.renameOpenShelf() }
        pile.onDelete = { [weak self] id in
            guard let self, !self.beepsIfBusy() else { return }
            self.markRevealUsed()
            self.savedShelves.delete(id)
        }
        pile.onLetGo = { [weak self] in self?.contextMenuDidClose() }
        pile.onPointerEntered = { [weak self] in
            self?.pointerDidEnterShelf()
            self?.hostView.pointerEnteredPile()
        }
        pile.onPointerLeft = { [weak self] in
            self?.hostView.pointerMayHaveLeft()
            self?.pointerDidExitShelf(duringDrag: false)
        }
        hostView.pointerIsOnPile = { [weak self] in
            self?.pile.occupiedFrames.contains { $0.contains(NSEvent.mouseLocation) } ?? false
        }
        hostView.onScroll = { [weak self] in self?.handleSwipe($0) ?? false }
        pile.onScroll = { [weak self] in self?.handleSwipe($0) ?? false }
        // While the card gives way, the pile stays where it is.
        cardPull.onChange = { [weak self] in
            self?.pile.setRestingCard($0)
            if $0 == nil { self?.swipeLabel.hide() }
        }
        windowController.onPhaseChange = { [weak self] in self?.pile.cardPhaseDidChange($0, isPeeking: $1) }
        windowController.onMotion = { [weak self] in self?.pile.follow($0) }

        // Published before the change; the button reads the state after it.
        hostView.interaction.$isCardHovered.map { _ in () }
            .merge(with: hostView.interaction.$shelfTitle.map { _ in () }, store.$items.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.pile.hoverDidChange() }
            .store(in: &pileCancellables)
        themeStore.$style.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.pile.reload() }
            .store(in: &pileCancellables)
    }

    /// Files still arriving would end up on the wrong shelf.
    private func beepsIfBusy() -> Bool {
        guard savedShelves.isBusy() else { return false }
        NSSound.beep()
        return true
    }

    private func pressShelfButton(_ button: ShelfTitle.Button) {
        guard !beepsIfBusy() else { return }
        markRevealUsed()
        let card = panel.frame
        let picture = button == .newShelf ? ShelfCardFlight.picture(of: panel) : nil
        switch button {
        case .newShelf: savedShelves.newShelf()
        case .main: savedShelves.open(nil)
        }
        hostView.shelfChangedUnderClick(renamesOnDoubleClick: false)
        pile.holdPointer(at: card.union(pile.buttonPanel.frame), catchesScrolls: false)
        // Down to where the card, now empty, will have its first edge.
        guard let picture, store.items.isEmpty, let target = fitFrame() else { return }
        let edge = ShelfPileLayout(
            count: max(1, pile.closedCount), card: target, cornerRadius: 0, screen: target, side: .center
        ).tucked[0]
        ShelfCardFlight.sink(
            picture, from: card, to: edge, under: panel, theme: themeStore.theme
        )
    }

    // MARK: Swiping between shelves

    private var swipeStartsNew: Bool { savedShelves.swipeStartsNew(from: pile.entries) }

    private func handleSwipe(_ event: NSEvent) -> Bool {
        guard panel.isVisible, pile.entries.canSwipe(startsNew: swipeStartsNew) else { return false }
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let result = swipe.handle(
            ShelfSwipeTracker.Input(
                phase: event.phase,
                momentumPhase: event.momentumPhase,
                deltaX: event.scrollingDeltaX * scale,
                deltaY: event.scrollingDeltaY * scale,
                time: event.timestamp
            )
        )
        switch result {
        case .notASwipe: return false
        case .swallowed: break
        case let .pull(distance):
            if !hostView.isDraggingShelf { pullCard(by: distance) }
        case .release:
            cardPull.letGo()
            swipeLabel.hide()
        case let .step(step): stepThroughPile(step)
        }
        return true
    }

    private func pullCard(by distance: CGFloat) {
        cardPull.pull(by: distance)
        // The open list already says where everything is.
        guard distance != 0, !pile.isSpread, let card = cardPull.restingFrame else { return swipeLabel.hide() }
        swipeLabel.show(
            pile.entries.hint(swiping: distance < 0 ? 1 : -1, startsNew: swipeStartsNew),
            pulled: distance, card: card, over: panel, theme: themeStore.theme
        )
    }

    private func stepThroughPile(_ step: Int) {
        guard !beepsIfBusy() else {
            cardPull.letGo()
            swipeLabel.hide()
            return
        }
        markRevealUsed()
        let next = pile.entries.stop(swiping: step, startsNew: swipeStartsNew)
        let pulled = panel.frame
        let picture = ShelfCardFlight.picture(of: panel)
        cardPull.end()
        let card = panel.frame
        pile.setSpread(false)
        savedShelves.go(to: next)
        pile.holdPointer(at: card, catchesScrolls: true)
        if let picture {
            ShelfCardFlight.throwAside(
                picture, from: pulled, direction: step > 0 ? -1 : 1, over: panel, theme: themeStore.theme
            )
        }
    }

    private func shelfDidSwitch(keepsShelfUp: Bool) {
        openingAnotherShelf = false
        if keepsShelfUp { hostView.interaction.restOnMain() }
        smartPerch.loadExistingState()
        refreshArrivals()
        if keepsShelfUp, !panel.isVisible {
            toggleShelf(near: NSEvent.mouseLocation, reason: "menu bar")
        }
        if store.items.isEmpty, !panel.isVisible {
            shelvedStrip = nil
        }
        if savedShelves.isLeavingEmptied, panel.isVisible {
            pile.holdPointer(at: panel.frame, catchesScrolls: false)
        }
        // The last measurement belongs to the other shelf's rows.
        measuredContentHeight = nil
        guard panel.isVisible, let frame = fitFrame() else {
            hostView.setTopStrip(desiredTopStrip)
            return
        }
        // Coming home, the name folds away as the card finds its new size.
        beginTopStripTransition(toHeight: frame.height, bottom: nil)
        resizeToFitVisible()
    }

    // MARK: Menu bar icon and shortcut

    /// Show the shelf and keep it out (see `menuBarPinned`). Choosing it again hides the
    /// shelf. One with no edge to come out of appears near `point`.
    private func toggleShelf(near point: NSPoint, reason: String) {
        if panel.isVisible {
            putShelfAway()
            return
        }
        guard usesEdgeDock, resolvedPreferredStrip() != nil else {
            summonAtCursor(NSPoint(x: point.x - 60, y: point.y - 8))
            return
        }
        markRevealUsed()
        revealIfNeeded(reason: reason)
        guard panel.isVisible else { return }
        menuBarPinned = true
        menuBarPinReceivedItem = false
    }

    /// Triple-click, or the menu bar icon's Hide Shelf. A docked shelf holding things
    /// tucks into its edge exactly as holding the pointer there would, tab and all, so
    /// pushing into the edge brings it back; an empty one just goes.
    /// `popping`: a triple-click pops the card in place instead of sliding it away.
    private func putShelfAway(popping: Bool = false) {
        menuBarPinned = false
        dismissedUnderPointer = true
        guard panel.isVisible else { return }
        if revealMode == .edge, !store.items.isEmpty, shelvesOnEdgeTouch,
           let strip = edgeStrips.first(where: {
               $0.edge == shownEdge && $0.pinnedScreen == shownScreen
           }) {
            cancelEdgeShelving()
            cancelOpen()
            cancelRetract()
            stopRetractWatcher()
            shelvedStrip = strip
            hostView.resetInteraction()
            windowController.hide(animated: true, slidingToEdge: !popping, popping: popping)
            return
        }
        if revealMode == .free {
            // A card that was moved off its edge still holds things, so it tucks into the
            // nearest edge and leaves the tab there, as a docked one would.
            let tuckTarget = !store.items.isEmpty && shelvesOnEdgeTouch
                ? nearestStrip(to: NSPoint(x: panel.frame.midX, y: panel.frame.midY))
                : nil
            dismissFreeShelf(popping: popping)
            if let tuckTarget {
                shownEdge = tuckTarget.edge
                shownScreen = Self.liveScreen(tuckTarget.pinnedScreen)
                shelvedStrip = tuckTarget
            }
        } else {
            hideShelf(animated: true, popping: popping, reason: "put away")
        }
    }

    private func menuBarPinRoundTripCompleted() -> Bool {
        guard menuBarPinned, menuBarPinReceivedItem else { return false }
        menuBarPinned = false
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.putShelfAway()
        }
        return true
    }

    private func offerMoveShelfReminder() {
        let now = ProcessInfo.processInfo.systemUptime
        let context = MoveShelfReminderPolicy.Context(
            usesControlToMove: !themeStore.showsGrabHandle,
            canMoveShelf: hostView.canBeginShelfDrag?() == true,
            shelfMoves: UserDefaults.standard.integer(forKey: PerchSettings.shelfMoveCount),
            lastShown: moveShelfReminderShownAt,
            now: now
        )
        guard MoveShelfReminderPolicy.shouldShow(context) else { return }
        moveShelfReminderShownAt = now
        moveShelfReminder.show(
            beside: panel.frame,
            edge: revealMode == .free ? nil : shownEdge,
            screen: panel.screen
        )
    }

    private func hideShelf(animated: Bool, popping: Bool = false, reason: String? = nil) {
        cancelEdgeTransfer(resetWallExit: true)
        cancelRetract()
        stopRetractWatcher()
        hostView.resetInteraction()
        windowController.hide(animated: animated, popping: popping, reason: reason)
    }

    /// Wait for every asynchronous part of a stored item before recording it. This
    /// prevents the log from observing promise placeholders, half-copied files, or a
    /// fallback copy that is about to fail and remove its shelf row.
    private func finalizeDrop(
        _ result: PasteboardSnapshotResult,
        initialCount: Int,
        recordingContext: DropRecordingContext
    ) {
        let hasPromises = !result.pendingPromises.isEmpty
        let hasCopies = !result.pendingCopies.isEmpty
        let payloadKind: DropPayloadKind

        if hasPromises && (hasCopies || !result.item.backingFileURLs().isEmpty) {
            payloadKind = .mixed
        } else if hasPromises {
            payloadKind = .filePromise
        } else if result.item.backingFileURLs().isEmpty {
            payloadKind = .clipping
        } else {
            payloadKind = .file
        }

        let finishAfterCopies: @MainActor (Bool) -> Void = { [weak self] copiesSucceeded in
            guard let self, copiesSucceeded else { return }

            if hasPromises {
                self.materializePendingPromises(
                    for: result.item,
                    receivers: result.pendingPromises,
                    initialCount: initialCount,
                    recordingContext: recordingContext,
                    payloadKind: payloadKind
                )
            } else {
                self.recordSmartDrop(
                    result.item,
                    context: recordingContext,
                    payloadKind: payloadKind
                )
            }
        }

        if hasCopies {
            performDeferredCopies(
                result.pendingCopies,
                for: result.item,
                completion: finishAfterCopies
            )
        } else {
            finishAfterCopies(true)
        }
    }

    private func performDeferredCopies(
        _ copies: [(source: URL, destination: URL)],
        for item: StoredItem,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        pendingDeliveries += 1
        Task.detached(priority: .userInitiated) { [weak self] in
            var failed = false
            for copy in copies {
                do {
                    try FileManager.default.copyItem(at: copy.source, to: copy.destination)
                } catch {
                    NSLog("Perch deferred copy failed for \(copy.source.path): \(error)")
                    failed = true
                }
            }
            let copiesSucceeded = !failed
            guard let self else { return }
            await MainActor.run {
                if !copiesSucceeded {
                    self.store.remove(item)
                }
                completion(copiesSucceeded)
                self.pendingDeliveries -= 1
            }
        }
    }

    private func materializePendingPromises(
        for item: StoredItem,
        receivers: [NSFilePromiseReceiver],
        initialCount: Int,
        recordingContext: DropRecordingContext,
        payloadKind: DropPayloadKind
    ) {
        let filesDir = item.directoryURL.appendingPathComponent("files", isDirectory: true)
        let reconciliation = PromiseMaterializationReconciler()
        pendingDeliveries += 1

        promiseMaterializer.materialize(
            receivers,
            into: filesDir,
            lateDelivery: { [weak self] fileURL in
                Task { @MainActor [weak self] in
                    guard let self,
                          let reconciledURL = reconciliation.reconcileLate(fileURL)
                    else { return }
                    self.appendLateMaterializedFile(
                        reconciledURL,
                        to: item,
                        droppedAt: recordingContext.occurredAt
                    )
                }
            }
        ) { [weak self] materializedURLs in
            Task { @MainActor [weak self] in
                let reconciledURLs = reconciliation.reconcileInitial(materializedURLs)
                guard let self else { return }
                defer { self.pendingDeliveries -= 1 }

                let beforeInsertMainThread = pthread_main_np() == 1
                do {
                    let finalItem = try self.itemByAppendingMaterializedFiles(
                        reconciledURLs,
                        to: item
                    )
                    self.beginDropLayoutMutation()
                    defer { self.endDropLayoutMutation() }
                    self.arrivals.excludeRecentlyMatchingCopies(
                        of: reconciledURLs,
                        droppedAt: recordingContext.occurredAt
                    )
                    self.registerScreenshotPresentationIfNeeded(for: finalItem)
                    self.store.insert(finalItem, at: nil)

                    let repTypes = finalItem.metadata.representations.map(\.typeIdentifier).joined(separator: ",")
                    let backingFiles = finalItem.backingFileURLs().map(\.lastPathComponent).joined(separator: ",")
                    NSLog(
                        "Perch promise materialization stored item \(finalItem.id.uuidString); count \(initialCount)->\(self.store.items.count); reps [\(repTypes)]; files [\(backingFiles)]; mainThread \(beforeInsertMainThread)"
                    )
                    self.recordSmartDrop(
                        finalItem,
                        context: recordingContext,
                        payloadKind: payloadKind
                    )
                } catch {
                    NSLog("Perch promise materialization failed for item \(item.id.uuidString): \(error)")
                    try? FileManager.default.removeItem(at: item.directoryURL)
                }
            }
        }
    }

    /// Append a promise that arrived after the timeout-created row was inserted. If
    /// the user has already removed or vended the row, delete only the untracked late
    /// file so it cannot become an orphan in the retained item directory.
    private func appendLateMaterializedFile(
        _ fileURL: URL,
        to item: StoredItem,
        droppedAt: Date
    ) {
        let itemID = item.id
        guard let currentItem = store.items.first(where: { $0.id == itemID })
            ?? store.itemOnClosedShelf(item) else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        guard !currentItem.metadata.backingFileNames.contains(fileURL.lastPathComponent)
        else { return }

        do {
            let updatedItem = try itemByAppendingMaterializedFiles(
                [fileURL],
                to: currentItem
            )
            // Not on the open shelf: its metadata on the other one is already updated.
            store.replace(updatedItem)
            arrivals.excludeRecentlyMatchingCopies(
                of: [fileURL],
                droppedAt: droppedAt
            )
            registerScreenshotPresentationIfNeeded(for: updatedItem)
            NSLog(
                "Perch appended late promise delivery \(fileURL.lastPathComponent) to item \(itemID.uuidString)"
            )
        } catch {
            NSLog(
                "Perch could not append late promise delivery \(fileURL.path): \(error)"
            )
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func itemByAppendingMaterializedFiles(
        _ materializedURLs: [URL],
        to item: StoredItem
    ) throws -> StoredItem {
        var metadata = item.metadata
        var knownFileNames = Set(metadata.backingFileNames)
        let newFileNames = materializedURLs.compactMap { url -> String? in
            let fileName = url.lastPathComponent
            guard !fileName.isEmpty, knownFileNames.insert(fileName).inserted else {
                return nil
            }
            return fileName
        }

        metadata.backingFileNames.append(contentsOf: newFileNames)
        if metadata.backingFileNames.count == newFileNames.count,
           let firstFileName = newFileNames.first {
            metadata.title = firstFileName
        }

        let metaURL = item.directoryURL.appendingPathComponent("meta.json", isDirectory: false)
        try JSONEncoder().encode(metadata).write(to: metaURL, options: .atomic)

        return StoredItem(metadata: metadata, directoryURL: item.directoryURL)
    }

    private func recordSmartDrop(
        _ item: StoredItem,
        context: DropRecordingContext,
        payloadKind: DropPayloadKind,
        screenshotCaptureContexts: [ScreenshotCaptureContext?]? = nil,
        prefetchedOCRResults: [ScreenshotOCRResult?]? = nil
    ) {
        smartPerch.recordDrop(
            item,
            context: context,
            payloadKind: payloadKind,
            screenshotCaptureContexts: screenshotCaptureContexts,
            prefetchedOCRResults: prefetchedOCRResults
        )
    }

    @discardableResult
    private func registerScreenshotPresentationIfNeeded(
        for item: StoredItem
    ) -> Bool {
        smartPerch.registerScreenshotPresentationIfNeeded(for: item)
    }
}
