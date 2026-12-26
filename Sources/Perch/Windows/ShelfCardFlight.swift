import AppKit
import QuartzCore

/// A picture of the card that moves on its own while the real one already shows the next
/// shelf: thrown aside by a swipe, or shrinking down into the pile.
@MainActor
final class ShelfCardFlight {
    private let panel: ShelfPanel

    static func picture(of card: NSWindow) -> CGImage? {
        guard card.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let view = card.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.cgImage
    }

    /// `direction` is -1 for left, 1 for right.
    static func throwAside(
        _ picture: CGImage, from frame: NSRect, direction: CGFloat, over card: NSWindow, theme: ShelfTheme
    ) {
        let travel = frame.width * 1.15 + 20
        let flight = ShelfCardFlight(frame: frame.insetBy(dx: -travel - 20, dy: -30))
        let layer = flight.add(picture, at: frame, theme: theme)
        flight.panel.order(.above, relativeTo: card.windowNumber)

        let move = CABasicAnimation(keyPath: "position.x")
        move.toValue = layer.position.x + travel * direction
        let tilt = CABasicAnimation(keyPath: "transform.rotation.z")
        tilt.toValue = -direction * 5 * .pi / 180
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.toValue = 0
        flight.run([move, tilt, fade], on: layer, duration: 0.4, timing: ShelfWindowController.revealCurve)
    }

    static func sink(
        _ picture: CGImage, from frame: NSRect, to edge: NSRect, under card: NSWindow, theme: ShelfTheme
    ) {
        let flight = ShelfCardFlight(frame: frame.union(edge))
        let layer = flight.add(picture, at: frame, theme: theme)
        flight.panel.order(.below, relativeTo: card.windowNumber)

        let origin = flight.panel.frame.origin
        let move = CABasicAnimation(keyPath: "position")
        move.toValue = NSValue(point: NSPoint(x: edge.midX - origin.x, y: edge.midY - origin.y))
        let shrink = CABasicAnimation(keyPath: "bounds.size")
        shrink.toValue = NSValue(size: edge.size)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [1, 0.9, 0]
        fade.keyTimes = [0, 0.4, 1]
        flight.run([move, shrink, fade], on: layer, duration: 0.36, timing: ShelfWindowController.revealCurve)
    }

    private init(frame: NSRect) {
        panel = ShelfPanel(contentRect: frame)
        panel.ignoresMouseEvents = true
        panel.contentView?.wantsLayer = true
    }

    private func add(_ picture: CGImage, at frame: NSRect, theme: ShelfTheme) -> CALayer {
        let layer = CALayer()
        // The card's own blur isn't in the picture.
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = theme.solidColor.cgColor
        }
        layer.cornerRadius = theme.cardCornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        layer.contents = picture
        layer.contentsGravity = .resize
        layer.frame = frame.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.contentView?.layer?.addSublayer(layer)
        CATransaction.commit()
        return layer
    }

    private func run(_ animations: [CAAnimation], on layer: CALayer, duration: CFTimeInterval, timing: CAMediaTimingFunction) {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.timingFunction = timing
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        layer.add(group, forKey: "flight")
        // Holds on to the window until the picture has landed.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [self] in
            panel.orderOut(nil)
        }
    }
}
