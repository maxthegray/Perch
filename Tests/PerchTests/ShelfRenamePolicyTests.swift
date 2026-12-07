import XCTest
@testable import Perch

final class ShelfRenamePolicyTests: XCTestCase {
    private func metadata(
        _ names: [String],
        referenced: [String: ReferencedFile]? = nil
    ) -> ItemMetadata {
        ItemMetadata(
            id: UUID(),
            createdAt: Date(),
            title: names.first ?? "",
            representations: [],
            backingFileNames: names,
            primaryFileType: nil,
            originPaths: nil,
            referencedFiles: referenced
        )
    }

    func testOnlySingleOwnedFilesWithAnExtensionCanBeRenamed() {
        XCTAssertTrue(ShelfRenamePolicy.canRename(metadata(["photo.png"])))
        XCTAssertFalse(ShelfRenamePolicy.canRename(metadata(["a.png", "b.png"])))
        XCTAssertFalse(ShelfRenamePolicy.canRename(metadata(["README"])))
        XCTAssertFalse(ShelfRenamePolicy.canRename(metadata([])))
        XCTAssertFalse(ShelfRenamePolicy.canRename(metadata(
            ["photo.png"],
            referenced: ["photo.png": ReferencedFile(url: URL(fileURLWithPath: "/tmp/photo.png"))]
        )))
    }

    func testStemIsSelected() {
        XCTAssertEqual(ShelfRenamePolicy.stemRange(of: "report.final.pdf"), NSRange(location: 0, length: 12))
        XCTAssertEqual(ShelfRenamePolicy.stemRange(of: "notes"), NSRange(location: 0, length: 5))
    }

    func testFilenameKeepsTheOriginalExtension() {
        XCTAssertEqual(ShelfRenamePolicy.filename(for: "trip", original: "IMG_1.jpg"), "trip.jpg")
        XCTAssertEqual(ShelfRenamePolicy.filename(for: " trip.JPG ", original: "IMG_1.jpg"), "trip.JPG")
        XCTAssertEqual(ShelfRenamePolicy.filename(for: "trip.png", original: "IMG_1.jpg"), "trip.png.jpg")
    }

    func testUnchangedOrEmptyInputDoesNothing() {
        XCTAssertNil(ShelfRenamePolicy.filename(for: "IMG_1.jpg", original: "IMG_1.jpg"))
        XCTAssertNil(ShelfRenamePolicy.filename(for: "IMG_1", original: "IMG_1.jpg"))
        XCTAssertNil(ShelfRenamePolicy.filename(for: "   ", original: "IMG_1.jpg"))
    }
}
