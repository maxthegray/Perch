import Foundation

/// Resolves and owns the on-disk layout under
/// `~/Library/Application Support/Perch/`.
struct HoldingDirectory {
    /// The Perch root inside Application Support.
    let root: URL

    /// Resolve (creating if absent) the standard holding directory.
    static func standard() throws -> HoldingDirectory {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let holding = HoldingDirectory(
            root: applicationSupport.appendingPathComponent("Perch", isDirectory: true)
        )
        try FileManager.default.createDirectory(at: holding.itemsDir, withIntermediateDirectories: true)
        return holding
    }

    var itemsDir: URL {
        root.appendingPathComponent("items", isDirectory: true)
    }

    var indexFile: URL {
        root.appendingPathComponent("index.json", isDirectory: false)
    }

    var ledgerFile: URL {
        root.appendingPathComponent("ledger.json", isDirectory: false)
    }

    var transformWorkDir: URL {
        root.appendingPathComponent("transform-tmp", isDirectory: true)
    }

    var smartEventLogFile: URL {
        root.appendingPathComponent("smart-perch.sqlite", isDirectory: false)
    }

    var clipboardHistoryFile: URL {
        root.appendingPathComponent("clipboard.sqlite", isDirectory: false)
    }

    func itemDir(_ id: UUID) -> URL {
        itemsDir.appendingPathComponent(id.uuidString, isDirectory: true)
    }
}

/// Saved shelves. Each is a folder laid out like the root, so an `ItemStore` can open it
/// directly, and older Perch versions never look inside `shelves/`.
extension HoldingDirectory {
    /// The shelf folder an `items/<uuid>/` directory sits in.
    init(owningItemAt itemDirectory: URL) {
        self.init(root: itemDirectory.deletingLastPathComponent().deletingLastPathComponent())
    }

    var shelvesDir: URL {
        root.appendingPathComponent("shelves", isDirectory: true)
    }

    /// A saved shelf's name and creation date. Absent from the normal shelf.
    var shelfFile: URL {
        root.appendingPathComponent("shelf.json", isDirectory: false)
    }

    /// Marks a removed shelf whose dragged-out files may still be being read.
    var removedMarker: URL {
        root.appendingPathComponent("removed", isDirectory: false)
    }

    func shelf(_ id: UUID) -> HoldingDirectory {
        HoldingDirectory(root: shelvesDir.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    func isSameShelf(as other: HoldingDirectory) -> Bool {
        root.standardizedFileURL.path == other.root.standardizedFileURL.path
    }
}
