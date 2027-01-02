import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The shelves that aren't open, tucked under the card, and the round button on the card's
/// bottom edge. Both are windows of their own that follow the card, so the card's window
/// stays exactly the card.
@MainActor
final class ShelfPileController {
    var shelves: () -> [ShelfPileEntry] = { [] }
    var button: () -> ShelfTitle.Button? = { nil }
    /// Whether the pointer is on the card, the pile or the button.
    var isHovered: () -> Bool = { false }
    /// Which way a narrow card's list grows.
    var side: () -> ShelfPileLayout.Side = { .center }
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    /// What is free of menu bar and Dock around the card.
    lazy var screen: (NSRect) -> NSRect = { [weak self] card in
        let visible = (self?.card.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        return visible.intersects(card) ? visible : card.insetBy(dx: -600, dy: -600)
    }

    /// Nil opens the main shelf.
    var onOpen: (UUID?) -> Void = { _ in }
    var onRename: (UUID, String) -> Void = { _, _ in }
    var onDelete: (UUID) -> Void = { _ in }
    /// The second click of a double-click that opened a shelf.
    var onRenameOpenShelf: () -> Void = {}
    var onButton: (ShelfTitle.Button) -> Void = { _ in }
    /// True when the scroll was a swipe.
    var onScroll: (NSEvent) -> Bool = { _ in false }
    var onPointerEntered: () -> Void = {}
    /// The pointer left one of the windows, or the pile let go of it.
    var onPointerLeft: () -> Void = {}
    /// The pile no longer holds the shelf open.
    var onLetGo: () -> Void = {}

    let pilePanel = ShelfPanel(contentRect: .zero)
    let pileView: ShelfPileHostView
    private static let buttonSize: CGFloat = 38
    let buttonPanel = ShelfPanel(contentRect: NSRect(x: 0, y: 0, width: buttonSize, height: buttonSize))
    private let buttonView: ShelfRoundButtonHostView
    private let card: NSWindow
    private let themeStore: ThemeStore
    private let thumbnails: ThumbnailStore
    private let model = ShelfPileModel()
    private let rename = InlineRename()
    private var cardObservers: [NSObjectProtocol] = []

    private(set) var entries: [ShelfPileEntry] = []
    private(set) var layout = ShelfPileLayout(
        count: 0, card: .zero, cornerRadius: 0, screen: .zero, side: .center
    )
    private(set) var isSpread = false
    /// Folding back together, during which the window still has the list's size.
    private var isFolding = false
    private var foldTask: Task<Void, Never>?
    private var scrolled: CGFloat = 0
    private var escapeKey: GlobalHotKey?

    private var phase = ShelfMouseEventPolicy.PanelPhase.hidden
    private var isPeeking = false
    private var isDragActive = false
    /// Where the card rests while a swipe pulls on it.
    private var restingCard: NSRect?
    /// While the card moves within its window, these windows have room to move as well.
    private var isFollowing = false
    private var followingEnd: Task<Void, Never>?
    private static let motionKey = "perch.card.motion"

    /// Where the card was when a click or swipe made it smaller. Until the pointer leaves
    /// that spot, it still counts as being on the card.
    private struct Hold {
        let frame: NSRect
        let pointer: NSPoint
        let since: TimeInterval
        /// Also takes the pointer's scrolls there, so a swipe can follow a swipe.
        var catchesScrolls: Bool
    }
    private var hold: Hold?
    private var pointerWatch: Task<Void, Never>?

    private enum Target: Equatable {
        case edges
        case shelf(Int)
        case pencil(Int)
        case trash(Int)
        case elsewhere
    }
    private var pressed: Target?
    private var openedByLastClick = false
    private var isAskingToDelete = false
    /// The answer was given away from the list, which waits this long for the pointer.
    private var waitsForPointerUntil: TimeInterval?

    init(card: NSWindow, themeStore: ThemeStore, thumbnails: ThumbnailStore) {
        self.card = card
        self.themeStore = themeStore
        self.thumbnails = thumbnails
        pileView = ShelfPileHostView(
            content: ShelfPileView(model: model, themeStore: themeStore, thumbnails: thumbnails)
        )
        buttonView = ShelfRoundButtonHostView()
        pilePanel.contentView = pileView
        buttonPanel.contentView = buttonView

        pileView.field = { [weak self] in self?.rename.field }
        pileView.onPress = { [weak self] in self?.press(at: $0, clickCount: $1) }
        pileView.onRelease = { [weak self] in self?.release(at: $0) }
        pileView.onMove = { [weak self] in self?.hover(at: $0) }
        pileView.onScroll = { [weak self] in self?.scroll($0) }
        buttonView.onClick = { [weak self] in self?.pressButton() }
        buttonView.onMove = { [weak self] in
            guard let self else { return }
            $0 ? self.onPointerEntered() : self.onPointerLeft()
        }
        buttonView.onScroll = { [weak self] in _ = self?.onScroll($0) }
        rename.didFinish = { [weak self] in self?.onLetGo() }

        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            cardObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: card, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
        }
        applyMousePolicy()
    }

    func close() {
        cardObservers.forEach(NotificationCenter.default.removeObserver)
        cardObservers = []
        foldTask?.cancel()
        followingEnd?.cancel()
        pointerWatch?.cancel()
        setCatchesEscape(false)
        for panel in [pilePanel, buttonPanel] {
            card.removeChildWindow(panel)
            panel.close()
        }
    }

    // MARK: State

    private var closedShelves: [ShelfPileEntry] { entries.filter { !$0.isOpen } }
    private var isCardUp: Bool { phase == .revealed || phase == .revealing }
    private var cardFrame: NSRect { restingCard ?? card.frame }

    var isPileOnScreen: Bool { isCardUp && !model.shelves.isEmpty }
    /// At rest, the shelves are out of sight behind the card.
    private var showsEdges: Bool {
        isPileOnScreen && (isHovered() || isSpread || restingCard != nil || hold != nil)
    }
    var holdsShelfOpen: Bool { rename.field != nil || isAskingToDelete || waitsForPointerUntil != nil }
    var showsButton: Bool {
        phase == .revealed && !isPeeking && !isSpread && !isDragActive && button() != nil
    }

    var hoveredShelf: UUID? { model.shelves.first { $0.id == model.hoveredID }?.shelfID }

    /// How many edges show whenever the card is up.
    var closedCount: Int { closedShelves.count }

    /// Everywhere the pointer counts as being on the shelf without being on the card.
    var occupiedFrames: [NSRect] {
        guard isCardUp else { return [] }
        return (showsEdges ? [pilePanel.frame] : [])
            + (showsButton ? [buttonPanel.frame] : [])
            + (hold.map { [$0.frame] } ?? [])
    }

    func reload() {
        entries = shelves()
        model.shelves = closedShelves
        if model.shelves.isEmpty { setSpread(false) }
        place()
        refreshButton()
    }

    /// Follow the card's own appearing and disappearing.
    func cardPhaseDidChange(_ phase: ShelfMouseEventPolicy.PanelPhase, isPeeking: Bool) {
        let wasUp = isCardUp
        if self.phase == .hiding, phase != .hiding { stopFollowing() }
        self.phase = phase
        self.isPeeking = isPeeking
        let opacity = isPeeking ? ShelfWindowController.peekOpacity : 1
        switch phase {
        case .hidden:
            fold()
            hold = nil
            pilePanel.alphaValue = 0
        case .hiding:
            fold()
            hold = nil
            fade(to: 0, over: ShelfWindowController.hideDuration, timing: ShelfWindowController.hideCurve)
        case .revealing:
            pilePanel.alphaValue = 0
            // The card is ordered in right after this, and can't take anything along before.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.phase == .revealing else { return }
                self.place()
                self.fade(to: opacity, over: ShelfWindowController.revealDuration)
            }
        case .revealed:
            if wasUp { fade(to: opacity, over: 0.12) } else { pilePanel.alphaValue = opacity }
        }
        applyMousePolicy()
        if phase != .revealing { place() }
        refreshButton()
    }

    private func fade(to opacity: CGFloat, over duration: TimeInterval, timing: CAMediaTimingFunction? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            if let timing { context.timingFunction = timing }
            pilePanel.animator().alphaValue = opacity
        }
    }

    // MARK: Moving with the card

    func follow(_ motion: ShelfCardMotion) {
        guard pilePanel.isVisible || buttonPanel.isVisible else { return }
        isFollowing = true
        if pilePanel.isVisible {
            pilePanel.setFrame(pilePanel.frame.union(card.frame), display: false)
            model.geometry.window = pilePanel.frame
        }
        placeButton()
        applyMousePolicy()

        for panel in [pilePanel, buttonPanel] where panel.isVisible {
            guard let view = panel.contentView, let layer = view.layer else { continue }
            view.layoutSubtreeIfNeeded()
            // A view's layer moves in its window's coordinates, whichever way up the view is.
            let card = panel.convertFromScreen(card.frame)
            let start = layer.presentation()?.transform ?? CATransform3DIdentity
            motion.move(layer, card: card, from: start, key: Self.motionKey)
        }
        if let timing = motion.fade {
            fade(to: 0, over: ShelfWindowController.hideDuration, timing: timing)
        }

        followingEnd?.cancel()
        guard let duration = motion.duration else { return }
        followingEnd = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, !Task.isCancelled else { return }
            self.isFollowing = false
            self.place()
        }
    }

    private func stopFollowing() {
        followingEnd?.cancel()
        isFollowing = false
        for panel in [pilePanel, buttonPanel] {
            panel.contentView?.layer?.removeAnimation(forKey: Self.motionKey)
        }
    }

    /// A drag belongs to whatever is under it, not to the pile.
    func setDragActive(_ active: Bool) {
        guard isDragActive != active else { return }
        isDragActive = active
        if active { setSpread(false) }
        applyMousePolicy()
        refreshButton()
    }

    private func applyMousePolicy() {
        let ignores = phase != .revealed || isPeeking || isDragActive
        pilePanel.ignoresMouseEvents = ignores || !showsEdges
        // With room to move, the button's window also covers part of the card.
        buttonPanel.ignoresMouseEvents = ignores || !showsButton || isFollowing
    }

    // MARK: Placement

    /// The card is being pulled sideways, or was let go. The pile stays where it is.
    func setRestingCard(_ frame: NSRect?) {
        restingCard = frame
        place()
    }

    func holdPointer(at frame: NSRect, catchesScrolls: Bool) {
        guard frame.contains(pointer()) else { return }
        hold = Hold(
            frame: frame,
            pointer: pointer(),
            since: ProcessInfo.processInfo.systemUptime,
            catchesScrolls: catchesScrolls
        )
        place()
        watchPointer()
    }

    private func place() {
        let theme = themeStore.theme
        let card = cardFrame
        layout = ShelfPileLayout(
            count: model.shelves.count,
            card: card,
            cornerRadius: theme.cardCornerRadius,
            screen: screen(card),
            side: side(),
            scrolled: scrolled
        )
        placeButton()
        refreshEdges()
        guard isPileOnScreen else {
            if pilePanel.isVisible, phase != .hiding { takeDown(pilePanel) }
            return
        }

        let isWide = isSpread || isFolding
        var window = isWide ? layout.restingWindow.union(layout.spreadWindow) : layout.restingWindow
        if let hold, hold.catchesScrolls { window = window.union(hold.frame) }
        if isFollowing { window = window.union(card) }
        var tucked = layout.tucked
        if restingCard != nil {
            // The pulled card uncovers more of them than their edges.
            window = window.union(card)
            for index in tucked.indices { tucked[index].size.height = card.height }
        }
        pilePanel.setFrame(window, display: false)
        model.geometry = ShelfPileModel.Geometry(
            window: window,
            tucked: tucked,
            spread: layout.spread,
            card: self.card.frame,
            cardCornerRadius: theme.cardCornerRadius,
            list: layout.spreadWindow,
            hiddenAbove: layout.offset,
            hiddenBelow: layout.maxScroll - layout.offset
        )
        putUp(pilePanel, .below)
    }

    private func putUp(_ panel: NSPanel, _ order: NSWindow.OrderingMode) {
        guard card.isVisible else { return }
        let isAttached = card.childWindows?.contains(panel) == true
        if panel === pilePanel, restingCard != nil {
            // Attached, it would move along with the card.
            guard isAttached else { return }
            card.removeChildWindow(panel)
            panel.order(order, relativeTo: card.windowNumber)
            return
        }
        if isAttached, panel.isVisible { return }
        if isAttached { card.removeChildWindow(panel) }
        card.addChildWindow(panel, ordered: order)
    }

    private func takeDown(_ panel: NSPanel) {
        card.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    // MARK: Spreading

    func setSpread(_ spread: Bool) {
        guard spread != isSpread, !spread || (isPileOnScreen && !isDragActive) else { return }
        rename.finish(keepingName: true)
        foldTask?.cancel()
        isSpread = spread
        isFolding = !spread
        setCatchesEscape(spread)
        if spread {
            scrolled = 0
            entries = shelves()
            model.shelves = closedShelves
            model.showsPreviews = true
            PerchLog.action("spread the pile, \(model.shelves.count) shelf(s)")
        } else {
            model.hoveredID = nil
            waitsForPointerUntil = nil
            foldTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled else { return }
                self.isFolding = false
                self.place()
                self.onPointerLeft()
            }
        }
        place()
        model.isSpread = spread
        refreshButton()
        if spread { watchPointer() }
    }

    var catchesEscape: Bool { escapeKey != nil }

    func pressEscape() {
        if rename.field != nil {
            rename.finish(keepingName: false)
        } else {
            setSpread(false)
        }
    }

    /// Perch doesn't have the keyboard, so Escape is a hotkey for as long as the list is up.
    private func setCatchesEscape(_ catches: Bool) {
        escapeKey?.invalidate()
        escapeKey = catches ? GlobalHotKey(
            keyCode: UInt32(kVK_Escape), carbonModifiers: 0, name: "Escape",
            action: { [weak self] in MainActor.assumeIsolated { self?.pressEscape() } }
        ) : nil
    }

    /// Without the animation, for a card that is going away.
    private func fold() {
        setSpread(false)
        foldTask?.cancel()
        isFolding = false
    }

    /// The pile's windows come and go under a still pointer, which tracking areas miss.
    private func watchPointer() {
        pointerWatch?.cancel()
        pointerWatch = Task { @MainActor [weak self] in
            var awaySince: TimeInterval?
            while !Task.isCancelled {
                let isUrgent = self?.isSpread == true || self?.hold?.catchesScrolls == true
                try? await Task.sleep(for: .milliseconds(isUrgent ? 50 : 150))
                guard let self, !Task.isCancelled, self.isSpread || self.hold != nil else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let point = self.pointer()
                self.updateHold(at: point, now: now)

                let isAway = !self.isOnShelf(point)
                if let until = self.waitsForPointerUntil, !isAway || now > until {
                    self.waitsForPointerUntil = nil
                    self.onLetGo()
                }
                if self.isSpread, isAway, !self.holdsShelfOpen {
                    let since = awaySince ?? now
                    awaySince = since
                    if now - since > 0.3 { self.setSpread(false) }
                } else {
                    awaySince = nil
                }
            }
        }
    }

    private func isOnShelf(_ point: NSPoint) -> Bool {
        cardFrame.union(pilePanel.frame).contains(point)
    }

    private func updateHold(at point: NSPoint, now: TimeInterval) {
        guard let hold else { return }
        if !hold.frame.contains(point) {
            self.hold = nil
            place()
            onPointerLeft()
        } else if hold.catchesScrolls,
                  hypot(point.x - hold.pointer.x, point.y - hold.pointer.y) > 8 || now - hold.since > 2 {
            letGoOfScrolls()
        } else if now - hold.since > 0.6, card.frame.contains(point) {
            // The card has settled under the pointer and can tell for itself.
            self.hold = nil
            place()
        }
    }

    private func letGoOfScrolls() {
        hold?.catchesScrolls = false
        place()
    }

    // MARK: Clicks

    private func target(at point: NSPoint) -> Target {
        guard isSpread else {
            return layout.tucked.contains { $0.contains(point) } ? .edges : .elsewhere
        }
        guard layout.spreadWindow.contains(point),
              let index = layout.spread.firstIndex(where: { $0.contains(point) }) else { return .elsewhere }
        let row = layout.spread[index]
        guard model.shelves[index].shelfID != nil else { return .shelf(index) }
        if ShelfPileLayout.pencil(in: row).contains(point) { return .pencil(index) }
        return ShelfPileLayout.trash(in: row).contains(point) ? .trash(index) : .shelf(index)
    }

    private func press(at point: NSPoint, clickCount: Int) {
        pressed = nil
        if rename.field != nil {
            rename.finish(keepingName: true)
            return
        }
        if clickCount > 1 {
            if openedByLastClick { onRenameOpenShelf() }
            openedByLastClick = false
            return
        }
        openedByLastClick = false
        pressed = target(at: point)
        if hold?.catchesScrolls == true { letGoOfScrolls() }
    }

    private func release(at point: NSPoint) {
        guard let pressed, pressed == target(at: point) else { return }
        self.pressed = nil
        switch pressed {
        case .edges: setSpread(true)
        case .elsewhere: setSpread(false)
        case let .pencil(index): beginRename(index)
        case let .trash(index): askToDelete(index)
        case let .shelf(index):
            let shelf = model.shelves[index]
            setSpread(false)
            openedByLastClick = true
            onOpen(shelf.shelfID)
        }
    }

    private func hover(at point: NSPoint?) {
        guard let point else {
            model.hoveredID = nil
            onPointerLeft()
            return
        }
        onPointerEntered()
        let target = target(at: point)
        let hovered: String? = switch target {
        case .edges: model.shelves.first?.id
        case let .shelf(index), let .pencil(index), let .trash(index): model.shelves[index].id
        case .elsewhere: nil
        }
        if model.hoveredID != hovered { model.hoveredID = hovered }
        let action: ShelfPileModel.Action? = switch target {
        case .pencil: .rename
        case .trash: .delete
        default: nil
        }
        if model.hoveredAction != action { model.hoveredAction = action }
    }

    private func scroll(_ event: NSEvent) {
        guard !onScroll(event), isSpread, layout.maxScroll > 0 else { return }
        rename.finish(keepingName: true)
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        scrolled = min(max(layout.offset - event.scrollingDeltaY * scale, 0), layout.maxScroll)
        place()
        hover(at: pointer())
    }

    private func askToDelete(_ index: Int) {
        guard let id = model.shelves[index].shelfID else { return }
        isAskingToDelete = true
        setCatchesEscape(false)
        onDelete(id)
        isAskingToDelete = false
        guard isSpread else { return onLetGo() }
        setCatchesEscape(true)
        if isOnShelf(pointer()) {
            onLetGo()
        } else {
            waitsForPointerUntil = ProcessInfo.processInfo.systemUptime + 3
        }
    }

    private func beginRename(_ index: Int) {
        let shelf = model.shelves[index]
        guard let id = shelf.shelfID else { return }
        let row = pileView.convert(pilePanel.convertFromScreen(layout.spread[index]), from: nil)
        let font = ShelfPileView.nameFont
        let height = ceil(font.ascender - font.descender + font.leading) + 4
        // The field pads its text by 2 points, which lines it up with the name.
        let x = row.minX + ShelfPileLayout.nameInset(previews: shelf.previews.count) - 2
        model.renamingID = shelf.id
        rename.begin(
            shelf.name,
            in: pileView,
            frame: NSRect(
                x: x,
                y: row.midY - height / 2,
                width: ShelfPileLayout.pencil(in: row).minX - 4 - x,
                height: height
            ),
            font: font,
            selecting: NSRange(location: 0, length: (shelf.name as NSString).length),
            willCommit: { [weak self] in self?.model.renamingID = nil },
            commit: { [weak self] in self?.onRename(id, $0) }
        )
        PerchLog.action("started renaming a shelf in the pile")
    }

    func hoverDidChange() {
        refreshEdges()
        refreshButton()
    }

    private func refreshEdges() {
        // They leave along with the card, rather than going back behind it.
        if phase != .hiding, model.showsEdges != showsEdges { model.showsEdges = showsEdges }
        applyMousePolicy()
    }

    // MARK: Button

    func refreshButton() {
        let shows = showsButton
        if shows, let action = button() { buttonView.model.action = action }
        guard buttonView.model.isShown != shows else { return }
        buttonView.model.isShown = shows
        applyMousePolicy()
        if shows {
            placeButton()
            putUp(buttonPanel, .above)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, !self.buttonView.model.isShown else { return }
                self.takeDown(self.buttonPanel)
            }
        }
    }

    private func placeButton() {
        let card = card.frame, size = Self.buttonSize
        let floor = (self.card.screen?.frame.minY).map { $0 < card.minY ? $0 : -.infinity } ?? -.infinity
        let frame = NSRect(
            x: card.midX - size / 2, y: max(card.minY - 9 - size / 2, floor), width: size, height: size
        )
        // The same amount above and below leaves the button where it is.
        buttonPanel.setFrame(isFollowing ? frame.insetBy(dx: 0, dy: -card.height / 3) : frame, display: false)
    }

    private func pressButton() {
        guard showsButton, let action = button() else { return }
        onButton(action)
        refreshButton()
    }
}

/// Takes the pile's clicks, which SwiftUI doesn't reliably get in a panel that never
/// becomes key.
final class ShelfPileHostView: NSView {
    /// Points are on the screen.
    var onPress: (NSPoint, Int) -> Void = { _, _ in }
    var onRelease: (NSPoint) -> Void = { _ in }
    /// Nil once the pointer has left.
    var onMove: (NSPoint?) -> Void = { _ in }
    var onScroll: (NSEvent) -> Void = { _ in }
    var field: () -> NSTextField? = { nil }

    init(content: ShelfPileView) {
        super.init(frame: .zero)
        pin(NSHostingView(rootView: content))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = superview.map { convert(point, from: $0) } ?? point
        if let field = field(), field.frame.contains(local) {
            return field.hitTest(local) ?? field
        }
        return bounds.contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackWholeView([.mouseMoved, .mouseEnteredAndExited])
    }

    override func mouseEntered(with event: NSEvent) { onMove(screenPoint(event)) }
    override func mouseMoved(with event: NSEvent) { onMove(screenPoint(event)) }
    override func mouseExited(with event: NSEvent) { onMove(nil) }
    override func mouseDown(with event: NSEvent) { onPress(screenPoint(event), event.clickCount) }
    override func mouseUp(with event: NSEvent) { onRelease(screenPoint(event)) }
    override func scrollWheel(with event: NSEvent) { onScroll(event) }
}

private final class ShelfRoundButtonHostView: NSView {
    let model = ShelfRoundButton.Model()
    var onClick: () -> Void = {}
    /// Whether the pointer came or went.
    var onMove: (Bool) -> Void = { _ in }
    var onScroll: (NSEvent) -> Void = { _ in }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 38))
        pin(NSHostingView(rootView: ShelfRoundButton(model: model)))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackWholeView([.mouseEnteredAndExited])
    }

    override func mouseEntered(with event: NSEvent) {
        model.isHovered = true
        onMove(true)
    }

    override func mouseExited(with event: NSEvent) {
        model.isHovered = false
        onMove(false)
    }

    override func mouseDown(with event: NSEvent) {
        model.isPressed = event.clickCount == 1
    }

    override func mouseUp(with event: NSEvent) {
        guard model.isPressed else { return }
        model.isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func scrollWheel(with event: NSEvent) { onScroll(event) }

    override func accessibilityLabel() -> String? {
        model.action == .main ? "Back to Default Shelf" : "New Shelf"
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }
}

private extension NSView {
    func pin<Content: View>(_ hosting: NSHostingView<Content>) {
        wantsLayer = true
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    func trackWholeView(_ options: NSTrackingArea.Options) {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: options.union([.activeAlways, .inVisibleRect]), owner: self, userInfo: nil
        ))
    }

    func screenPoint(_ event: NSEvent) -> NSPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
    }
}
