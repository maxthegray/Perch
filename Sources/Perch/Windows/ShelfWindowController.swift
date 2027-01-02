import AppKit
import QuartzCore

/// A movement of the card that the windows around it make too.
struct ShelfCardMotion {
    /// Until the card is as good as back in place. Nil when it is leaving.
    let duration: TimeInterval?
    /// How the card fades on the way out.
    var fade: CAMediaTimingFunction?
    /// For a layer whose window has the card in the given rect, starting from a transform.
    private let animation: (CALayer, CGRect, CATransform3D) -> CAAnimation
    /// Shared, or windows drawn a moment apart would stay that much out of step.
    private let begin = CACurrentMediaTime()

    init(
        duration: TimeInterval?,
        fade: CAMediaTimingFunction? = nil,
        animation: @escaping (CALayer, CGRect, CATransform3D) -> CAAnimation
    ) {
        (self.duration, self.fade, self.animation) = (duration, fade, animation)
    }

    func move(_ layer: CALayer, card: CGRect, from start: CATransform3D, key: String) {
        let animation = animation(layer, card, start)
        animation.beginTime = layer.convertTime(begin, from: nil)
        layer.add(animation, forKey: key)
    }
}

/// Reveals / hides / animates the shelf panel and persists its frame.
///
/// Edge shelves fade in place, with a directional slide for the shelving gesture;
/// the cursor-summoned shelf adds a small center-scale pop.
@MainActor
final class ShelfWindowController {
    let panel: ShelfPanel
    private static let transformKey = "perch.reveal.transform"
    private static let shelvingPulseKey = "perch.shelving.pulse"
    private static let shelvingPulseDuration: CFTimeInterval = 0.56
    private static let shelvingPulseDistance: CGFloat = 10
    private static let tuckWarningKey = "perch.tuck.warning"

    // Internal rather than private so the first-run card copies (`ShelfGhostCardWindow`)
    // can move on the shelf's own timing instead of a second set of numbers that would
    // drift away from these.
    static let revealDuration: CFTimeInterval = 0.30
    static let hideDuration: CFTimeInterval = 0.18
    /// A quick dip around a live edge handoff. The panel moves only while fully
    /// transparent, so switching docks reads as a cross-fade rather than a teleport.
    private static let edgeHandoffFadeOutDuration: CFTimeInterval = 0.07
    private static let edgeHandoffFadeInDuration: CFTimeInterval = 0.11
    /// Smooth quint-style decel for the entrance; a gentle ease-in for the exit.
    static let revealCurve = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
    static let hideCurve = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.7, 0.2)
    /// A slightly punchier scale for the cursor-summon pop (no directional travel).
    private static let freeStartScale: CGFloat = 0.9

    private var revealedFrame: NSRect
    /// Invalidates completion of an older frame animation when a newer resize wins.
    /// AppKit can let an already-running `animator().setFrame` reach its old target even
    /// after a direct resize, so stale completions must restore the newest target.
    private var resizeGeneration: UInt = 0
    /// The generation of the newest *animated* resize still in flight, if any. A stale
    /// completion must only reassert the target when no newer animation is running —
    /// otherwise it snaps the window to the final frame mid-animation (two removals in
    /// quick succession made the second shrink visibly teleport).
    private var animatingResizeGeneration: UInt?
    /// Invalidates a hide completion when a newer reveal wins. Without this, opening
    /// the shelf while its fade-out is still finishing can leave AppKit reporting a
    /// visible panel whose stale completion has nevertheless ordered it out.
    private var visibilityGeneration: UInt = 0
    /// A reveal that is still legitimately fading in. Pointer-entry and content
    /// changes can ask to "ensure" the already-visible panel during this interval; that
    /// must not remove the transform or jump alpha to one and cut the entrance short.
    private var activeRevealGeneration: UInt?
    private var edge: ShelfEdge = .right
    /// When true, hide scales about the card's center (the cursor-summoned shelf's pop).
    var usesFreeAnimation = false

    /// How visible a peeking shelf is: there to be seen, plainly not yet in the way.
    static let peekOpacity: CGFloat = 0.4
    /// A hover peek: drawn faded and transparent to the pointer, so a pass along the edge
    /// never takes a click from the app underneath. Faded through the content view, so
    /// the window's own reveal and hide fades run unchanged on top of it.
    private(set) var isPeeking = false

    func setPeeking(_ peeking: Bool) {
        guard peeking != isPeeking else { return }
        isPeeking = peeking
        if !peeking, panel.isVisible {
            PerchLog.action("shelf turned solid")
        }
        applyMouseEventPolicy()
        onPhaseChange?(phase, peeking)
        guard let content = panel.contentView else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = peeking ? 0.12 : 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            content.animator().alphaValue = peeking ? Self.peekOpacity : 1
        }
    }

    /// A reveal that is not a peek must never inherit a faded content view from a peek
    /// whose hide was superseded before it could reset it.
    private func syncPeekOpacity() {
        panel.contentView?.alphaValue = isPeeking ? Self.peekOpacity : 1
    }

    /// Where the panel is in its reveal/hide cycle, which is what decides whether it may
    /// take mouse events. Every transition below sets it, and the same generation guards
    /// that protect the animations protect this: a superseded fade's completion is
    /// dropped, so it can never leave the flag describing a state the panel has left.
    private var phase: ShelfMouseEventPolicy.PanelPhase = .hidden {
        didSet {
            applyMouseEventPolicy()
            onPhaseChange?(phase, isPeeking)
        }
    }
    /// For what comes and goes with the card. The Bool says whether it is a hover peek.
    var onPhaseChange: ((ShelfMouseEventPolicy.PanelPhase, Bool) -> Void)?
    /// Before the card is shown, hidden, moved or resized.
    var willPlaceCard: () -> Void = {}
    /// The card itself is moving within its window, which stays where it is.
    var onMotion: (ShelfCardMotion) -> Void = { _ in }
    var isResizing: Bool { animatingResizeGeneration != nil }
    var isFullyRevealed: Bool { phase == .revealed }

    /// Whether a system drag is in flight, set by the controller from its global drag
    /// state. A drag has to be able to reach the card the moment it is ordered in, since
    /// the drop routinely lands inside the fade-in.
    var dragSessionActive = false {
        didSet { applyMouseEventPolicy() }
    }

    init(panel: ShelfPanel) {
        self.panel = panel
        revealedFrame = panel.frame
        applyMouseEventPolicy()
    }

    /// A panel that looks absent must also *be* absent to the pointer. AppKit hit-tests a
    /// window on its frame and `isHidden` alone — alpha plays no part — so without this a
    /// card ordered in at alpha 0, or one whose 0.18s fade-out has not yet reached its
    /// `orderOut`, eats every click in its frame and the app below never sees them.
    private func applyMouseEventPolicy() {
        panel.ignoresMouseEvents = !ShelfMouseEventPolicy.panelAcceptsMouseEvents(
            phase: phase,
            dragActive: dragSessionActive
        ) || (isPeeking && !dragSessionActive)
    }

    func reveal(animated: Bool) {
        reveal(animated: animated, targetFrame: revealedFrame, edge: edge)
    }

    /// Reassert the model presentation of a panel that AppKit already calls visible.
    /// `isVisible` alone is not a sufficient invariant: a superseded fade/menu-tracking
    /// sequence can leave the window ordered or rendered inconsistently while the flag
    /// remains true. This is intentionally frame-neutral so a correctly positioned
    /// free shelf is never moved by a recovery check.
    func ensurePresented() {
        if activeRevealGeneration != nil {
            panel.orderFrontRegardless()
            return
        }
        visibilityGeneration &+= 1
        panel.contentView?.layer?.removeAnimation(forKey: Self.transformKey)
        panel.alphaValue = 1
        syncPeekOpacity()
        panel.orderFrontRegardless()
        phase = .revealed
        healContentViewShear()
    }

    /// Reveal at a specific frame, optionally sliding the content in from its edge.
    func reveal(animated: Bool, targetFrame: NSRect, edge: ShelfEdge, slidingFromEdge: Bool = false) {
        willPlaceCard()
        visibilityGeneration &+= 1
        let generation = visibilityGeneration
        usesFreeAnimation = false
        self.edge = edge
        revealedFrame = targetFrame
        panel.setFrame(targetFrame, display: false)
        panel.contentView?.layer?.removeAnimation(forKey: Self.transformKey)
        syncPeekOpacity()

        guard animated else {
            activeRevealGeneration = nil
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            phase = .revealed
            return
        }

        activeRevealGeneration = generation
        panel.alphaValue = 0
        // Set before ordering in, so the window never spends a moment in the hit-test
        // tree while it is still invisible.
        phase = .revealing
        panel.orderFrontRegardless()
        if slidingFromEdge, let layer = panel.contentView?.layer {
            let transform = CABasicAnimation(keyPath: "transform")
            transform.fromValue = NSValue(caTransform3D: shelvingTransform(for: layer))
            transform.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            transform.duration = Self.revealDuration
            transform.timingFunction = Self.revealCurve
            layer.add(transform, forKey: Self.transformKey)
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.revealDuration
            context.timingFunction = Self.revealCurve
            panel.animator().alphaValue = 1
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.activeRevealGeneration == generation else {
                    return
                }
                self.activeRevealGeneration = nil
                self.phase = .revealed
            }
        }
    }

    /// Reveal a cursor-summoned shelf: the window lands at `targetFrame` immediately and
    /// the content layer scales up + fades in from the card's center (no edge to slide
    /// from).
    func revealFromCursor(animated: Bool, targetFrame: NSRect) {
        willPlaceCard()
        visibilityGeneration &+= 1
        let generation = visibilityGeneration
        usesFreeAnimation = true
        revealedFrame = targetFrame
        panel.setFrame(targetFrame, display: false)
        isPeeking = false
        syncPeekOpacity()

        guard animated, let layer = panel.contentView?.layer else {
            activeRevealGeneration = nil
            panel.contentView?.layer?.removeAnimation(forKey: Self.transformKey)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            phase = .revealed
            return
        }

        activeRevealGeneration = generation
        panel.alphaValue = 0
        phase = .revealing
        panel.orderFrontRegardless()

        let transform = CABasicAnimation(keyPath: "transform")
        transform.fromValue = NSValue(caTransform3D: Self.centerScaleTransform(in: layer.bounds))
        transform.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        transform.duration = Self.revealDuration
        transform.timingFunction = Self.revealCurve
        layer.add(transform, forKey: Self.transformKey)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.revealDuration
            context.timingFunction = Self.revealCurve
            panel.animator().alphaValue = 1
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.activeRevealGeneration == generation else {
                    return
                }
                self.activeRevealGeneration = nil
                self.phase = .revealed
            }
        }
    }

    /// Cross-fade an already-visible shelf from one enabled dock to another.
    /// Repeated midpoint crossings supersede older handoffs through `visibilityGeneration`.
    func retargetAcrossEdges(to targetFrame: NSRect, edge: ShelfEdge) {
        willPlaceCard()
        visibilityGeneration &+= 1
        let generation = visibilityGeneration
        resizeGeneration &+= 1
        usesFreeAnimation = false
        self.edge = edge
        revealedFrame = targetFrame
        activeRevealGeneration = generation
        panel.contentView?.layer?.removeAnimation(forKey: Self.transformKey)
        phase = .revealing
        panel.orderFrontRegardless()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.edgeHandoffFadeOutDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.visibilityGeneration == generation else { return }
                self.panel.setFrame(targetFrame, display: false)
                self.healContentViewShear()

                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Self.edgeHandoffFadeInDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    self.panel.animator().alphaValue = 1
                } completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.visibilityGeneration == generation else { return }
                        self.activeRevealGeneration = nil
                        self.phase = .revealed
                    }
                }
            }
        }
    }

    private func shelvingTransform(for layer: CALayer) -> CATransform3D {
        let distance = edge == .notch ? layer.bounds.height : layer.bounds.width
        return Self.translation(toward: edge, by: distance)
    }

    private static func translation(toward edge: ShelfEdge, by distance: CGFloat) -> CATransform3D {
        switch edge {
        case .left: return CATransform3DMakeTranslation(-distance, 0, 0)
        case .right: return CATransform3DMakeTranslation(distance, 0, 0)
        case .notch:
            return CATransform3DMakeTranslation(0, distance, 0)
        }
    }

    /// Nudge the card toward its wall twice, warning that holding on will tuck it away.
    /// Returns how long the pulse runs.
    @discardableResult
    func pulseTowardEdge() -> TimeInterval {
        guard !usesFreeAnimation, let layer = panel.contentView?.layer else { return 0 }
        let rest = NSValue(caTransform3D: CATransform3DIdentity)
        let nudged = NSValue(caTransform3D: Self.translation(toward: edge, by: Self.shelvingPulseDistance))
        let pulse = CAKeyframeAnimation(keyPath: "transform")
        pulse.values = [rest, nudged, rest, nudged, rest]
        pulse.keyTimes = [0, 0.25, 0.5, 0.75, 1]
        pulse.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 4)
        pulse.duration = Self.shelvingPulseDuration
        layer.add(pulse, forKey: Self.shelvingPulseKey)
        return Self.shelvingPulseDuration
    }

    /// One click toward a triple-click pop: the card bounces, deeper on the second click.
    func pressTowardPutAway(clickCount: Int) {
        guard panel.isVisible, phase != .hiding, let layer = panel.contentView?.layer else { return }
        let factor = clickCount >= 2 ? Self.secondPressScale : Self.firstPressScale
        let motion = ShelfCardMotion(duration: Self.pressDuration) { layer, card, start in
            Self.press(to: Self.scale(factor, about: card, in: layer), from: start)
        }
        let start = layer.presentation()?.transform ?? CATransform3DIdentity
        motion.move(layer, card: layer.bounds, from: start, key: Self.tuckWarningKey)
        onMotion(motion)
    }

    private static func press(to depth: CATransform3D, from start: CATransform3D) -> CAAnimation {
        let down = CABasicAnimation(keyPath: "transform")
        down.fromValue = NSValue(caTransform3D: start)
        down.toValue = NSValue(caTransform3D: depth)
        down.duration = pressDownDuration
        down.timingFunction = CAMediaTimingFunction(name: .easeOut)

        // Critically damped: an overshoot past full size would be clipped by the window.
        let back = CASpringAnimation(keyPath: "transform")
        back.fromValue = NSValue(caTransform3D: depth)
        back.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        back.stiffness = 320
        back.damping = 2 * sqrt(back.stiffness * back.mass)
        back.beginTime = pressDownDuration
        back.duration = back.settlingDuration

        let bounce = CAAnimationGroup()
        bounce.animations = [down, back]
        bounce.duration = pressDownDuration + back.settlingDuration
        return bounce
    }

    /// Takes the card, and what is around it, to where it disappears.
    private func leave(
        from start: CATransform3D = CATransform3DIdentity,
        timing: CAMediaTimingFunction,
        to end: @escaping (CALayer, CGRect) -> CATransform3D
    ) {
        guard let layer = panel.contentView?.layer else { return }
        let motion = ShelfCardMotion(duration: nil, fade: timing) { layer, card, start in
            let transform = CABasicAnimation(keyPath: "transform")
            transform.fromValue = NSValue(caTransform3D: start)
            transform.toValue = NSValue(caTransform3D: end(layer, card))
            transform.duration = Self.hideDuration
            transform.timingFunction = timing
            transform.fillMode = .forwards
            transform.isRemovedOnCompletion = false
            return transform
        }
        motion.move(layer, card: layer.bounds, from: start, key: Self.transformKey)
        onMotion(motion)
    }

    func cancelShelvingPulse() {
        panel.contentView?.layer?.removeAnimation(forKey: Self.shelvingPulseKey)
    }

    func hide(
        animated: Bool,
        slidingToEdge: Bool = false,
        popping: Bool = false,
        reason: String? = nil
    ) {
        willPlaceCard()
        if panel.isVisible, phase != .hiding {
            let why = reason ?? (slidingToEdge ? "tucked into edge" : nil)
            PerchLog.action("shelf hidden" + (why.map { " (\($0))" } ?? ""))
        }
        visibilityGeneration &+= 1
        activeRevealGeneration = nil
        let generation = visibilityGeneration
        // The moment the retraction starts the card stops taking clicks: it is on its way
        // out, and for the whole 0.18s fade it would otherwise keep them from the app
        // that is being revealed underneath it.
        phase = animated ? .hiding : .hidden
        // A faded peek fades out from where it is; the content view is reset once gone.
        isPeeking = false
        let pressedTransform = panel.contentView?.layer?.presentation()?.transform
        panel.contentView?.layer?.removeAnimation(forKey: Self.tuckWarningKey)
        guard animated, let layer = panel.contentView?.layer else {
            panel.orderOut(nil)
            panel.alphaValue = 1
            syncPeekOpacity()
            return
        }

        let transformKey = Self.transformKey
        if popping {
            // Picks up from wherever the presses left the card.
            let timing = CAMediaTimingFunction(name: .easeIn)
            let opacity = CABasicAnimation(keyPath: "opacity")
            opacity.fromValue = 1
            opacity.toValue = 0
            opacity.timingFunction = timing
            opacity.duration = Self.hideDuration
            opacity.fillMode = .forwards
            opacity.isRemovedOnCompletion = false
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, generation == self.visibilityGeneration else { return }
                    self.panel.orderOut(nil)
                    self.panel.alphaValue = 1
                    self.syncPeekOpacity()
                    self.phase = .hidden
                    self.panel.contentView?.layer?.removeAnimation(forKey: transformKey)
                    self.panel.contentView?.layer?.removeAnimation(forKey: Self.popOpacityKey)
                }
            }
            layer.add(opacity, forKey: Self.popOpacityKey)
            leave(from: pressedTransform ?? CATransform3DIdentity, timing: timing) {
                Self.scale(Self.popEndScale, about: $1, in: $0)
            }
            CATransaction.commit()
            return
        }
        if slidingToEdge && !usesFreeAnimation {
            leave(timing: Self.hideCurve) { [edge] _, card in
                let distance = edge == .notch ? card.height : card.width
                return Self.translation(toward: edge, by: distance)
            }
        } else if usesFreeAnimation {
            leave(timing: Self.hideCurve) { Self.scale(Self.freeStartScale, about: $1, in: $0) }
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.hideDuration
            context.timingFunction = Self.hideCurve
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, generation == self.visibilityGeneration else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.syncPeekOpacity()
                self.phase = .hidden
                self.panel.contentView?.layer?.removeAnimation(forKey: transformKey)
            }
        }
    }

    /// Smoothly grow/shrink the visible panel to a new frame (e.g. when items are added
    /// or removed and the card should hug its contents). No-op layout if hidden.
    /// `duration`/`timing` let a caller match the window's motion to a content animation
    /// (row removals); by default it uses the standard reveal curve.
    func resize(
        to targetFrame: NSRect,
        animated: Bool = true,
        duration: CFTimeInterval = 0.26,
        timing: CAMediaTimingFunction? = nil
    ) {
        willPlaceCard()
        resizeGeneration &+= 1
        let generation = resizeGeneration
        revealedFrame = targetFrame
        guard panel.isVisible else {
            panel.setFrame(targetFrame, display: false)
            return
        }
        // Already there, unless an animation is about to carry it off again.
        guard targetFrame != panel.frame || animatingResizeGeneration != nil else { return }

        guard animated else {
            panel.setFrame(targetFrame, display: true)
            healContentViewShear()
            return
        }
        animatingResizeGeneration = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = timing ?? Self.revealCurve
            panel.animator().setFrame(targetFrame, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.animatingResizeGeneration == generation {
                    self.animatingResizeGeneration = nil
                }
                if generation != self.resizeGeneration,
                   self.animatingResizeGeneration == nil,
                   self.panel.frame != self.revealedFrame {
                    // A newer resize superseded this animation, but AppKit allowed the old
                    // animation to finish at its stale frame. Reassert the current target —
                    // unless a newer animation is still traveling there itself, in which
                    // case snapping now would cut it off mid-flight.
                    self.panel.setFrame(self.revealedFrame, display: true)
                }
                self.healContentViewShear()
            }
        }
    }

    /// Re-pin the contentView to the window. A setFrame delivered during a drag
    /// session's teardown (event-tracking mode) can double-apply the height delta to
    /// the contentView through autoresizing, leaving it taller than the window —
    /// bottom-anchored, so the whole card shears upward and stays that way. The panel
    /// is borderless, so the contentView must always match the frame size exactly.
    func healContentViewShear() {
        guard let contentView = panel.contentView else { return }
        let expected = NSRect(origin: .zero, size: panel.frame.size)
        if contentView.frame != expected {
            NSLog("Perch healed contentView shear: \(NSStringFromRect(contentView.frame)) -> \(NSStringFromRect(expected))")
            contentView.frame = expected
        }
    }

    // The card fills its window, so it never grows past 1: anything larger is clipped
    // square at the window's edges.
    private static let firstPressScale: CGFloat = 0.95
    private static let secondPressScale: CGFloat = 0.90
    private static let popEndScale: CGFloat = 0.5
    private static let popOpacityKey = "perch.pop.opacity"
    private static let pressDownDuration: CFTimeInterval = 0.07
    /// The spring goes on a little longer, by less than can be seen.
    private static let pressDuration: TimeInterval = 0.45

    private static func scale(_ factor: CGFloat, about card: CGRect, in layer: CALayer) -> CATransform3D {
        let bounds = layer.bounds
        let dx = card.midX - bounds.minX - layer.anchorPoint.x * bounds.width
        let dy = card.midY - bounds.minY - layer.anchorPoint.y * bounds.height
        var t = CATransform3DMakeTranslation(dx, dy, 0)
        t = CATransform3DScale(t, factor, factor, 1)
        return CATransform3DTranslate(t, -dx, -dy, 0)
    }

    /// A pure scale about the card's center, for the cursor-summon reveal.
    private static func centerScaleTransform(in bounds: CGRect) -> CATransform3D {
        let w = bounds.width
        let h = bounds.height
        var t = CATransform3DTranslate(CATransform3DIdentity, w / 2, h / 2, 0)
        t = CATransform3DScale(t, freeStartScale, freeStartScale, 1)
        t = CATransform3DTranslate(t, -w / 2, -h / 2, 0)
        return t
    }
}
