import AppKit
import QuartzCore

/// The card giving way under a sideways swipe, and going back where it was.
@MainActor
final class ShelfCardPull {
    private let windowController: ShelfWindowController
    /// Where the card belongs while it is pulled away from there.
    private(set) var restingFrame: NSRect? {
        didSet { if restingFrame != oldValue { onChange(restingFrame) } }
    }
    var onChange: (NSRect?) -> Void = { _ in }
    private var settling: Task<Void, Never>?
    private var isMovingCard = false

    init(windowController: ShelfWindowController) {
        self.windowController = windowController
        windowController.willPlaceCard = { [weak self] in
            guard let self, !self.isMovingCard else { return }
            self.cancel()
        }
    }

    func pull(by distance: CGFloat) {
        if restingFrame == nil {
            guard !windowController.isResizing else { return }
            restingFrame = windowController.panel.frame
        }
        guard let restingFrame else { return }
        settling?.cancel()
        windowController.panel.setFrameOrigin(NSPoint(x: restingFrame.minX + distance, y: restingFrame.minY))
    }

    /// Spring back.
    func letGo() {
        guard restingFrame != nil else { return }
        let duration = 0.32
        moveBack(
            animated: true,
            duration: duration,
            timing: CAMediaTimingFunction(controlPoints: 0.3, 1.3, 0.45, 1)
        )
        settling?.cancel()
        settling = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration + 0.05))
            guard let self, !Task.isCancelled else { return }
            self.end()
        }
    }

    /// Back at once.
    func end() {
        guard restingFrame != nil else { return }
        moveBack(animated: false, duration: 0, timing: nil)
        cancel()
    }

    /// Something else decides where the card goes from here.
    private func cancel() {
        settling?.cancel()
        restingFrame = nil
    }

    private func moveBack(animated: Bool, duration: CFTimeInterval, timing: CAMediaTimingFunction?) {
        guard let restingFrame else { return }
        isMovingCard = true
        windowController.resize(to: restingFrame, animated: animated, duration: duration, timing: timing)
        isMovingCard = false
    }
}
