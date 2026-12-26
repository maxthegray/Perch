import AppKit
import Combine
import SmartPerchCore
import SwiftUI

private final class ShelfTransformActionBox: NSObject {
    let action: ShelfTransformAction

    init(_ action: ShelfTransformAction) {
        self.action = action
    }
}

/// AppKit host (`NSView`) for the SwiftUI shelf content, hosting `ShelfContentView`
/// via `NSHostingView`. This is the **primary** path (Decision M) for both:
///  - row drag-initiation (`mouseDragged(_:)` → owns/retains an `ItemDragSource`), and
///  - interactive controls (delete / clear-all — T12),
/// because a `.nonactivatingPanel` that never becomes key does not reliably deliver
/// SwiftUI gestures/controls. SwiftUI gestures are off the critical path.
final class ShelfHostView: NSView, NSMenuDelegate, NSTextFieldDelegate {
    private let store: ItemStore
    private let themeStore: ThemeStore
    private let ledger: ProvenanceLedger
    private let arrivals: RecentArrivals
    private let smartNames: SmartNameStore
    private let routeSuggestions: RouteSuggestionStore
    let interaction = RowInteractionState()
    private let thumbnails = ThumbnailStore()
    private let quickLook = ShelfQuickLook()
    private let sharing = ShelfSharing()
    private let hostingView: NSHostingView<ShelfContentView>
    /// Retains the active drag source for the lifetime of an in-flight drag.
    private var activeDragSource: ItemDragSource?
    private var activeCloneSource: ArrivalCloneDragSource?
    /// Retained beyond AppKit's drag-ended callback while late file promises resolve.
    /// More than one may be pending if the user starts another vend during the grace
    /// period for the previous drag.
    private var routeCoordinators: [UUID: RouteDragSessionCoordinator] = [:]
    /// Whether drags should be watched to learn where items go. Set by the controller
    /// from the Smart Perch master switch. With it off no coordinator is created, so a
    /// vend costs no window lookup and starts no grace timer — the observation itself is
    /// what the switch turns off, not just the display of what was observed.
    var routeLearningActive = false
    /// The row a context-menu action applies to (the row under the right-click).
    private var menuTargetItem: StoredItem?
    /// The temporary arrival row under the right-click, acted on without touching
    /// unrelated files in the watched folder.
    private var menuTargetArrival: ArrivalGhost?
    /// Stable operand order for the transform submenu while AppKit tracks it.
    private var menuTransformItems: [StoredItem] = []
    /// Where the context menu was opened, as a share-sheet anchor when no row frame fits.
    private var menuPoint: NSPoint = .zero
    /// True while the right-click context menu (or one of its submenus) is open. The
    /// controller checks this so an empty shelf doesn't retract out from under the menu
    /// when the pointer moves into a submenu outside the card.
    private(set) var isContextMenuOpen = false
    /// The inline rename field over a row's title, while it is open.
    private var renameField: NSTextField?
    private var commitRename: ((String) -> Void)?
    /// Perch is a background app; it takes focus only for typing and hands it back.
    private var appActiveBeforeRename: NSRunningApplication?
    private var renameResignObserver: NSObjectProtocol?
    /// Called with the row and the field's text when a rename is committed.
    var onRenameItem: ((StoredItem, String) -> Void)?
    var onRenameShelf: ((String) -> Void)?
    var onCopyItems: (([StoredItem]) -> Void)?

    /// A context menu or a rename in progress keeps the shelf out.
    var holdsShelfOpen: Bool { isContextMenuOpen || renameField != nil }
    /// Set on mouse-down over a row's delete button; suppresses drag and, if the mouse
    /// is released still over the button, deletes the item.
    private var pendingDeleteItem: StoredItem?
    /// The same arrangement for the file-it button: a press arms it, a release still
    /// over it files the item at its learned route.
    private var pendingRouteActionItem: StoredItem?
    /// Set on mouse-down over a recent-arrival ghost row. A click adopts it in place;
    /// crossing the drag threshold adopts it and immediately begins a normal vend.
    private var pendingArrival: ArrivalGhost?
    /// The row pressed at mouse-down — a pending drag that becomes either an in-shelf
    /// reorder (pointer stays inside) or a vend-out (pointer leaves the shelf).
    private var dragItem: StoredItem?
    private var dragStartPoint: NSPoint = .zero
    /// Where the current press went down, to tell a click from a drag.
    private var pressPoint: NSPoint = .zero
    /// A normal press on an already-selected row keeps the batch intact until we know
    /// whether this is a drag. If it remains a click, mouse-up restores the usual
    /// normal-click behavior by collapsing the selection to that row.
    private var preservesSelectionForDrag = false
    /// Command-click is resolved on mouse-up so the same press can still become a
    /// reorder or vend after crossing the drag threshold.
    private var pendingCommandSelectionItem: StoredItem?
    /// True once a reorder is underway (rows live-shuffle a preview order).
    private var reorderActive = false
    /// Item order captured at the start of a reorder, used to recompute the preview.
    private var reorderBaseOrder: [StoredItem] = []
    /// The selected block being moved, retained in shelf order by the reorder policy.
    private var reorderMovingItemIDs: Set<UUID> = []
    /// True once the gesture has handed off to a system drag (vend); local tracking stops.
    private var vendStarted = false
    /// True only after this view receives the left mouse-down for the current gesture.
    /// AppKit's context-menu tracking can consume that down while still forwarding later
    /// drag/up events after the menu closes; those orphaned events must not move the card.
    private var hasActiveLeftPress = false
    /// True while a shelf-move gesture is dragging the whole card (drag-to-pin).
    private var shelfDragActive = false
    /// Captured at mouse-down so only the interaction selected in Settings can move the
    /// shelf: its visible handle, or Control-drag anywhere on the card.
    private var shelfDragArmed = false
    /// A Control press armed as a shelf move. If it never becomes a drag it was a
    /// Control-click after all, and its context menu opens on mouse-up.
    private var deferredContextClick: NSEvent?
    /// Invalidates deferred mouse-exit checks. Resizing the panel rebuilds AppKit's
    /// tracking geometry and can emit a transient exit even though the cursor is still
    /// inside the window; accepting that exit immediately reverses the resize and can
    /// make the grabber oscillate indefinitely at a window boundary.
    private var hoverExitGeneration = 0
    /// Screen-coord anchor of the shelf-move press and the window's origin at drag
    /// start, so the card follows the cursor 1:1 in screen space.
    private var shelfDragScreenStart: NSPoint = .zero
    private var shelfDragWindowOrigin: NSPoint = .zero
    /// True while the shelf is free-floating (cursor-summoned or dragged off its edge).
    private var isFreeMode = false
    /// The SwiftUI content's last measured natural height, mirrored here to derive the
    /// centering offset when the card is floored taller than its content.
    private var measuredContentHeight: CGFloat = 0

    // The behavior flags are written by the Settings window (@AppStorage) and read live
    // from UserDefaults, so a change applies on the next gesture. Their keys live in
    // `PerchSettings`; the ones the controller reads are no longer declared here.

    private var vendCopies: Bool {
        UserDefaults.standard.bool(forKey: PerchSettings.vendCopies)
    }

    /// Called with the SwiftUI content's measured natural height so the controller can
    /// size the window to fit.
    var onContentHeight: ((CGFloat) -> Void)?

    /// Recent-arrival actions are performed by the controller because they mutate both
    /// the holding directory and the Smart Perch interaction log.
    /// The Bool is `copying`: Option held, so the original stays where it is.
    var onAdoptArrival: ((ArrivalOffer, ArrivalSession, Bool) -> StoredItem?)?
    var onAdoptArrivalSession: ((ArrivalSession, Bool) -> [StoredItem])?
    var onExpandArrivalSession: ((ArrivalSession) -> Void)?
    var onDismissArrival: ((ArrivalGhost) -> Void)?

    /// Canonical successful routes are handed to the controller, which owns the
    /// existing recorder actor and its off-main SQLite queue.
    var onRecordSuccessfulRoutes: (([ItemRouteEvent]) -> Void)?

    /// Accepting a learned route moves files and appends to the event log, so the
    /// controller performs it for the same reason.
    var onFileItemAtSuggestedRoute: ((StoredItem) -> Void)?

    /// User-invoked transforms are coordinated outside the view so their file work and
    /// cancellation never run in AppKit's mouse or menu event path.
    var onPerformTransform: ((ShelfTransformAction, [StoredItem], ShelfTransformOutputMode) -> Void)?

    /// Fires when the user acts on the card — a press the card claimed, or a right-click
    /// that opens its menu. The controller stops treating a hover reveal as provisional
    /// once this arrives: the shelf has been reached for, not just brushed open.
    var onCardInteraction: (() -> Void)?

    /// Fires when a vend drag begins (`true`) and when it ends (`false`). A drag started
    /// inside Perch is not visible in the global event monitor the way another app's drag
    /// is, and the controller needs to know: while a session is live the edge docks have
    /// to take real events so the item can be carried back to one.
    var onVendSessionChange: ((Bool) -> Void)?

    /// Builds the Shelves submenu, or nil when saved shelves are off.
    var makeShelvesMenuItem: (() -> NSMenuItem?)?
    /// Builds the menu under the shelf's name.
    var makeShelfSwitcherMenu: (() -> NSMenu?)?
    /// The shelf's name was double-clicked.
    var onRenameShelfRequested: (() -> Void)?
    lazy var presentMenu: (NSMenu, NSPoint) -> Void = { [unowned self] menu, point in
        menu.popUp(positioning: nil, at: point, in: self)
    }

    /// Called when the user picks "Settings"; the controller opens the window.
    var onShowSettings: (() -> Void)?
    var onShowShortcuts: (() -> Void)?
    var onShowTroubleshooting: (() -> Void)?
    var onShowWelcome: (() -> Void)?
    var onReportProblem: (() -> Void)?
    /// Triple-click anywhere on the card: put the shelf away.
    var onTripleClick: (() -> Void)?
    /// The first and second clicks of what may become a triple-click.
    var onFirstClick: (() -> Void)?
    var onSecondClick: (() -> Void)?
    /// An item was dragged out and landed somewhere outside Perch. Returns whether the
    /// shelf is about to hide in response.
    var onVendLanded: (() -> Bool)?

    /// Called when an empty cursor-summoned tile is tapped — there are no items to remove,
    /// so a plain click dismisses the whole tile.
    var onDismissEmptyFree: (() -> Void)?

    /// Called when the user picks "Close Shelf" on a free-floating shelf; the controller
    /// dismisses it without removing any stored items.
    var onCloseFreeShelf: (() -> Void)?

    /// Called just before a delete or successful vend empties the shelf. Returns whether
    /// the controller started hiding the card; when true, model removal waits until the
    /// last row has ridden the fade-out so the empty tile never flashes on screen.
    var onWillRemoveLastItem: (() -> Bool)?

    /// A promised vend can fail after the shelf began hiding but before retirement.
    /// Re-present any rows that consequently remain in the store.
    var onVendPrehideNeedsRecovery: (() -> Void)?

    /// The shelf hid for its last items to go back, but a file could not be returned.
    var onReturnFailedAfterHide: (() -> Void)?

    /// Gate + hooks for whole-card drags (the grab handle or Control-drag; from an
    /// edge they tear the docked card off). The controller answers whether a card drag
    /// may start, captures the docked frame when one begins, and decides pin vs.
    /// snap-back when it ends.
    var canBeginShelfDrag: (() -> Bool)?
    var onShelfDragBegan: (() -> Void)?
    var onShelfDragMoved: (() -> Void)?
    var onShelfDragEnded: (() -> Void)?

    /// Fires after the desired hover state flips. The controller grows/shrinks the
    /// panel while streaming its real height back as `grabberRevealProgress`.
    var onCardHoverChanged: ((Bool) -> Void)?
    /// The pointer has rested on the shelf for a while without pressing anything.
    var onHoverRest: (() -> Void)?
    /// That rest ended: the pointer left, pressed, or reached for ⌃.
    var onHoverRestEnded: (() -> Void)?

    /// Fires after AppKit dismisses the context menu. Menu tracking can swallow the
    /// ordinary enter/exit/up sequence, so the controller must reconcile against the
    /// real cursor rather than trusting the pre-menu interaction flags.
    var onContextMenuClosed: (() -> Void)?

    var isCardHovered: Bool { interaction.isCardHovered }
    var grabberRevealProgress: CGFloat { interaction.grabberRevealProgress }

    func setGrabberRevealProgress(_ progress: CGFloat) {
        let clamped = min(max(progress, 0), 1)
        guard abs(interaction.grabberRevealProgress - clamped) > 0.0001 else { return }
        interaction.grabberRevealProgress = clamped
        keepShelfRenameFieldInPlace()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        keepShelfRenameFieldInPlace()
    }

    init(
        store: ItemStore,
        themeStore: ThemeStore,
        ledger: ProvenanceLedger,
        arrivals: RecentArrivals,
        smartNames: SmartNameStore,
        routeSuggestions: RouteSuggestionStore
    ) {
        self.store = store
        self.themeStore = themeStore
        self.ledger = ledger
        self.arrivals = arrivals
        self.smartNames = smartNames
        self.routeSuggestions = routeSuggestions
        hostingView = NSHostingView(
            rootView: ShelfContentView(
                store: store,
                themeStore: themeStore,
                interaction: interaction,
                thumbnails: thumbnails,
                arrivals: arrivals,
                smartNames: smartNames,
                routeSuggestions: routeSuggestions
            )
        )
        super.init(frame: .zero)

        // The window is sized by the controller (from the measured content height), so
        // the hosting view must never impose its own size. Left at the default, its
        // min/intrinsic size constraints fight the manual setFrame — a drop landing
        // mid-drag resolves that fight by growing the *content view* past the window
        // (one row too tall, bottom-anchored), which shears the whole card upward.
        hostingView.sizingOptions = []

        // Pin the SwiftUI host to fill us exactly (no autoresizing-from-zero drift).
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        // Rebuild the root view with a height callback now that `self` exists.
        hostingView.rootView = makeRootView()
    }

    private func makeRootView() -> ShelfContentView {
        ShelfContentView(
            store: store,
            themeStore: themeStore,
            interaction: interaction,
            thumbnails: thumbnails,
            arrivals: arrivals,
            smartNames: smartNames,
            routeSuggestions: routeSuggestions,
            onContentHeight: { [weak self] height in
                self?.measuredContentHeight = height
                self?.onContentHeight?(height)
            }
        )
    }

    /// Toggle free-floating behavior (click-to-dismiss when empty and "Close Shelf" in
    /// the context menu). Mirrored into the interaction state so SwiftUI can apply the
    /// free card's drag and lock rules.
    func setFreeMode(_ free: Bool) {
        isFreeMode = free
        interaction.isFreeFloating = free
    }

    /// The controller owns the lock; this mirrors it into the interaction state so the
    /// bar hides while locked and the hit-testing (`hasGrabber`) agrees.
    func setLockedInPlace(_ locked: Bool) {
        interaction.isLockedInPlace = locked
    }

    /// Called when the user toggles "Lock Position" on a free-floating shelf.
    var onToggleLock: (() -> Void)?

    required init?(coder: NSCoder) {
        return nil
    }

    override var isFlipped: Bool { true }

    /// Claim only the points that actually do something. This used to be an unconditional
    /// `bounds.contains`, which made the side margins around the row lane and the empty
    /// space of a card floored taller than its contents exactly as opaque to the mouse as
    /// a row — `mouseDown` then consumed presses that had nothing to act on.
    ///
    /// Note the scope of this: an event the card declines is dropped, not handed to the app
    /// underneath. Only `ignoresMouseEvents` gives a window back to what is behind it (see
    /// `ShelfMouseEventPolicy`); declining here keeps the card from acting on presses that
    /// were not aimed at it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` arrives in the superview's (unflipped) coordinates and this view is
        // flipped, so every row measurement has to run on the converted point.
        let local = superview.map { convert(point, from: $0) } ?? point
        if let renameField, renameField.frame.contains(local) {
            return renameField.hitTest(local) ?? renameField
        }
        return ShelfHitTestPolicy.claimsEvent(hitTestTargets(at: local)) ? self : nil
    }

    /// What sits under `point` (view coords), gathered for `ShelfHitTestPolicy`.
    private func hitTestTargets(at point: NSPoint) -> ShelfHitTestPolicy.Targets {
        var targets = ShelfHitTestPolicy.Targets()
        targets.isInsideCard = bounds.contains(point)
        guard targets.isInsideCard else { return targets }

        // Which event is being routed decides some of this: a right-click opens the menu
        // anywhere, and Control-drag moves the card from anywhere.
        let event = NSApp.currentEvent
        targets.isContextClick = event.map(Self.isContextClick) ?? false
        targets.isScrollEvent = event?.type == .scrollWheel
        targets.shelfDragModifierHeld = !themeStore.showsGrabHandle
            && event?.modifierFlags.contains(Self.shelfDragModifier) == true

        targets.isOverGrabHandle = grabberZoneContains(point)
        targets.isOverShelfTitle = shelfTitleRect?.contains(point) == true
        targets.isOverRow = rowIndex(at: point) != nil
        targets.isOverGhostRow = arrivalIndex(at: point) != nil
        targets.isOverTrailingButton = trailingButtonContains(point)
        targets.dismissesEmptyFreeShelf = isFreeMode && store.items.isEmpty
        targets.hasActiveSelection = !interaction.selectedItemIDs.isEmpty
        targets.isRenaming = renameField != nil
        targets.gestureInFlight = hasActiveLeftPress || shelfDragActive || reorderActive
        return targets
    }

    private func isBackground(_ point: NSPoint) -> Bool {
        rowIndex(at: point) == nil && arrivalIndex(at: point) == nil
            && !grabberZoneContains(point) && !trailingButtonContains(point)
    }

    /// Whether any row's trailing button (✕ / return arrow, file-it) covers `point`. Their
    /// hit rects are deliberately enlarged past the glyph and can reach slightly outside
    /// the row itself, so they are checked in their own right.
    private func trailingButtonContains(_ point: NSPoint) -> Bool {
        guard !usesStackedRows, themeStore.theme.showsDeleteButton, themeStore.showsLabels
        else { return false }
        return visibleRows.indices.contains {
            item(atRow: $0) != nil
                && (deleteHitRect(forRow: $0).contains(point)
                    || routeActionHitRect(forRow: $0).contains(point))
        }
    }

    /// Option is left to copy items as they're dragged out, as in Finder.
    private static let shelfDragModifier: NSEvent.ModifierFlags = .control

    /// A press that must open the context menu rather than act on a row.
    private static func isContextClick(_ event: NSEvent) -> Bool {
        switch event.type {
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
            return true
        case .leftMouseDown, .leftMouseUp:
            return event.modifierFlags.contains(.control)
        default:
            return false
        }
    }

    /// Guards against the scroll view bouncing an unconsumed event back up the responder
    /// chain into this override (which would recurse forever).
    private var forwardingScroll = false

    /// `hitTest` intercepts all events, so hand scrolls to the hosted SwiftUI content —
    /// otherwise the overflow ScrollView (list taller than the screen) can never scroll.
    /// Only when the content actually overflows: scrolling a fitting list would just
    /// rubber-band and can leave a stuck offset.
    override func scrollWheel(with event: NSEvent) {
        finishRename(commit: true)
        guard !forwardingScroll,
              let scrollView = enclosedScrollView(),
              let document = scrollView.documentView,
              document.frame.height > scrollView.contentView.bounds.height + 0.5
        else { return }
        forwardingScroll = true
        scrollView.scrollWheel(with: event)
        forwardingScroll = false
    }

    /// Reset a stuck scroll offset. The ScrollView is purely an overflow safety net; in
    /// the normal case the window hugs the content and there is nothing to scroll. But a
    /// drop landing mid-drag runs in the drag's event-tracking runloop mode, where the
    /// window resize is deferred — for a beat the grown content overflows the old
    /// viewport, the clip view anchors to the bottom, and the leftover offset never
    /// re-clamps once the window catches up. The result: rows shifted up out the top of
    /// the card and a blank band at the bottom. Whenever the content fits, force the
    /// offset back to the top.
    func clampScrollToTopIfContentFits() {
        guard let scrollView = enclosedScrollView(),
              let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        guard document.frame.height <= clip.bounds.height + 0.5,
              abs(clip.bounds.origin.y) > 0.5 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: 0))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - Hover tracking (drives the SwiftUI hover highlight + delete button)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseEntered(with event: NSEvent) {
        hoverExitGeneration += 1
        setCardHovered(true)
    }

    override func mouseMoved(with event: NSEvent) {
        // Also asserted here: when the card slides open under a stationary pointer the
        // entered event can be missed, but the first twitch lands a mouseMoved.
        hoverExitGeneration += 1
        setCardHovered(true)
        let point = convert(event.locationInWindow, from: nil)
        interaction.hoveredItemID = item(at: point)?.id
        interaction.hoveredArrivalID = arrivalIndex(at: point).map { ghostRows[$0].id }
        setShelfTitleHovered(shelfTitleRect?.contains(point) == true)
        updateGrabberHover(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        hoverExitGeneration += 1
        let generation = hoverExitGeneration

        // A live panel resize can briefly invalidate/rebuild the tracking area and
        // synthesize an exit. Re-check on the next main-loop turn, after the window and
        // tracking geometry agree, before collapsing the grabber lane.
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.hoverExitGeneration == generation,
                  !self.shelfDragActive,
                  !self.cursorIsInsideWindow
            else { return }

            self.interaction.hoveredItemID = nil
            self.interaction.hoveredArrivalID = nil
            self.setShelfTitleHovered(false)
            self.setCardHovered(false)
            if self.interaction.isGrabberHovered {
                self.interaction.isGrabberHovered = false
                NSCursor.arrow.set()
            }
        }
    }

    /// Screen-space containment is stable while the content view's tracking area is
    /// being regenerated during an animated window resize.
    private var cursorIsInsideWindow: Bool {
        guard let window else { return false }
        return window.frame.contains(NSEvent.mouseLocation)
    }

    /// Update the card-hover flag. The reserved handle lane is geometry-stable; this
    /// state now drives only the capsule's visual reveal.
    private func setCardHovered(_ hovered: Bool) {
        guard interaction.isCardHovered != hovered else { return }
        interaction.isCardHovered = hovered
        onCardHoverChanged?(hovered)
        if hovered { beginHoverRest() } else { endHoverRest() }
        startModifierHintWatch()
        if !hovered, interaction.modifierHint == .moveShelf || interaction.modifierHint == .copyOut {
            NSCursor.arrow.set()
        }
    }

    // MARK: Put-away tip

    private var visibilityObserver: NSObjectProtocol?
    private var putAwayTipTask: Task<Void, Never>?
    private var itemsObserver: AnyCancellable?

    /// An empty shelf that has been out for a few seconds says how to put it away.
    private func observeShelfVisibility() {
        if let visibilityObserver {
            NotificationCenter.default.removeObserver(visibilityObserver)
        }
        visibilityObserver = nil
        guard let window else { return }
        itemsObserver = store.$items
            .map(\.isEmpty)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.shelfVisibilityChanged() }
            }
        visibilityObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shelfVisibilityChanged() }
        }
    }

    private func shelfVisibilityChanged() {
        guard let window, window.occlusionState.contains(.visible), store.items.isEmpty else {
            putAwayTipTask?.cancel()
            putAwayTipTask = nil
            setPutAwayTipShown(false)
            putAwayClickReset?.cancel()
            interaction.putAwayClicks = 0
            interaction.putAwayCounterVisible = false
            return
        }
        guard putAwayTipTask == nil, !interaction.showsPutAwayTip else { return }
        putAwayTipTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            self.putAwayTipTask = nil
            guard self.tripleClickHides, self.store.items.isEmpty,
                  !self.interaction.isDropTarget, !self.vendStarted,
                  self.window?.occlusionState.contains(.visible) == true
            else { return }
            self.setPutAwayTipShown(true)
        }
    }

    private var putAwayClickReset: Task<Void, Never>?

    /// The first and second clicks of a triple-click. On an empty shelf the hint counts
    /// them down; on a full one a click is usually just a click, so only the card bounces.
    private func countPutAwayClick(_ count: Int) {
        count == 1 ? onFirstClick?() : onSecondClick?()
        guard store.items.isEmpty else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.7)) {
            interaction.putAwayCounterVisible = true
            interaction.putAwayClicks = count
        }
        // macOS forgets the click count after the double-click interval, so the dots
        // empty then too: a slow next click starts over at one, and the hint shows it.
        putAwayClickReset?.cancel()
        putAwayClickReset = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
            guard let self, !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                self.interaction.putAwayClicks = 0
            }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self.interaction.putAwayCounterVisible = false
            }
        }
    }

    private func setPutAwayTipShown(_ shown: Bool) {
        guard interaction.showsPutAwayTip != shown else { return }
        withAnimation(.easeOut(duration: shown ? 0.25 : 0.15)) {
            interaction.showsPutAwayTip = shown
        }
    }

    // MARK: Hover rest

    private var hoverRest: Task<Void, Never>?

    private func beginHoverRest() {
        hoverRest?.cancel()
        hoverRest = Task { @MainActor [weak self] in
            try? await Task.sleep(for: MoveShelfReminderPolicy.hoverDelay)
            guard let self, !Task.isCancelled,
                  self.interaction.isCardHovered, !self.isContextMenuOpen,
                  !self.hasActiveLeftPress, !self.shelfDragActive,
                  !self.vendStarted, !self.reorderActive,
                  NSEvent.pressedMouseButtons == 0
            else { return }
            self.onHoverRest?()
        }
    }

    private func endHoverRest() {
        hoverRest?.cancel()
        hoverRest = nil
        onHoverRestEnded?()
    }

    // MARK: Modifier hints

    private var modifierHintWatch: Task<Void, Never>?
    private var modifierHintDebouncer = ModifierHintDebouncer()

    /// The panel is never key, so it receives no flagsChanged events; poll the modifier
    /// state while the shelf is on screen (key monitoring would need Accessibility).
    func startModifierHintWatch() {
        guard modifierHintWatch == nil else { return }
        modifierHintWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let visible = self?.pollModifierHint() else { return }
                try? await Task.sleep(for: .milliseconds(visible ? 40 : 250))
            }
        }
    }

    /// One poll; returns whether the shelf is on screen.
    private func pollModifierHint() -> Bool {
        let visible = window?.isVisible == true
        if visible {
            refreshModifierHint()
        } else if interaction.modifierHint != .none {
            modifierHintDebouncer = ModifierHintDebouncer()
            interaction.modifierHint = .none
        }
        return visible
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeShelfVisibility()
        if window == nil {
            modifierHintWatch?.cancel()
            modifierHintWatch = nil
        } else {
            startModifierHintWatch()
        }
    }

    private func refreshModifierHint() {
        var context = ModifierHintPolicy.Context()
        context.modifiers = NSEvent.modifierFlags
        context.isPointerOverItem = interaction.hoveredItemID != nil
        context.isInteracting = shelfDragActive || vendStarted || reorderActive
        context.showsGrabHandle = themeStore.showsGrabHandle
        context.canMoveShelf = !themeStore.showsGrabHandle && canBeginShelfDrag?() == true
        context.copiesByDefault = vendCopies
        context.hasSelectionAnchor = interaction.selectionAnchorItemID.map { anchor in
            store.items.contains { $0.id == anchor }
        } ?? false
        let hint = modifierHintDebouncer.update(
            ModifierHintPolicy.hint(for: context),
            now: ProcessInfo.processInfo.systemUptime
        )
        applyModifierHint(hint)
    }

    private func applyModifierHint(_ hint: ModifierHint) {
        guard interaction.modifierHint != hint else { return }
        let previous = interaction.modifierHint
        if hint == .moveShelf { endHoverRest() }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
            interaction.modifierHint = hint
        }
        guard interaction.isCardHovered else { return }
        switch hint {
        case .moveShelf:
            NSCursor.openHand.set()
        case .copyOut:
            NSCursor.dragCopy.set()
        case .none, .toggleSelection, .rangeSelection:
            if previous == .moveShelf || previous == .copyOut,
               !shelfDragActive, !interaction.isGrabberHovered {
                NSCursor.arrow.set()
            }
        }
    }

    /// Highlight the grab handle under the pointer and match the cursor to it: open
    /// hand over the handle, closed hand while a card drag is in flight.
    private func updateGrabberHover(at point: NSPoint) {
        let over = shelfDragActive || grabberZoneContains(point)
        if interaction.isGrabberHovered != over {
            interaction.isGrabberHovered = over
        }
        if shelfDragActive {
            NSCursor.closedHand.set()
        } else if over || interaction.modifierHint == .moveShelf {
            NSCursor.openHand.set()
        } else if interaction.modifierHint == .copyOut {
            NSCursor.dragCopy.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    // MARK: - Delete button + row drag

    override func mouseDown(with event: NSEvent) {
        let endsRename = renameField != nil
        finishRename(commit: true)
        let point = convert(event.locationInWindow, from: nil)
        pressPoint = point
        resetDragState()
        endHoverRest()
        cancelPendingShelfSwitcher()
        guard !isContextMenuOpen else { return }
        if shelfTitleRect?.contains(point) == true, !event.modifierFlags.contains(.control) {
            pressShelfTitle(at: point, clickCount: event.clickCount)
            return
        }
        if endsRename, !event.modifierFlags.contains(.control), isBackground(point) { return }
        if tripleClickHides {
            if event.clickCount >= 3 {
                handleTripleClick()
                return
            }
            if event.clickCount == 2 {
                countPutAwayClick(2)
            }
        } else if event.clickCount == 2, quickLookOnPress(at: point, event: event) {
            return
        }
        hasActiveLeftPress = true
        onCardInteraction?()

        // Shelf movement takes precedence over row/delete/arrival interactions only
        // when the selected gesture is used. In handle mode, ordinary row drags keep
        // vending or reordering items. In Control mode, the modifier deliberately
        // turns that same press into a whole-card move from anywhere on the shelf.
        let requestedShelfDrag = themeStore.showsGrabHandle
            ? grabberZoneContains(point)
            : event.modifierFlags.contains(Self.shelfDragModifier)
        if requestedShelfDrag, canBeginShelfDrag?() == true {
            shelfDragArmed = true
            if !themeStore.showsGrabHandle {
                deferredContextClick = event
            }
            dragStartPoint = point
            shelfDragScreenStart = NSEvent.mouseLocation
            return
        }

        if !usesStackedRows, themeStore.theme.showsDeleteButton, themeStore.showsLabels,
           let index = rowIndex(at: point),
           let rowItem = item(atRow: index) {
            if deleteHitRect(forRow: index).contains(point) {
                pendingDeleteItem = rowItem
                return
            }
            if routeActionHitRect(forRow: index).contains(point) {
                pendingRouteActionItem = rowItem
                return
            }
        }

        // A press on a ghost row arms either a click-to-adopt or drag-to-vend. It must
        // not fall through to the empty-tile dismissal or whole-card drag.
        if let ghostIndex = arrivalIndex(at: point) {
            pendingArrival = ghostRows[ghostIndex]
            dragStartPoint = point
            return
        }

        dragItem = item(at: point)
        if let item = dragItem {
            if event.modifierFlags.contains(.shift) {
                interaction.clickSelection(
                    item.id,
                    modifier: .shift,
                    orderedItemIDs: store.items.map(\.id)
                )
            } else if event.modifierFlags.contains(.command) {
                pendingCommandSelectionItem = item
            } else if interaction.selectedItemIDs.contains(item.id) {
                // Do not throw away a selected batch on the very press that is
                // meant to drag it. We can still clear it on mouse-up if no drag occurs.
                preservesSelectionForDrag = true
            } else {
                interaction.clickSelection(
                    item.id,
                    modifier: .plain,
                    orderedItemIDs: store.items.map(\.id)
                )
            }
        } else {
            interaction.clearSelection()
        }
        dragStartPoint = point
        shelfDragScreenStart = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        // Clicking outside an open NSMenu dismisses it, but AppKit can then forward the
        // remaining drag events without the initiating mouse-down. Starting a card drag
        // from that incomplete sequence reuses stale anchors and makes the shelf jump.
        guard hasActiveLeftPress else { return }

        if let ghost = pendingArrival {
            let point = convert(event.locationInWindow, from: nil)
            let moved = hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y)
            guard moved >= 4 else { return }
            pendingArrival = nil

            let copying = event.modifierFlags.contains(.option)
            if copying {
                startArrivalClone(ghost, event: event)
                return
            }
            let adoptedItems: [StoredItem]
            switch ghost {
            case let .offer(offer, session):
                adoptedItems = onAdoptArrival?(offer, session, copying).map { [$0] } ?? []
            case let .summary(session, _):
                adoptedItems = onAdoptArrivalSession?(session, copying) ?? []
            }
            guard let item = adoptedItems.first else {
                resetDragState()
                return
            }
            if adoptedItems.count > 1 {
                interaction.replaceSelection(
                    Set(adoptedItems.map(\.id)),
                    anchorItemID: adoptedItems.first?.id
                )
            }
            dragItem = item
            startVend(item, event: event)
            return
        }

        // A press that started on a trailing button must not turn into a drag.
        guard pendingDeleteItem == nil, pendingRouteActionItem == nil, !vendStarted else {
            return
        }
        if shelfDragArmed {
            trackShelfDrag()
            return
        }
        guard let item = dragItem else { return }
        let point = convert(event.locationInWindow, from: nil)

        if !reorderActive {
            let moved = hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y)
            guard moved >= 4 else { return }
            // Stay inside the shelf → reorder; leave it → vend out to another app.
            if bounds.contains(point) {
                beginReorder(item)
            } else {
                startVend(item, event: event)
                return
            }
        }

        if !bounds.contains(point) {
            cancelReorder()
            startVend(item, event: event)
            return
        }
        updateReorderPreview(of: item, at: point)
    }

    override func mouseUp(with event: NSEvent) {
        guard hasActiveLeftPress else { return }
        if tripleClickHides, event.clickCount == 1, !reorderActive, !vendStarted,
           !shelfDragActive, deferredContextClick == nil {
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - pressPoint.x, point.y - pressPoint.y) < 4 {
                countPutAwayClick(1)
            }
        }
        if event.clickCount == 2, let item = dragItem,
           !reorderActive, !vendStarted, !shelfDragArmed, pendingCommandSelectionItem == nil {
            let targets = actionItems(for: item).filter(quickLook.canPreview)
            if !targets.isEmpty {
                resetDragState()
                scheduleQuickLook(targets)
                return
            }
        }

        if let ghost = pendingArrival {
            pendingArrival = nil
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y) < 6,
               let index = arrivalIndex(at: point),
               ghostRows[index].id == ghost.id {
                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
                let copying = event.modifierFlags.contains(.option)
                switch ghost {
                case let .offer(offer, session):
                    _ = onAdoptArrival?(offer, session, copying)
                case let .summary(session, _):
                    _ = onAdoptArrivalSession?(session, copying)
                }
            }
            resetDragState()
            return
        }
        if let item = pendingDeleteItem {
            pendingDeleteItem = nil
            let point = convert(event.locationInWindow, from: nil)
            if let index = rowIndex(at: point),
               self.item(atRow: index)?.id == item.id,
               deleteHitRect(forRow: index).contains(point) {
                // The ✕ puts the file back where it came from (right-click ▸ Delete
                // removes it for good).
                removeWithBounce(actionItems(for: item), returnToOrigin: true)
            }
        } else if let item = pendingRouteActionItem {
            pendingRouteActionItem = nil
            let point = convert(event.locationInWindow, from: nil)
            if let index = rowIndex(at: point),
               self.item(atRow: index)?.id == item.id,
               routeActionHitRect(forRow: index).contains(point) {
                onFileItemAtSuggestedRoute?(item)
            }
        } else if reorderActive {
            commitReorder()
        } else if shelfDragActive {
            onShelfDragEnded?()
        } else if let press = deferredContextClick {
            let location = NSEvent.mouseLocation
            if hypot(location.x - shelfDragScreenStart.x, location.y - shelfDragScreenStart.y) < 4,
               let menu = contextMenu(for: press) {
                resetDragState()
                NSMenu.popUpContextMenu(menu, with: press, for: self)
                return
            }
        } else if let item = pendingCommandSelectionItem {
            interaction.clickSelection(
                item.id,
                modifier: .command,
                orderedItemIDs: store.items.map(\.id)
            )
        } else if isFreeMode, store.items.isEmpty, !shelfDragArmed {
            // A plain tap (no drag) on the empty tile body dismisses it — but not on
            // the grab handle, which is a drag affordance, not a close button.
            let point = convert(event.locationInWindow, from: nil)
            if hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y) < 6,
               !grabberZoneContains(point) {
                onDismissEmptyFree?()
            }
        }
        if preservesSelectionForDrag {
            let point = convert(event.locationInWindow, from: nil)
            let moved = hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y)
            if moved < 4, let dragItem {
                interaction.clickSelection(
                    dragItem.id,
                    modifier: .plain,
                    orderedItemIDs: store.items.map(\.id)
                )
            }
        }
        resetDragState()
        updateGrabberHover(at: convert(event.locationInWindow, from: nil))
    }

    private func showQuickLook(_ items: [StoredItem]) {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        quickLook.show(items) { [weak self] item in
            guard let self, let window = self.window, let frame = self.rowFrame(of: item) else { return nil }
            return window.convertToScreen(self.convert(frame, to: nil))
        }
    }

    /// The item's row in view coordinates, or nil where rows aren't laid out as a list.
    private func rowFrame(of item: StoredItem) -> NSRect? {
        guard !usesStackedRows,
              let index = visibleRows.firstIndex(where: {
                  if case let .item(row) = $0 { return row.id == item.id }
                  return false
              })
        else { return nil }
        return itemRowRect(forRow: index)
    }

    // MARK: Reorder / vend

    private func beginReorder(_ item: StoredItem) {
        reorderActive = true
        reorderBaseOrder = store.items
        let movingItemIDs = interaction.selectedItemIDs.contains(item.id)
            ? interaction.selectedItemIDs
            : [item.id]
        reorderMovingItemIDs = movingItemIDs
        interaction.draggingItemIDs = movingItemIDs
        interaction.previewOrder = store.items
    }

    /// Recompute the previewed order so `item` sits in the slot under the pointer.
    private func updateReorderPreview(of item: StoredItem, at point: NSPoint) {
        let count = reorderBaseOrder.count
        guard count > 1 else { return }
        let theme = themeStore.theme
        let pitch = usesStackedRows ? stackedRowPitch : theme.rowHeight + theme.rowSpacing
        guard pitch > 0.001 else { return }
        let raw = Int((point.y - contentTopOffset + contentScrollOffsetY() - rowsTopInset) / pitch)
        let visualIndex = max(0, min(max(visibleRows.count - 1, 0), raw))
        let target = max(
            0,
            visibleRows.prefix(visualIndex + 1).reduce(into: 0) { result, row in
                if case .item = row { result += 1 }
            } - 1
        )

        let reorderedIDs = ShelfSelectionReorderPolicy.reorder(
            reorderBaseOrder.map(\.id),
            moving: reorderMovingItemIDs,
            draggedItemID: item.id,
            to: target
        )
        let itemsByID = Dictionary(uniqueKeysWithValues: reorderBaseOrder.map { ($0.id, $0) })
        interaction.previewOrder = reorderedIDs.compactMap { itemsByID[$0] }
    }

    private func commitReorder() {
        if let order = interaction.previewOrder {
            store.setOrder(order)
        }
        cancelReorder()
    }

    private func cancelReorder() {
        reorderActive = false
        reorderBaseOrder = []
        reorderMovingItemIDs = []
        interaction.draggingItemIDs = []
        interaction.previewOrder = nil
    }

    private func startVend(_ item: StoredItem, event: NSEvent) {
        vendStarted = true
        pendingCommandSelectionItem = nil
        onVendSessionChange?(true)
        preservesSelectionForDrag = false
        let items = interaction.selectedItemIDs.contains(item.id)
            ? store.items.filter { interaction.selectedItemIDs.contains($0.id) }
            : [item]
        let itemIDs = Set(items.map(\.id))
        // Keep the source row geometrically stable until AppKit resolves the drop. Move
        // mode lifts it subtly, then removes it only after a successful external landing;
        // cancellation simply settles it back in place.
        let optionHeld = event.modifierFlags.contains(.option)
        let copiesItems = VendModePolicy.copiesItems(
            copiesByDefault: vendCopies,
            optionKeyDown: optionHeld
        )
        let isMove = !copiesItems
        if isMove {
            interaction.vendingItemIDs = itemIDs
        }
        let dragSource = ItemDragSource(items: items, copiesItems: copiesItems)
        let routeCoordinator: RouteDragSessionCoordinator? = routeLearningActive
            ? RouteDragSessionCoordinator(
                items: items.map {
                    RouteDragItem(
                        shelfItemID: $0.id,
                        addedToPerchAt: $0.metadata.createdAt,
                        expectsFilePromise: !$0.backingFileURLs().isEmpty
                    )
                },
                transferMode: isMove ? .move : .copy,
                recordRoutes: { [weak self] routes in
                    self?.onRecordSuccessfulRoutes?(routes)
                },
                onTerminal: { [weak self] sessionID in
                    self?.routeCoordinators.removeValue(forKey: sessionID)
                }
            )
            : nil
        if let routeCoordinator {
            routeCoordinators[routeCoordinator.routeSessionID] = routeCoordinator
        }
        let ledger = ledger
        // Retained by the writer callbacks below, which AppKit keeps alive for as long
        // as the destination can still call in a promise — exactly the window in which
        // a late delivery result can still arrive.
        let delivery = VendDeliveryTracker(
            items: items,
            appliesMoveSemantics: isMove,
            // The row leaves the shelf but the backing directory stays on disk for a
            // grace period: destinations read the vended file URL (or call in the
            // promise) asynchronously, sometimes seconds after the drop, and deleting
            // eagerly made the drop silently vanish.
            retire: { [weak self] item in self?.store.retire(item) },
            restore: { [weak self] item in
                NSLog("Perch vend delivery failed for \(item.metadata.title); restoring it to the shelf")
                self?.store.unretire(item)
            }
        )
        dragSource.recordVend = { entry in
            Task { @MainActor in ledger.record(entry) }
        }
        dragSource.onRouteWriteSucceeded = { [weak routeCoordinator] itemID, url in
            Task { @MainActor in
                delivery.promiseDidWrite(itemID: itemID)
                routeCoordinator?.filePromiseDidWrite(
                    itemID: itemID,
                    destinationFileURL: url
                )
            }
        }
        dragSource.onRouteWriteFailed = { [weak routeCoordinator] itemID in
            Task { @MainActor in
                delivery.promiseDidFail(itemID: itemID)
                routeCoordinator?.filePromiseDidFail(itemID: itemID)
            }
        }
        dragSource.onEnded = {
            [weak self, weak routeCoordinator]
            operation,
            returnedToPerch,
            screenPoint,
            occurredAt in
            guard let self else { return }
            self.activeDragSource = nil
            self.onVendSessionChange?(false)
            routeCoordinator?.draggingEnded(
                operation: operation,
                returnedToPerch: returnedToPerch,
                at: screenPoint,
                occurredAt: occurredAt
            )
            PerchLog.action(Self.dragOutAction(
                count: items.count,
                operation: operation,
                isMove: isMove,
                returnedToPerch: returnedToPerch,
                destination: Self.appOwningWindow(at: screenPoint)
            ))
            if returnedToPerch || operation.isEmpty {
                // A canceled drag or a drop back onto Perch restores the original rows,
                // exactly as they were. For cancellation, endedAt fires after AppKit's
                // slide-back completes, so the rows return as the drag image arrives.
                delivery.dragDidNotLand()
                self.interaction.vendingItemIDs.removeAll()
                return
            }
            let trashed = operation.contains(.delete)
            if trashed {
                Self.moveOwnedFilesToTrash(items)
            }
            let removesItems = isMove || trashed
            let finishesEveryItem = removesItems
                && !self.store.items.isEmpty
                && self.store.items.allSatisfy { itemIDs.contains($0.id) }
            let hidesBeforeRetirement = finishesEveryItem
                && (self.onWillRemoveLastItem?() ?? false)
            _ = self.onVendLanded?()

            let finishVend = { [weak self] in
                guard let self else { return }
                if trashed {
                    delivery.dragDidTrash()
                } else {
                    delivery.dragDidLand()
                }
                guard removesItems else { return }
                self.interaction.vendingItemIDs.removeAll()
                self.interaction.removeFromSelection(itemIDs)
                if hidesBeforeRetirement, !self.store.items.isEmpty {
                    self.onVendPrehideNeedsRecovery?()
                }
            }
            guard hidesBeforeRetirement else {
                finishVend()
                return
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                finishVend()
            }
        }
        activeDragSource = dragSource
        _ = dragSource.beginDrag(from: self, event: event)
        NSLog("Perch row drag (vend) started for \(items.count) item(s)")
    }

    /// The Dock's Trash moves the vended file URL itself, but that is only the first file
    /// of each item. Trash whatever is still in the holding directory so a multi-file
    /// item stays recoverable rather than being deleted with its directory.
    static func dragOutAction(
        count: Int,
        operation: NSDragOperation,
        isMove: Bool,
        returnedToPerch: Bool,
        destination: String? = nil
    ) -> String {
        if returnedToPerch { return "drag out of \(count) item(s) returned to shelf" }
        if operation.isEmpty { return "drag out of \(count) item(s) canceled" }
        if operation.contains(.delete) { return "dragged \(count) item(s) to the Trash" }
        return "dragged out \(count) item(s) (\(isMove ? "move" : "copy"))"
            + (destination.map { " to \($0)" } ?? "")
    }

    /// The app whose window is under a drop point. Owner names need no screen recording
    /// permission, unlike window titles.
    private static func appOwningWindow(at point: NSPoint) -> String? {
        guard let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let flipped = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowOwnerPID as String] as? Int) != ownPID,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.contains(flipped) else { continue }
            return window[kCGWindowOwnerName as String] as? String
        }
        return "Desktop"
    }

    private static func moveOwnedFilesToTrash(_ items: [StoredItem]) {
        for item in items where ItemDragSource.canTrash(item) {
            for url in item.backingFileURLs()
            where FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                } catch {
                    NSLog("Perch could not move \(url.lastPathComponent) to the Trash: \(error)")
                }
            }
        }
        NSLog("Perch moved \(items.count) item(s) to the Trash")
    }

    /// Option-drag of a ghost: a copy of the original goes wherever it is dropped, and
    /// nothing comes aboard.
    private func startArrivalClone(_ ghost: ArrivalGhost, event: NSEvent) {
        let urls: [URL]
        switch ghost {
        case let .offer(offer, _):
            urls = [offer.url]
        case let .summary(session, _):
            urls = session.offers.map(\.url)
        }
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            resetDragState()
            return
        }
        vendStarted = true
        onVendSessionChange?(true)
        let source = ArrivalCloneDragSource(urls: existing)
        source.onEnded = { [weak self] in
            guard let self else { return }
            self.activeCloneSource = nil
            self.onVendSessionChange?(false)
        }
        activeCloneSource = source
        source.beginDrag(from: self, event: event)
    }

    /// Track an armed drag of the whole card: past a small slop the window follows
    /// the cursor 1:1; the controller decides at mouse-up whether it detaches (pins as
    /// a free shelf) or snaps back to its edge.
    private func trackShelfDrag() {
        let location = NSEvent.mouseLocation
        if !shelfDragActive {
            let moved = hypot(location.x - shelfDragScreenStart.x, location.y - shelfDragScreenStart.y)
            guard moved >= 4, canBeginShelfDrag?() == true else { return }
            shelfDragActive = true
            shelfDragWindowOrigin = window?.frame.origin ?? .zero
            interaction.isGrabberHovered = hasGrabber
            NSCursor.closedHand.set()
            onShelfDragBegan?()
        }
        window?.setFrameOrigin(NSPoint(
            x: shelfDragWindowOrigin.x + (location.x - shelfDragScreenStart.x),
            y: shelfDragWindowOrigin.y + (location.y - shelfDragScreenStart.y)
        ))
        onShelfDragMoved?()
    }

    // MARK: Shelf name

    /// Where the shelf's name is drawn and clicked, or nil while the card has none.
    private var shelfTitleRect: NSRect? {
        interaction.shelfTitle.map {
            RowMetrics.shelfTitleRect(
                name: $0.name,
                cardWidth: bounds.width,
                top: RowMetrics.grabberZoneHeight * interaction.grabberRevealProgress
            )
        }
    }

    private func setShelfTitleHovered(_ hovered: Bool) {
        guard interaction.isShelfTitleHovered != hovered else { return }
        interaction.isShelfTitleHovered = hovered
    }

    /// One click opens the list of shelves, two rename. Only a name that can be renamed has
    /// to wait for the second click; its arrow never does.
    private func pressShelfTitle(at point: NSPoint, clickCount: Int) {
        onCardInteraction?()
        interaction.clearSelection()
        guard let rect = shelfTitleRect, interaction.shelfTitle?.canRename == true else {
            openShelfSwitcher()
            return
        }
        let arrowMinX = rect.maxX - RowMetrics.shelfTitlePadding
            - RowMetrics.shelfTitleArrowWidth - RowMetrics.shelfTitleArrowSpacing
        if clickCount > 1 {
            onRenameShelfRequested?()
        } else if point.x >= arrowMinX {
            openShelfSwitcher()
        } else {
            // Not a Task: the main queue would stand still while the menu is open.
            perform(
                #selector(openShelfSwitcher),
                with: nil,
                afterDelay: min(NSEvent.doubleClickInterval, 0.25)
            )
        }
    }

    private func cancelPendingShelfSwitcher() {
        NSObject.cancelPreviousPerformRequests(
            withTarget: self,
            selector: #selector(openShelfSwitcher),
            object: nil
        )
    }

    @objc private func openShelfSwitcher() {
        guard !isContextMenuOpen, renameField == nil, window?.isVisible == true,
              let rect = shelfTitleRect, let menu = makeShelfSwitcherMenu?() else { return }
        menu.delegate = self
        presentMenu(menu, NSPoint(x: rect.minX, y: rect.maxY + 4))
    }

    // MARK: Unclaimed presses

    /// A press on inert background is declined by `hitTest` and lands on the drop view
    /// underneath, which hands it back here so a triple-click there still counts.
    func unclaimedPressBegan(_ event: NSEvent) {
        endHoverRest()
        guard tripleClickHides else { return }
        if event.clickCount >= 3 {
            handleTripleClick()
        } else if event.clickCount == 2 {
            countPutAwayClick(2)
        } else {
            countPutAwayClick(1)
        }
    }

    /// Like Finder, Quick Look opens on the second press rather than its release, so a
    /// double-click answers the moment the finger lands. Only possible when no third
    /// click can follow; with triple-click-to-hide on, `mouseUp` still waits it out.
    private func quickLookOnPress(at point: NSPoint, event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
              !(themeStore.showsGrabHandle && grabberZoneContains(point)),
              let item = item(at: point)
        else { return false }
        if !usesStackedRows, let index = rowIndex(at: point),
           deleteHitRect(forRow: index).contains(point)
            || routeActionHitRect(forRow: index).contains(point) {
            return false
        }
        let targets = actionItems(for: item).filter(quickLook.canPreview)
        guard !targets.isEmpty else { return false }
        pendingQuickLook?.cancel()
        pendingQuickLook = nil
        showQuickLook(targets)
        return true
    }

    private var tripleClickHides: Bool {
        PerchSettings.flag(PerchSettings.tripleClickToHide, default: true)
    }

    /// The double-click that preceded it may have opened Quick Look; that goes too.
    private func handleTripleClick() {
        putAwayClickReset?.cancel()
        if store.items.isEmpty {
            interaction.putAwayCounterVisible = true
            interaction.putAwayClicks = 3
        }
        pendingQuickLook?.cancel()
        pendingQuickLook = nil
        quickLook.close()
        onTripleClick?()
    }

    private var pendingQuickLook: Task<Void, Never>?

    /// With triple-click-to-hide on, a double-click may be the first two clicks of a
    /// triple-click; Quick Look then waits out the multi-click interval so it never
    /// flashes open just to be closed again. Otherwise it opens at once.
    private func scheduleQuickLook(_ targets: [StoredItem]) {
        pendingQuickLook?.cancel()
        guard tripleClickHides else {
            pendingQuickLook = nil
            showQuickLook(targets)
            return
        }
        pendingQuickLook = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
            guard !Task.isCancelled, let self else { return }
            self.pendingQuickLook = nil
            self.showQuickLook(targets)
        }
    }

    private func resetDragState() {
        hasActiveLeftPress = false
        dragItem = nil
        pendingArrival = nil
        pendingRouteActionItem = nil
        preservesSelectionForDrag = false
        pendingCommandSelectionItem = nil
        reorderActive = false
        vendStarted = false
        shelfDragActive = false
        shelfDragArmed = false
        deferredContextClick = nil
        reorderBaseOrder = []
        reorderMovingItemIDs = []
        interaction.draggingItemIDs = []
        interaction.previewOrder = nil
    }

    /// The items currently rendered and hit-testable. A vended row remains in this list
    /// until the system confirms a successful external landing.
    private var visibleItems: [StoredItem] {
        interaction.previewOrder ?? store.items
    }

    private var visibleRows: [ShelfDisplayEntry] {
        interaction.displayEntries(for: visibleItems)
    }

    var transformPlaceholderCount: Int {
        max(0, visibleRows.count - visibleItems.count)
    }

    private var usesStackedRows: Bool {
        themeStore.stacksItems
    }

    private func item(at point: NSPoint) -> StoredItem? {
        rowIndex(at: point).flatMap(item(atRow:))
    }

    private func item(atRow index: Int) -> StoredItem? {
        guard visibleRows.indices.contains(index),
              case let .item(item) = visibleRows[index] else { return nil }
        return item
    }

    /// Whether the card currently shows the grab handle. Handle mode reveals it only
    /// while hovered, and a locked free-floating card never exposes movement affordances.
    /// Must mirror ShelfContentView's layout exactly.
    private var hasGrabber: Bool {
        themeStore.showsGrabHandle
            && (!isFreeMode || !interaction.isLockedInPlace)
            && interaction.isCardHovered
    }

    /// Distance from the row stack's top to the first row: just the content padding.
    /// (The grab handle is no longer part of the stack — it pins to the window top.)
    private var rowsTopInset: CGFloat {
        themeStore.theme.contentPadding
    }

    /// Extra card width is rendered as equal side margins around a standard-width row
    /// lane. This must mirror `CenteredRowLaneLayout` so hover, clicks, and menus do not
    /// treat those margins as part of an entry.
    private var rowLaneInset: CGFloat {
        RowMetrics.rowLaneInset(
            availableWidth: bounds.width,
            widthScale: usesContentHuggingRows ? 1 : themeStore.widthScale
        )
    }

    private var usesContentHuggingRows: Bool {
        !usesStackedRows
            && (themeStore.showsLabels || !interaction.transformResultDetails.isEmpty)
            && (!visibleRows.isEmpty || !ghostRows.isEmpty)
    }

    private func rowLaneContains(x: CGFloat) -> Bool {
        let padding = themeStore.theme.contentPadding
        let minX = rowLaneInset + padding
        let maxX = bounds.width - rowLaneInset - padding
        return minX <= maxX && x >= minX && x <= maxX
    }

    /// The rendered bounds of one ordinary item chip. SwiftUI and AppKit share the
    /// title-width calculation so hover, dragging, menus, and the return arrow follow
    /// the compact visual surface instead of the old full-width invisible row.
    private func itemRowRect(forRow index: Int) -> NSRect {
        let theme = themeStore.theme
        let padding = theme.contentPadding
        let laneMinX = rowLaneInset + padding
        let maximumWidth = max(
            0,
            bounds.width - (rowLaneInset + padding) * 2
        )
        let pitch = theme.rowHeight + theme.rowSpacing
        let rowTop = contentTopOffset + rowsTopInset + CGFloat(index) * pitch
            - contentScrollOffsetY()
        return NSRect(
            x: laneMinX,
            y: rowTop,
            width: maximumWidth,
            height: theme.rowHeight
        )
    }

    private var stackedPreviewSide: CGFloat {
        let theme = themeStore.theme
        return RowMetrics.stackedPreviewSide(
            availableWidth: bounds.width,
            widthScale: themeStore.widthScale,
            availableHeight: max(0, bounds.height - topStripHeight),
            contentPadding: theme.contentPadding
        )
    }

    private func stackedPreviewContains(x: CGFloat) -> Bool {
        let halfWidth = stackedPreviewSide / 2
        return x >= bounds.midX - halfWidth && x <= bounds.midX + halfWidth
    }

    /// Leading-edge pitch shared with the SwiftUI deck. The grabber consumes its own
    /// strip above the body; the deck distributes itself through the remaining height.
    private var stackedRowPitch: CGFloat {
        let theme = themeStore.theme
        return RowMetrics.stackedRowPitch(
            availableHeight: max(0, bounds.height - topStripHeight),
            rowCount: visibleRows.count + ghostRows.count,
            rowHeight: stackedPreviewSide,
            rowSpacing: theme.rowSpacing,
            contentPadding: theme.contentPadding
        )
    }

    /// The topmost deck card at a point. Because later cards draw above earlier cards,
    /// an overlap belongs to the latest row whose leading edge has been crossed.
    private func stackedGlobalRowIndex(at point: NSPoint) -> Int? {
        guard stackedPreviewContains(x: point.x) else { return nil }
        let theme = themeStore.theme
        let count = visibleRows.count + ghostRows.count
        guard count > 0 else { return nil }
        let contentY = point.y - contentTopOffset + contentScrollOffsetY()
            - theme.contentPadding
        guard contentY >= 0 else { return nil }

        let pitch = stackedRowPitch
        let index: Int
        if pitch > 0.001 {
            index = min(count - 1, Int(contentY / pitch))
        } else {
            index = count - 1
        }
        let lastBottom = CGFloat(count - 1) * pitch + stackedPreviewSide
        guard contentY <= lastBottom else { return nil }
        return index
    }

    /// The grab handle's strip plus a saved shelf's name line, pinned to the window's top.
    private var topStripHeight: CGFloat {
        RowMetrics.grabberZoneHeight * interaction.grabberRevealProgress
            + interaction.shelfTitleHeight
    }

    /// Distance from the view's top to the row stack's top. The top strip pins
    /// to the window's top; below it the (padding + rows) stack is vertically centered
    /// in the remaining space, so on a card floored taller than its content (the
    /// Height slider) the rows start this far down. On a content-hugging card this
    /// collapses to just the top strip. `measuredContentHeight` mirrors the
    /// reported height, which includes the top strip — subtract it to get the
    /// centered stack's true height. Every piece of row hit-test math must add this.
    private var contentTopOffset: CGFloat {
        guard measuredContentHeight > 0 else { return 0 }
        let stackHeight = measuredContentHeight - topStripHeight
        return topStripHeight + max(0, (bounds.height - topStripHeight - stackHeight) / 2)
    }

    /// Whether `point` (view coords) falls in the grab-handle strip pinned to the very
    /// top of a populated card, full width. The floored card's empty space elsewhere is
    /// plain background and is not draggable unless Control mode is selected.
    private func grabberZoneContains(_ point: NSPoint) -> Bool {
        let height = RowMetrics.grabberZoneHeight * interaction.grabberRevealProgress
        return hasGrabber && bounds.contains(point) && point.y < height
    }

    /// The index of the row under `point`, or nil. Mirrors ShelfContentView's layout:
    /// each row is `RowMetrics.height` tall, laid out with theme-driven spacing + outer
    /// padding. Accounts for scroll offset in the rare overflow (scrolling) case.
    private func rowIndex(at point: NSPoint) -> Int? {
        if usesStackedRows {
            guard let index = stackedGlobalRowIndex(at: point),
                  index < visibleRows.count else { return nil }
            return index
        }
        let theme = themeStore.theme
        let rowHeight = theme.rowHeight + theme.rowSpacing
        let topInset = rowsTopInset
        let contentY = point.y - contentTopOffset + contentScrollOffsetY()
        guard rowLaneContains(x: point.x) else { return nil }
        // Points above the first row (the grab handle / top padding) are not a row.
        // `Int()` truncates toward zero, so without this guard the small negative
        // fractions up there would all collapse onto row 0.
        guard contentY >= topInset else { return nil }
        let index = Int((contentY - topInset) / rowHeight)
        guard index < visibleRows.count else { return nil }
        let rowRect = itemRowRect(forRow: index)
        guard point.x >= rowRect.minX, point.x <= rowRect.maxX else {
            return nil
        }
        return index
    }

    /// The clickable rect of a row's delete button, matching where ItemRowView draws it
    /// (trailing-aligned, vertically centered in the row), enlarged slightly for an
    /// easier target. Shifted by the scroll offset so it tracks the visible row.
    private func deleteHitRect(forRow index: Int) -> NSRect {
        trailingButtonHitRect(forRow: index, actionIndex: 0)
    }

    /// The clickable rect of a row's "file it at the learned route" button, drawn just
    /// inboard of the delete button. Empty for rows with no learned route, so a click
    /// there falls through to the ordinary row gesture.
    private func routeActionHitRect(forRow index: Int) -> NSRect {
        guard let item = item(atRow: index),
              routeSuggestions.suggestion(for: item.id) != nil
        else {
            return .zero
        }
        return trailingButtonHitRect(forRow: index, actionIndex: 1)
    }

    private func trailingButtonHitRect(forRow index: Int, actionIndex: Int) -> NSRect {
        let theme = themeStore.theme
        let pitch = usesStackedRows ? stackedRowPitch : theme.rowHeight + theme.rowSpacing
        let rowTop = contentTopOffset + rowsTopInset + CGFloat(index) * pitch
        let rowMaxX = usesStackedRows
            ? bounds.midX + stackedPreviewSide / 2
            : itemRowRect(forRow: index).maxX
        let hasNeighbor = item(atRow: index).flatMap {
            routeSuggestions.suggestion(for: $0.id)
        } != nil
        return trailingButtonHitRect(
            rowTop: rowTop,
            rowMaxX: rowMaxX,
            actionIndex: actionIndex,
            hasAdjacentAction: hasNeighbor
        )
    }

    /// A trailing button's enlarged hit rect for a row whose top edge (pre-scroll) is
    /// `rowTop`. `actionIndex` counts inward from the trailing edge, matching the order
    /// `ItemRowView` lays the buttons out in: 0 is the ✕ / return arrow, 1 the file-it
    /// button. Shared by the item rows and the ghosts' dismiss.
    private func trailingButtonHitRect(
        rowTop: CGFloat,
        rowMaxX: CGFloat? = nil,
        actionIndex: Int = 0,
        hasAdjacentAction: Bool = false
    ) -> NSRect {
        let theme = themeStore.theme
        let centerY = rowTop + theme.rowHeight / 2 - contentScrollOffsetY()
        let centerX = (
            rowMaxX
                ?? bounds.width - rowLaneInset - theme.contentPadding
        )
            - RowMetrics.trailingActionCenterInset(index: actionIndex)
        // A lone button is enlarged for an easier target. Two side by side are held to
        // their pitch instead, so their rects cannot overlap: a near-miss on "file it"
        // must not land on delete.
        let hit = hasAdjacentAction
            ? RowMetrics.deleteDiameter + RowMetrics.trailingActionSpacing
            : RowMetrics.deleteDiameter + 10
        return NSRect(x: centerX - hit / 2, y: centerY - hit / 2, width: hit, height: hit)
    }

    // MARK: Recent-arrival ghosts (hit math mirrors ShelfContentView's placements)

    /// The ghost rows as currently rendered (hidden while a system drag is in flight).
    private var ghostRows: [ArrivalGhost] {
        arrivals.suppressed ? [] : arrivals.visibleGhosts
    }

    /// The top edge (pre-scroll, view coords) of ghost row `index`. On a populated
    /// shelf the ghosts continue below the real rows; on an empty shelf they replace
    /// the drop tile and use the same outer padding as a normal row stack.
    private func ghostRowTop(_ index: Int) -> CGFloat {
        let theme = themeStore.theme
        if usesStackedRows {
            return contentTopOffset + theme.contentPadding
                + CGFloat(visibleRows.count + index) * stackedRowPitch
        }
        let pitch = theme.rowHeight + theme.rowSpacing
        if store.items.isEmpty {
            return contentTopOffset + theme.contentPadding + CGFloat(index) * pitch
        }
        return contentTopOffset + rowsTopInset + CGFloat(visibleRows.count + index) * pitch
    }

    /// The index of the ghost row under `point`, or nil.
    private func arrivalIndex(at point: NSPoint) -> Int? {
        let ghosts = ghostRows
        guard !ghosts.isEmpty else { return nil }
        if usesStackedRows {
            guard let index = stackedGlobalRowIndex(at: point) else { return nil }
            let ghostIndex = index - visibleRows.count
            return ghosts.indices.contains(ghostIndex) ? ghostIndex : nil
        }
        guard rowLaneContains(x: point.x) else { return nil }
        let theme = themeStore.theme
        let pitch = theme.rowHeight + theme.rowSpacing
        let y = point.y + contentScrollOffsetY() - ghostRowTop(0)
        guard y >= 0 else { return nil }
        let index = Int(y / pitch)
        guard index < ghosts.count,
              y - CGFloat(index) * pitch <= theme.rowHeight else { return nil }
        return index
    }

    /// Delete with a small affirmative bounce: a haptic tick and a quick pop of the row
    /// (spring scale-up), then the actual removal shrinks it away a beat later.
    private func removeWithBounce(_ items: [StoredItem], returnToOrigin: Bool) {
        guard !items.isEmpty else { return }
        let itemIDs = Set(items.map(\.id))
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
        interaction.deletingItemIDs = itemIDs
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            guard let self else { return }
            let emptiesShelf = !self.store.items.isEmpty
                && self.store.items.allSatisfy { itemIDs.contains($0.id) }
            var hidShelf = false
            if emptiesShelf {
                // Hide the card with the row still aboard, then swap to the empty state
                // off-screen — no flash of the empty tray between bounce and dismissal.
                hidShelf = self.onWillRemoveLastItem?() == true
                if hidShelf {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            if returnToOrigin {
                self.store.returnToOrigin(items)
            } else {
                self.store.remove(items)
            }
            self.interaction.removeFromSelection(itemIDs)
            self.interaction.deletingItemIDs.subtract(itemIDs)
            if self.store.items.contains(where: { itemIDs.contains($0.id) }) {
                NSSound.beep()
                if hidShelf { self.onReturnFailedAfterHide?() }
            }
            guard !emptiesShelf else { return }
            // The next row slides up under the stationary cursor; re-derive hover so it
            // doesn't keep pointing at the removed item until the mouse moves.
            if let window = self.window {
                let point = self.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                self.interaction.hoveredItemID = self.item(at: point)?.id
            }
        }
    }

    /// A row action applies to the whole selection when its target is selected;
    /// otherwise it remains a single-row action.
    private func actionItems(for target: StoredItem) -> [StoredItem] {
        guard interaction.selectedItemIDs.contains(target.id) else { return [target] }
        return store.items.filter { interaction.selectedItemIDs.contains($0.id) }
    }

    /// SwiftUI's `ScrollView` is backed by an `NSScrollView`; when the list overflows the
    /// screen and scrolls, read its content offset so the row math above stays correct.
    /// Returns 0 in the normal (non-overflowing) case.
    private func contentScrollOffsetY() -> CGFloat {
        enclosedScrollView()?.contentView.bounds.origin.y ?? 0
    }

    /// The `NSScrollView` backing the SwiftUI `ScrollView`, found by walking the hosted
    /// view tree (nil while the shelf is empty — the empty state has no scroll view).
    private func enclosedScrollView() -> NSScrollView? {
        var queue = hostingView.subviews
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let scrollView = view as? NSScrollView {
                return scrollView
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// Grow/shrink the empty drop target while a drag is in flight.
    func setDropTarget(_ active: Bool) {
        interaction.isDropTarget = active
        if active { setPutAwayTipShown(false) }
    }

    /// Show/hide the accent drop-target outline — true only while a drag is actually over
    /// the shelf's drop area. Animated at the mutation site so the pop-in and the fade-out
    /// each get their own crisp curve (a blanket `.animation(value:)` leaks the springy
    /// tail onto the fade).
    func setDragOverShelf(_ over: Bool) {
        let animation: Animation = over
            ? .spring(response: 0.12, dampingFraction: 0.55)  // near-instant, slight snap
            : .easeOut(duration: 0.06)                        // immediate clean fade
        withAnimation(animation) {
            interaction.isDragOverShelf = over
        }
    }

    /// Clear any hover highlight / armed delete / in-flight reorder (called when the
    /// shelf hides so stale state doesn't carry into the next reveal).
    func resetInteraction() {
        finishRename(commit: true)
        cancelPendingShelfSwitcher()
        setShelfTitleHovered(false)
        interaction.hoveredItemID = nil
        interaction.hoveredArrivalID = nil
        interaction.isGrabberHovered = false
        // Cleared without the hover callback: the shelf is hiding, so a re-fit resize
        // would only fight the hide animation. The controller reads the live flag.
        interaction.isCardHovered = false
        endHoverRest()
        interaction.grabberRevealProgress = 0
        interaction.clearSelection()
        interaction.dismissTransformFailures()
        interaction.deletingItemIDs.removeAll()
        pendingDeleteItem = nil
        resetDragState()
    }

    /// Let go of everything that refers to the rows on screen, which are about to be
    /// replaced by another shelf's.
    func prepareForShelfSwitch() {
        finishRename(commit: true)
        cancelPendingShelfSwitcher()
        quickLook.close()
        interaction.hoveredItemID = nil
        interaction.clearSelection()
        interaction.dismissTransformFailures()
        interaction.clearTransformResultDetails()
        pendingDeleteItem = nil
        menuTargetItem = nil
        menuTransformItems = []
        resetDragState()
        thumbnails.forgetFailures()
    }

    // MARK: - Context menu (AppKit; reliable while the panel is non-key)

    override func menu(for event: NSEvent) -> NSMenu? {
        // In Control mode a Control-click may be the start of a shelf move, so it is
        // left to mouseDown; mouse-up opens the menu if the press never moved.
        if event.type == .leftMouseDown, !themeStore.showsGrabHandle,
           event.modifierFlags.contains(Self.shelfDragModifier),
           canBeginShelfDrag?() == true {
            return nil
        }
        return contextMenu(for: event)
    }

    private func contextMenu(for event: NSEvent) -> NSMenu? {
        finishRename(commit: true)
        let point = convert(event.locationInWindow, from: nil)
        menuPoint = point
        onCardInteraction?()
        let menu = NSMenu()
        menu.delegate = self
        // Automatic enabling ignores any explicit `isEnabled` values set below when an
        // item has a target that responds.
        menu.autoenablesItems = false

        if let ghostIndex = arrivalIndex(at: point) {
            let ghost = ghostRows[ghostIndex]
            if case let .summary(session, .expand) = ghost {
                // A grouped row's primary click is Add All. Right-click is the quiet
                // alternate gesture for revealing its individual files.
                onExpandArrivalSession?(session)
                return nil
            }

            menuTargetItem = nil
            menuTargetArrival = ghost
            menuTransformItems = []
            interaction.clearSelection()

            let adopt = NSMenuItem(
                title: arrivalAdoptMenuTitle(for: ghost),
                action: #selector(adoptArrivalMenuAction(_:)),
                keyEquivalent: ""
            )
            adopt.target = self
            menu.addItem(adopt)

            let copy = NSMenuItem(
                title: arrivalCopyMenuTitle(for: ghost),
                action: #selector(copyArrivalMenuAction(_:)),
                keyEquivalent: ""
            )
            copy.target = self
            copy.isAlternate = true
            copy.keyEquivalentModifierMask = .option
            menu.addItem(copy)

            let dismiss = NSMenuItem(
                title: arrivalDismissMenuTitle(for: ghostRows[ghostIndex]),
                action: #selector(dismissArrivalMenuAction(_:)),
                keyEquivalent: ""
            )
            dismiss.target = self
            menu.addItem(dismiss)
            menu.addItem(.separator())
        } else if let item = item(at: point) {
            menuTargetArrival = nil
            interaction.contextClickSelection(item.id)
            menuTargetItem = item
            let targets = actionItems(for: item)
            menuTransformItems = targets

            // The deck layout draws no trailing buttons, so the menu is the only way to
            // accept a learned route there.
            if targets.count == 1,
               let suggestion = routeSuggestions.suggestion(for: item.id) {
                let destinationName = RouteDestinationPresentation.shortName(
                    for: suggestion.destination
                )
                let fileItem = NSMenuItem(
                    title: "Send to “\(destinationName)”",
                    action: #selector(fileItemAtSuggestedRouteAction(_:)),
                    keyEquivalent: ""
                )
                fileItem.target = self
                menu.addItem(fileItem)

                let dismissRoute = NSMenuItem(
                    title: "Dismiss Suggestion",
                    action: #selector(dismissRouteSuggestionAction(_:)),
                    keyEquivalent: ""
                )
                dismissRoute.target = self
                menu.addItem(dismissRoute)
                menu.addItem(.separator())
            }

            let copyItems = NSMenuItem(
                title: targets.count > 1 ? "Copy \(targets.count) Items" : "Copy",
                action: #selector(copyItemsMenuAction(_:)),
                keyEquivalent: ""
            )
            copyItems.target = self
            menu.addItem(copyItems)

            let shareable = targets.filter(sharing.canShare)
            if !shareable.isEmpty {
                let shareItem = NSMenuItem(
                    title: "Share",
                    action: #selector(shareMenuAction(_:)),
                    keyEquivalent: ""
                )
                shareItem.target = self
                menu.addItem(shareItem)
            }
            if targets.count == 1, canRenameInline(item) {
                let rename = NSMenuItem(
                    title: "Rename",
                    action: #selector(renameMenuAction(_:)),
                    keyEquivalent: ""
                )
                rename.target = self
                menu.addItem(rename)
            }
            addTransformMenu(to: menu, for: targets)
            if menu.items.last?.isSeparatorItem == false {
                menu.addItem(.separator())
            }

            let returnItems = NSMenuItem(
                title: targets.count > 1 ? "Return \(targets.count) Items" : "Return",
                action: #selector(returnMenuAction(_:)),
                keyEquivalent: ""
            )
            returnItems.target = self
            menu.addItem(returnItems)

            let delete = NSMenuItem(
                title: targets.count > 1 ? "Delete \(targets.count) Items" : "Delete",
                action: #selector(deleteMenuAction(_:)),
                keyEquivalent: ""
            )
            delete.target = self
            menu.addItem(delete)

            menu.addItem(.separator())
        } else {
            menuTargetItem = nil
            menuTargetArrival = nil
            menuTransformItems = []
            interaction.clearSelection()
        }

        if let shelves = makeShelvesMenuItem?() {
            menu.addItem(shelves)
            menu.addItem(.separator())
        }

        // A free-floating shelf has no ✕ — this is how it's dismissed (items stay stored).
        // "Lock Position" turns it into a fixture: the bar hides and card drags are
        // refused until it's unlocked or closed.
        if isFreeMode {
            let lock = NSMenuItem(
                title: "Lock Position",
                action: #selector(toggleLockAction(_:)),
                keyEquivalent: ""
            )
            lock.target = self
            lock.state = interaction.isLockedInPlace ? .on : .off
            menu.addItem(lock)

            let closeShelf = NSMenuItem(
                title: "Close Shelf",
                action: #selector(closeFreeShelfAction(_:)),
                keyEquivalent: ""
            )
            closeShelf.target = self
            menu.addItem(closeShelf)
        }

        if isFreeMode {
            menu.addItem(.separator())
        }
        if let version = Updater.shared.availableUpdate {
            let update = NSMenuItem(
                title: "Update Perch to \(version)",
                action: #selector(updateAction(_:)),
                keyEquivalent: ""
            )
            update.target = self
            menu.addItem(update)
        }
        let settings = NSMenuItem(
            title: "Settings",
            action: #selector(showSettingsAction(_:)),
            keyEquivalent: ""
        )
        settings.target = self
        menu.addItem(settings)

        let help = NSMenu(title: "Help")
        for (title, action) in [
            ("Shortcuts", #selector(showShortcutsAction(_:))),
            ("Troubleshoot", #selector(showTroubleshootingAction(_:))),
            ("Run Setup Again", #selector(showWelcomeAction(_:)))
        ] {
            help.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: "Help", action: nil, keyEquivalent: "").submenu = help
        if ReportProblemWindowController.isAvailable {
            menu.addItem(
                withTitle: "Report a Problem",
                action: #selector(reportProblemAction(_:)),
                keyEquivalent: ""
            ).target = self
        }

        let restart = NSMenuItem(
            title: "Restart Perch",
            action: #selector(restartAction(_:)),
            keyEquivalent: ""
        )
        restart.target = self
        menu.addItem(restart)

        return menu
    }

    private func addTransformMenu(to menu: NSMenu, for items: [StoredItem]) {
        let selection = ShelfTransformCoordinator.selection(for: items)
        let actions = ShelfTransformAction.availableActions(for: selection)
        guard !actions.isEmpty else { return }

        let transformItem = NSMenuItem(title: "Transform", action: nil, keyEquivalent: "")
        let transformMenu = NSMenu(title: "Transform")
        transformMenu.autoenablesItems = false

        let convertActions = ImageTransformFormat.allCases.map(ShelfTransformAction.convert)
            .filter { actions.contains($0) }
        if !convertActions.isEmpty {
            let convertItem = NSMenuItem(title: "Convert Image", action: nil, keyEquivalent: "")
            let convertMenu = NSMenu(title: "Convert Image")
            convertMenu.autoenablesItems = false
            for format in ImageTransformFormat.allCases
                where convertActions.contains(.convert(format)) {
                convertMenu.addItem(transformMenuItem(
                    title: format.displayName,
                    action: .convert(format)
                ))
            }
            convertItem.submenu = convertMenu
            transformMenu.addItem(convertItem)
        }

        let optimizeActions = ImageOptimizationPreset.allCases.map(ShelfTransformAction.optimize)
            .filter { actions.contains($0) }
        if !optimizeActions.isEmpty {
            let optimizeItem = NSMenuItem(title: "Optimize Image", action: nil, keyEquivalent: "")
            let optimizeMenu = NSMenu(title: "Optimize Image")
            optimizeMenu.autoenablesItems = false
            for preset in ImageOptimizationPreset.allCases
                where optimizeActions.contains(.optimize(preset)) {
                optimizeMenu.addItem(transformMenuItem(
                    title: "\(preset.displayName) (\(preset.rawValue)% quality)",
                    action: .optimize(preset)
                ))
            }
            optimizeItem.toolTip = "Lossy compression that keeps the current JPEG or HEIC format."
            optimizeItem.submenu = optimizeMenu
            transformMenu.addItem(optimizeItem)
        }

        if actions.contains(.stripMetadata) {
            transformMenu.addItem(transformMenuItem(
                title: "Remove Metadata",
                action: .stripMetadata
            ))
        }
        if actions.contains(.extractAudio) {
            transformMenu.addItem(transformMenuItem(
                title: "Extract Audio",
                action: .extractAudio
            ))
        }
        let splitPDFAction = ShelfTransformAction.splitPDF(
            PDFSplitPlan(breaksAfterPages: [])
        )
        if actions.contains(splitPDFAction) {
            transformMenu.addItem(transformMenuItem(
                title: "Split PDF",
                action: splitPDFAction
            ))
        }
        if actions.contains(.mergePDF) {
            transformMenu.addItem(transformMenuItem(
                title: "Merge to PDF",
                action: .mergePDF
            ))
        }
        if actions.contains(.zip) {
            if transformMenu.items.last?.isSeparatorItem == false {
                transformMenu.addItem(.separator())
            }
            transformMenu.addItem(transformMenuItem(
                title: "Compress as ZIP",
                action: .zip
            ))
        }

        transformItem.submenu = transformMenu
        menu.addItem(transformItem)
        menu.addItem(.separator())
    }

    private func transformMenuItem(
        title: String,
        action: ShelfTransformAction
    ) -> NSMenuItem {
        let item = NSMenuItem(
            title: title,
            action: #selector(performTransformMenuAction(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = ShelfTransformActionBox(action)
        return item
    }

    private func arrivalAdoptMenuTitle(for ghost: ArrivalGhost) -> String {
        switch ghost {
        case .summary(_, .expand):
            return "Add All Downloads"
        case let .summary(session, .addAll):
            return "Add All \(session.offers.count) Downloads"
        case .offer:
            return "Add to \(PerchProductIdentity.displayName)"
        }
    }

    /// The Option alternate: the same adoption, leaving the original in place.
    private func arrivalCopyMenuTitle(for ghost: ArrivalGhost) -> String {
        switch ghost {
        case .summary(_, .expand):
            return "Copy All Downloads"
        case let .summary(session, .addAll):
            return "Copy All \(session.offers.count) Downloads"
        case .offer:
            return "Copy to \(PerchProductIdentity.displayName)"
        }
    }

    private func arrivalDismissMenuTitle(for ghost: ArrivalGhost) -> String {
        switch ghost {
        case let .summary(session, _):
            return "Dismiss \(session.offers.count) Downloads"
        case .offer:
            return "Dismiss"
        }
    }

    // MARK: Inline rename

    private func canRenameInline(_ item: StoredItem) -> Bool {
        themeStore.showsLabels && !usesStackedRows && ShelfRenamePolicy.canRename(item.metadata)
    }

    private var renameFont: NSFont {
        let theme = themeStore.theme
        return .systemFont(ofSize: theme.titleSize, weight: NSFont.Weight(theme.titleWeight))
    }

    /// Over the row's title line, mirroring ItemRowView's layout.
    private func renameFieldFrame(for item: StoredItem) -> NSRect? {
        guard let row = rowFrame(of: item) else { return nil }
        let theme = themeStore.theme
        let font = renameFont
        let titleLine = ceil(font.ascender - font.descender + font.leading)
        var stackHeight = titleLine
        if theme.showsSubtitle {
            let subtitle = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
            stackHeight += 2 + ceil(subtitle.ascender - subtitle.descender + subtitle.leading)
        }
        let padding = RowMetrics.labeledRowHorizontalPadding
        let x = row.minX + padding + theme.iconSize + RowMetrics.labeledRowSpacing - 3
        let titleMidY = row.midY - stackHeight / 2 + titleLine / 2
        let height = titleLine + 4
        return NSRect(
            x: x,
            y: titleMidY - height / 2,
            width: max(80, row.maxX - padding + 3 - x),
            height: height
        )
    }

    private func beginRename(_ item: StoredItem) {
        guard renameField == nil,
              store.items.contains(where: { $0.id == item.id }),
              canRenameInline(item),
              let frame = renameFieldFrame(for: item),
              window is ShelfPanel,
              let original = item.metadata.backingFileNames.first
        else { return }

        let text = ShelfRenamePolicy.initialText(
            originalFilename: original,
            suggestedFilename: smartNames.suggestion(for: item.id)?.suggestedFilename
        )
        interaction.renamingItemID = item.id
        interaction.clearSelection()
        edit(text, in: frame, font: renameFont, selecting: ShelfRenamePolicy.stemRange(of: text)) {
            [weak self] in self?.onRenameItem?(item, $0)
        }
        PerchLog.action("started renaming an item")
    }

    /// Edit the shelf's name where it stands. False when the card isn't showing.
    func beginShelfRename() -> Bool {
        guard renameField == nil, window is ShelfPanel, window?.isVisible == true,
              let title = interaction.shelfTitle, title.canRename,
              let frame = shelfRenameFieldFrame
        else { return false }
        interaction.isRenamingShelf = true
        edit(
            title.name,
            in: frame,
            font: RowMetrics.shelfTitleFont,
            alignment: .center,
            selecting: NSRange(location: 0, length: (title.name as NSString).length)
        ) { [weak self] in self?.onRenameShelf?($0) }
        PerchLog.action("started renaming a shelf")
        return true
    }

    private var shelfRenameFieldFrame: NSRect? {
        guard let title = shelfTitleRect else { return nil }
        let font = RowMetrics.shelfTitleFont
        let width = min(max(title.width, 140), bounds.width - RowMetrics.shelfTitleMargin * 2)
        let height = ceil(font.ascender - font.descender + font.leading) + 2
        return NSRect(
            x: bounds.midX - width / 2,
            y: title.midY - height / 2,
            width: width,
            height: height
        )
    }

    /// The card can still resize under the field, as when the grab handle folds away.
    private func keepShelfRenameFieldInPlace() {
        guard interaction.isRenamingShelf, let frame = shelfRenameFieldFrame else { return }
        renameField?.frame = frame
    }

    private func edit(
        _ text: String,
        in frame: NSRect,
        font: NSFont,
        alignment: NSTextAlignment = .natural,
        selecting selection: NSRange,
        commit: @escaping (String) -> Void
    ) {
        guard let panel = window as? ShelfPanel else { return }
        let field = NSTextField(string: text)
        field.font = font
        field.alignment = alignment
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.focusRingType = .exterior
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.frame = frame
        field.delegate = self
        addSubview(field)

        renameField = field
        commitRename = commit

        let frontmost = NSWorkspace.shared.frontmostApplication
        // Not `NSApp.isActive`: it can already be true here for the click that got us here.
        appActiveBeforeRename = frontmost == .current ? nil : frontmost
        panel.allowsKeyForEditing = true
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        panel.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = selection
        renameResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finishRename(commit: true)
            }
        }
    }

    private func finishRename(commit: Bool) {
        guard let field = renameField else { return }
        let save = commitRename
        renameField = nil
        commitRename = nil
        if let renameResignObserver {
            NotificationCenter.default.removeObserver(renameResignObserver)
        }
        renameResignObserver = nil

        let text = field.stringValue
        field.delegate = nil
        field.abortEditing()
        field.removeFromSuperview()
        interaction.renamingItemID = nil
        interaction.isRenamingShelf = false
        (window as? ShelfPanel)?.allowsKeyForEditing = false
        if commit {
            save?(text)
        }
        // Clicking into another app ends the rename too; that app keeps the focus.
        if NSApp.isActive, let previous = appActiveBeforeRename {
            NSApp.yieldActivation(to: previous)
            previous.activate()
        }
        appActiveBeforeRename = nil
        onContextMenuClosed?()
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        guard control === renameField else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            finishRename(commit: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finishRename(commit: false)
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard (notification.object as? NSTextField) === renameField else { return }
        finishRename(commit: true)
    }

    // MARK: NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        // Menu tracking owns the current pointer sequence. Cancel any stale local
        // gesture so the click that dismisses the menu cannot continue it as a drag.
        pendingDeleteItem = nil
        resetDragState()
        isContextMenuOpen = true
    }

    func menuDidClose(_ menu: NSMenu) {
        isContextMenuOpen = false
        onContextMenuClosed?()
    }

    @objc private func updateAction(_ sender: NSMenuItem) {
        Updater.shared.checkForUpdates()
    }

    @objc private func restartAction(_ sender: NSMenuItem) {
        Relauncher.restart()
    }

    @objc private func showSettingsAction(_ sender: NSMenuItem) {
        onShowSettings?()
    }

    @objc private func showShortcutsAction(_ sender: NSMenuItem) {
        onShowShortcuts?()
    }

    @objc private func showTroubleshootingAction(_ sender: NSMenuItem) {
        onShowTroubleshooting?()
    }

    @objc private func showWelcomeAction(_ sender: NSMenuItem) {
        onShowWelcome?()
    }

    @objc private func reportProblemAction(_ sender: NSMenuItem) {
        onReportProblem?()
    }

    @objc private func closeFreeShelfAction(_ sender: NSMenuItem) {
        onCloseFreeShelf?()
    }

    @objc private func toggleLockAction(_ sender: NSMenuItem) {
        onToggleLock?()
    }

    @objc private func deleteMenuAction(_ sender: NSMenuItem) {
        guard let item = menuTargetItem else { return }
        removeWithBounce(actionItems(for: item), returnToOrigin: false)
        menuTargetItem = nil
    }


    @objc private func copyItemsMenuAction(_ sender: NSMenuItem) {
        guard let item = menuTargetItem else { return }
        onCopyItems?(actionItems(for: item))
        menuTargetItem = nil
    }

    @objc private func shareMenuAction(_ sender: NSMenuItem) {
        guard let item = menuTargetItem else { return }
        let anchor = rowFrame(of: item) ?? NSRect(origin: menuPoint, size: .zero).insetBy(dx: -1, dy: -1)
        sharing.show(actionItems(for: item).filter(sharing.canShare), relativeTo: anchor, of: self)
        menuTargetItem = nil
    }

    @objc private func renameMenuAction(_ sender: NSMenuItem) {
        guard let item = menuTargetItem else { return }
        menuTargetItem = nil
        // Let menu tracking finish before the panel takes the keyboard.
        DispatchQueue.main.async { [weak self] in
            self?.beginRename(item)
        }
    }

    @objc private func returnMenuAction(_ sender: NSMenuItem) {
        guard let item = menuTargetItem else { return }
        removeWithBounce(actionItems(for: item), returnToOrigin: true)
        menuTargetItem = nil
    }

    @objc private func fileItemAtSuggestedRouteAction(_ sender: NSMenuItem) {
        guard let item = menuTargetItem else { return }
        onFileItemAtSuggestedRoute?(item)
        menuTargetItem = nil
    }

    @objc private func performTransformMenuAction(_ sender: NSMenuItem) {
        guard let action = (sender.representedObject as? ShelfTransformActionBox)?.action,
              !menuTransformItems.isEmpty else { return }
        let items = menuTransformItems
        menuTransformItems = []
        onPerformTransform?(action, items, ShelfTransformOutputMode.load())
    }

    /// Waving off a route is a local presentation decision — no file moves, nothing to
    /// append to the log — so it is applied straight to the projection.
    @objc private func dismissRouteSuggestionAction(_ sender: NSMenuItem) {
        guard let item = menuTargetItem else { return }
        routeSuggestions.dismiss(item.id)
        menuTargetItem = nil
    }

    @objc private func adoptArrivalMenuAction(_ sender: NSMenuItem) {
        adoptMenuTargetArrival(copying: false)
    }

    @objc private func copyArrivalMenuAction(_ sender: NSMenuItem) {
        adoptMenuTargetArrival(copying: true)
    }

    private func adoptMenuTargetArrival(copying: Bool) {
        guard let ghost = menuTargetArrival else { return }
        switch ghost {
        case let .offer(offer, session):
            _ = onAdoptArrival?(offer, session, copying)
        case let .summary(session, .expand):
            onExpandArrivalSession?(session)
        case let .summary(session, .addAll):
            _ = onAdoptArrivalSession?(session, copying)
        }
        menuTargetArrival = nil
    }

    @objc private func dismissArrivalMenuAction(_ sender: NSMenuItem) {
        guard let ghost = menuTargetArrival else { return }
        onDismissArrival?(ghost)
        menuTargetArrival = nil
    }

}

private extension NSFont.Weight {
    init(_ weight: Font.Weight) {
        switch weight {
        case .ultraLight: self = .ultraLight
        case .thin: self = .thin
        case .light: self = .light
        case .medium: self = .medium
        case .semibold: self = .semibold
        case .bold: self = .bold
        case .heavy: self = .heavy
        case .black: self = .black
        default: self = .regular
        }
    }
}
