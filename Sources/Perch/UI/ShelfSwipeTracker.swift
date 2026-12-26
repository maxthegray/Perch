import AppKit

/// Turns sideways two-finger swipes on the card into steps through the pile.
struct ShelfSwipeTracker {
    struct Input {
        var phase: NSEvent.Phase
        var momentumPhase: NSEvent.Phase
        var deltaX: CGFloat
        var deltaY: CGFloat
        var time: TimeInterval
    }

    enum Result: Equatable {
        /// The rows may scroll with it.
        case notASwipe
        /// Part of a swipe, with nothing to show for it.
        case swallowed
        /// The card gives this far sideways.
        case pull(CGFloat)
        case release
        /// 1 goes deeper into the pile, -1 back toward the main shelf.
        case step(Int)
    }

    private enum State {
        case undecided
        case sideways
        /// Stepped or let go; the rest of the gesture and its coasting are ignored.
        case spent
        case vertical
    }

    private static let stepDistance: CGFloat = 60
    /// A mouse wheel has no phases, so a pause ends one turn of it.
    private static let wheelPause: TimeInterval = 0.25

    private var state = State.undecided
    private var sum: CGFloat = 0
    private var lastEvent = -TimeInterval.infinity

    mutating func handle(_ input: Input, canStep: (Int) -> Bool) -> Result {
        let isWheel = input.phase.isEmpty && input.momentumPhase.isEmpty
        if input.phase == .began || input.phase == .mayBegin
            || (isWheel && input.time - lastEvent > Self.wheelPause) {
            state = .undecided
            sum = 0
        }
        lastEvent = input.time

        if input.phase == .ended || input.phase == .cancelled {
            guard state == .sideways else { return state == .spent ? .swallowed : .notASwipe }
            state = .spent
            return .release
        }
        if state == .undecided, input.deltaX != 0 || input.deltaY != 0 {
            state = abs(input.deltaX) > abs(input.deltaY) ? .sideways : .vertical
        }
        switch state {
        case .undecided, .vertical: return .notASwipe
        case .spent: return .swallowed
        case .sideways: break
        }

        sum += input.deltaX
        let direction = sum < 0 ? 1 : -1
        let canStep = canStep(direction)
        if canStep, abs(sum) > Self.stepDistance {
            state = .spent
            return .step(direction)
        }
        if isWheel { return .swallowed }
        let distance = min(abs(sum), 90) * (canStep ? 0.5 : 0.2)
        return .pull(sum < 0 ? -distance : distance)
    }
}
