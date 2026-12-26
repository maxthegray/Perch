import Foundation

/// Folders that moved, from their old place to the new one.
public struct FolderMoves: Sendable {
    private let folders: [URL: URL]

    public init(_ folders: [URL: URL]) {
        self.folders = folders
    }

    /// Where a file from one of the folders is now, or nil when it didn't move.
    public func newPlace(of url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        for (old, new) in folders where url.path.hasPrefix(old.path + "/") {
            let inside = String(url.path.dropFirst(old.path.count + 1))
            return new.appendingPathComponent(inside, isDirectory: url.hasDirectoryPath)
        }
        return nil
    }

    /// The same for a file's pasteboard data.
    public func newPlace(ofFileURLData data: Data) -> Data? {
        String(data: data, encoding: .utf8)
            .flatMap(URL.init(string:))
            .flatMap(newPlace(of:))
            .map { Data($0.absoluteString.utf8) }
    }
}
