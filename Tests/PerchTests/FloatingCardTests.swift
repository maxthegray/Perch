import XCTest
@testable import Perch

final class FloatingCardTests: XCTestCase {
    /// A floating card may sit level with the Dock, and stays there when its handle opens.
    func testACardThatGrowsWhereItFloatsKeepsItsBottom() {
        func bottom(_ bottom: CGFloat, height: CGFloat) -> CGFloat {
            ShelfController.floatingCardBottom(keeping: bottom, height: height, floor: 24, ceiling: 900)
        }
        XCTAssertEqual(bottom(24, height: 700), 24)
        XCTAssertEqual(bottom(300, height: 200), 300)
        XCTAssertEqual(bottom(300, height: 700), 200, "no room above")
        XCTAssertEqual(bottom(3, height: 200), 3, "beside the Dock, lower than a card can be dragged")
    }
}
