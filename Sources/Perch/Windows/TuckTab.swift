import AppKit
import Combine

/// The little tab a tucked-away shelf leaves at its edge. Clicking it brings the shelf back,
/// as pushing the pointer into the edge does.
///
/// A window of its own, exactly the size of what is drawn, because a transparent window
/// takes every click inside its frame from the app behind it.
final class TuckTab: NSPanel {
    static let length: CGFloat = 72
    static let depth: CGFloat = 10

    var onClick: (() -> Void)?
    /// During a drag the strip behind the tab has to be what the pointer enters.
    var letsDragsThrough = false {
        didSet { updateMouse() }
    }

    private var isShown = false
    private let edge: ShelfEdge
    private let restingFrame: NSRect

    init(edge: ShelfEdge, strip: NSRect, level: NSWindow.Level, themeStore: ThemeStore) {
        self.edge = edge
        restingFrame = Self.frame(edge: edge, strip: strip)
        super.init(
            contentRect: restingFrame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .none
        // `ShelfController` watches for the pointer reaching the wall, here included.
        acceptsMouseMovedEvents = true
        alphaValue = 0
        ignoresMouseEvents = true
        contentView = TuckTabView(edge: edge, themeStore: themeStore) { [weak self] in self?.onClick?() }
    }

    override var canBecomeKey: Bool { false }

    static func frame(edge: ShelfEdge, strip: NSRect) -> NSRect {
        switch edge {
        case .left:
            return NSRect(x: strip.minX, y: strip.midY - length / 2, width: depth, height: length)
        case .right:
            return NSRect(x: strip.maxX - depth, y: strip.midY - length / 2, width: depth, height: length)
        case .notch:
            let notchBottom = strip.minY + EdgeStripWindow.notchCatchExtra
            return NSRect(x: strip.midX - length / 2, y: notchBottom - depth, width: length, height: depth)
        }
    }

    /// Where it slides out of: behind the edge it hangs on.
    private var tuckedFrame: NSRect {
        switch edge {
        case .left: return restingFrame.offsetBy(dx: -Self.depth, dy: 0)
        case .right: return restingFrame.offsetBy(dx: Self.depth, dy: 0)
        case .notch: return restingFrame.offsetBy(dx: 0, dy: Self.depth)
        }
    }

    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        updateMouse()
        if shown {
            setFrame(tuckedFrame, display: true)
            orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = shown ? 0.22 : 0.14
            context.timingFunction = CAMediaTimingFunction(name: shown ? .easeOut : .easeIn)
            animator().alphaValue = shown ? 1 : 0
            animator().setFrame(shown ? restingFrame : tuckedFrame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isShown else { return }
                self.orderOut(nil)
            }
        }
    }

    private func updateMouse() {
        ignoresMouseEvents = !isShown || letsDragsThrough
    }
}

private final class TuckTabView: NSView {
    private let edge: ShelfEdge
    private let themeStore: ThemeStore
    private let onClick: () -> Void
    private var themeCancellable: AnyCancellable?
    private var isHovered = false {
        didSet { needsDisplay = true }
    }

    init(edge: ShelfEdge, themeStore: ThemeStore, onClick: @escaping () -> Void) {
        self.edge = edge
        self.themeStore = themeStore
        self.onClick = onClick
        super.init(frame: .zero)
        themeCancellable = themeStore.$style.removeDuplicates().sink { [weak self] _ in self?.needsDisplay = true }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Show shelf")
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        ))
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = themeStore.theme
        let radius: CGFloat = 5
        // Square corners against the edge: the rounded ones on that side are out of view.
        var shape = bounds
        switch edge {
        case .left: shape.origin.x -= radius; shape.size.width += radius
        case .right: shape.size.width += radius
        case .notch: shape.size.height += radius
        }
        let body = NSBezierPath(roundedRect: shape, xRadius: radius, yRadius: radius)
        theme.solidColor.setFill()
        body.fill()
        let outline = NSBezierPath(roundedRect: shape.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(0.16).setStroke()
        outline.stroke()

        let thickness: CGFloat = 2.5, long: CGFloat = 26
        let size = edge == .notch ? NSSize(width: long, height: thickness) : NSSize(width: thickness, height: long)
        let grip = NSRect(
            x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height
        )
        NSColor.labelColor.withAlphaComponent(isHovered ? 0.85 : 0.45).setFill()
        NSBezierPath(roundedRect: grip, xRadius: thickness / 2, yRadius: thickness / 2).fill()
    }
}
