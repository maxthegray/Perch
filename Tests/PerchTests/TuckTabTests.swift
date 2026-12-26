import AppKit
import XCTest
@testable import Perch

@MainActor
final class TuckTabTests: XCTestCase {
    func testSitsFlushAgainstItsEdge() {
        let strip = NSRect(x: 0, y: 300, width: 22, height: 360)
        let left = TuckTab.frame(edge: .left, strip: strip)
        XCTAssertEqual(left, NSRect(x: 0, y: 444, width: 10, height: 72))

        let right = TuckTab.frame(edge: .right, strip: strip.offsetBy(dx: 1490, dy: 0))
        XCTAssertEqual(right, NSRect(x: 1502, y: 444, width: 10, height: 72))
    }

    func testHangsFromTheBottomOfTheNotch() {
        // The strip covers the notch plus a little below it.
        let strip = NSRect(x: 650, y: 938, width: 212, height: 44)
        XCTAssertEqual(
            TuckTab.frame(edge: .notch, strip: strip),
            NSRect(x: 720, y: 938 + EdgeStripWindow.notchCatchExtra - 10, width: 72, height: 10)
        )
    }

    func testTakesClicksOnlyWhileItCanBeSeen() {
        let tab = makeTab()
        defer { tab.orderOut(nil) }
        XCTAssertTrue(tab.ignoresMouseEvents)

        tab.setShown(true)
        XCTAssertTrue(tab.isVisible)
        XCTAssertFalse(tab.ignoresMouseEvents)

        tab.letsDragsThrough = true
        XCTAssertTrue(tab.ignoresMouseEvents, "a drag belongs to the strip behind it")
        tab.letsDragsThrough = false
        XCTAssertFalse(tab.ignoresMouseEvents)

        tab.setShown(false)
        XCTAssertTrue(tab.ignoresMouseEvents, "even while it is still fading out")
    }

    func testAClickOpensTheShelfOnlyIfItEndsOnTheTab() {
        let tab = makeTab()
        defer { tab.orderOut(nil) }
        var clicks = 0
        tab.onClick = { clicks += 1 }
        tab.setShown(true)

        send(.leftMouseDown, to: tab, at: NSPoint(x: 5, y: 36))
        XCTAssertEqual(clicks, 0)
        send(.leftMouseUp, to: tab, at: NSPoint(x: 5, y: 36))
        XCTAssertEqual(clicks, 1)

        send(.leftMouseDown, to: tab, at: NSPoint(x: 5, y: 36))
        send(.leftMouseUp, to: tab, at: NSPoint(x: 80, y: 36))
        XCTAssertEqual(clicks, 1)
    }

    func testTakesClicksAgainAfterADragThatBroughtTheShelfOut() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let strip = EdgeStripWindow(screen: screen, edge: .left, themeStore: ThemeStore())
        defer { strip.orderOut(nil) }
        strip.showsTuckTab = true
        strip.setAcceptsMouseEvents(true)
        XCTAssertTrue(strip.tuckTab.ignoresMouseEvents)

        strip.showsTuckTab = false
        strip.setAcceptsMouseEvents(false)
        strip.showsTuckTab = true
        XCTAssertFalse(strip.tuckTab.ignoresMouseEvents)
    }

    func testHasNoOutline() throws {
        let tab = makeTab()
        // The system draws a thin rim around a window along with its shadow.
        XCTAssertFalse(tab.hasShadow)

        let view = try XCTUnwrap(tab.contentView)
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        let row = picture.pixelsHigh / 5
        let inside = try XCTUnwrap(picture.colorAt(x: picture.pixelsWide / 2, y: row))
        XCTAssertEqual(inside.alphaComponent, 1, accuracy: 0.01)
        for x in [0, picture.pixelsWide - 1] {
            XCTAssertEqual(picture.colorAt(x: x, y: row), inside)
        }
    }

    private func makeTab() -> TuckTab {
        TuckTab(
            edge: .left, strip: NSRect(x: -20_000, y: -20_000, width: 22, height: 360), level: .floating,
            themeStore: ThemeStore()
        )
    }

    private func send(_ type: NSEvent.EventType, to tab: TuckTab, at point: NSPoint) {
        tab.sendEvent(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: tab.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!)
    }
}
