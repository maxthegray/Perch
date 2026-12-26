import AppKit
import XCTest
@testable import Perch

final class ShelfSwipeTrackerTests: XCTestCase {
    private var tracker = ShelfSwipeTracker()
    private var clock: TimeInterval = 0

    override func setUp() {
        tracker = ShelfSwipeTracker()
        clock = 0
    }

    private func send(
        _ phase: NSEvent.Phase = .changed,
        _ dx: CGFloat = 0,
        _ dy: CGFloat = 0,
        momentum: NSEvent.Phase = [],
        after pause: TimeInterval = 0.01,
        canStep: (Int) -> Bool = { _ in true }
    ) -> ShelfSwipeTracker.Result {
        clock += pause
        return tracker.handle(
            .init(phase: phase, momentumPhase: momentum, deltaX: dx, deltaY: dy, time: clock),
            canStep: canStep
        )
    }

    func testPushingLeftGoesDeeperAndPushingRightComesBack() {
        for (push, step) in [(CGFloat(-25), 1), (25, -1)] {
            _ = send(.began)
            XCTAssertEqual(send(.changed, push), .pull(push / 2))
            XCTAssertEqual(send(.changed, push), .pull(push))
            XCTAssertEqual(send(.changed, push), .step(step))
        }
    }

    /// The trackpad keeps coasting after the fingers lift.
    func testOneSwipeIsOneStepHoweverLongItCoasts() {
        _ = send(.began)
        XCTAssertEqual(send(.changed, -70), .step(1))
        for _ in 0..<5 { XCTAssertEqual(send(.changed, -40), .swallowed) }
        XCTAssertEqual(send(.ended), .swallowed)
        XCTAssertEqual(send([], -60, momentum: .began), .swallowed)
        for _ in 0..<9 { XCTAssertEqual(send([], -60, momentum: .changed), .swallowed) }
        XCTAssertEqual(send([], momentum: .ended), .swallowed)

        _ = send(.began)
        XCTAssertEqual(send(.changed, -70), .step(1))
    }

    func testASmallNudgeLetsGo() {
        _ = send(.began)
        XCTAssertEqual(send(.changed, -30), .pull(-15))
        XCTAssertEqual(send(.ended), .release)
        XCTAssertEqual(send([], -30, momentum: .changed), .swallowed)
    }

    func testTurningBackBeforeItStepsDoesNotStep() {
        _ = send(.began)
        _ = send(.changed, -50)
        XCTAssertEqual(send(.changed, 40), .pull(-5))
        XCTAssertEqual(send(.cancelled), .release)
    }

    func testPastTheLastShelfTheCardOnlyGivesALittle() {
        _ = send(.began)
        XCTAssertEqual(send(.changed, -400, canStep: { _ in false }), .pull(-18))
        XCTAssertEqual(send(.ended), .release)
    }

    func testScrollingTheRowsIsLeftAloneEvenIfItDriftsSideways() {
        _ = send(.began)
        XCTAssertEqual(send(.changed, 1, -9), .notASwipe)
        XCTAssertEqual(send(.changed, -90, -5), .notASwipe)
        XCTAssertEqual(send(.ended), .notASwipe)
        XCTAssertEqual(send([], -90, momentum: .changed), .notASwipe)
    }

    /// A mouse wheel has no phases, so a pause is what ends one turn of it.
    func testATiltedOrShiftedMouseWheelStepsOncePerTurn() {
        XCTAssertEqual(send([], -40), .swallowed)
        XCTAssertEqual(send([], -40), .step(1))
        XCTAssertEqual(send([], -40), .swallowed)
        XCTAssertEqual(send([], -40, after: 0.1), .swallowed)
        XCTAssertEqual(send([], 80, after: 0.5), .step(-1))
        XCTAssertEqual(send([], 0, -80, after: 0.5), .notASwipe)
    }
}
