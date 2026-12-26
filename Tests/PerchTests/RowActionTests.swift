import XCTest
@testable import Perch

@MainActor
final class RowActionTests: XCTestCase {
    func testASelectionGetsAtMostOneOfEachButton() {
        let files = [item(from: "/tmp/a.pdf"), item(from: "/tmp/b.pdf")]
        let clippings = [item(from: nil), item(from: nil)]

        XCTAssertEqual(RowAction.actions(for: files), [.putBack])
        XCTAssertEqual(RowAction.actions(for: clippings), [.remove])
        XCTAssertEqual(RowAction.actions(for: clippings + files), [.putBack, .remove])
        XCTAssertEqual(RowAction.actions(for: []), [])
    }

    func testRemoveNeverTakesSomethingThatCouldGoBack() {
        let file = item(from: "/tmp/a.pdf"), clipping = item(from: nil)

        XCTAssertEqual(RowAction.remove.items(in: [file, clipping]).map(\.id), [clipping.id])
        XCTAssertEqual(RowAction.putBack.items(in: [file, clipping]).map(\.id), [file.id])
    }

    private func item(from origin: String?) -> StoredItem {
        let id = UUID()
        return StoredItem(
            metadata: ItemMetadata(
                id: id,
                createdAt: Date(timeIntervalSinceReferenceDate: 0),
                title: "Item",
                representations: [],
                backingFileNames: origin == nil ? [] : ["file.pdf"],
                primaryFileType: nil,
                originPaths: origin.map { ["file.pdf": $0] }
            ),
            directoryURL: URL(fileURLWithPath: "/tmp/perch-row-action-\(id)")
        )
    }
}
