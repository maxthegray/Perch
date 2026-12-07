import Foundation

/// What the inline rename field offers, and how its text becomes a filename.
enum ShelfRenamePolicy {
    /// One file Perch owns, with an extension to keep. Referenced files stay at their
    /// source under their own name, so renaming the row would only mislabel them.
    static func canRename(_ metadata: ItemMetadata) -> Bool {
        guard metadata.backingFileNames.count == 1,
              let name = metadata.backingFileNames.first,
              !(name as NSString).pathExtension.isEmpty
        else { return false }
        return metadata.referencedFiles?[name] == nil
    }

    /// A pending Smart Perch name is what the row shows, so the field starts there.
    static func initialText(originalFilename: String, suggestedFilename: String?) -> String {
        suggestedFilename ?? originalFilename
    }

    /// The name before the extension, selected like Finder does.
    static func stemRange(of text: String) -> NSRange {
        let ns = text as NSString
        let stemLength = ns.pathExtension.isEmpty
            ? ns.length
            : ns.length - ns.pathExtension.count - 1
        return NSRange(location: 0, length: max(0, stemLength))
    }

    /// The filename to rename to, or nil when nothing would change. A missing or
    /// different extension gets the original one appended rather than changing the type.
    static func filename(for input: String, original: String) -> String? {
        var name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let originalExtension = (original as NSString).pathExtension
        if !originalExtension.isEmpty,
           (name as NSString).pathExtension.caseInsensitiveCompare(originalExtension)
            != .orderedSame {
            name += "." + originalExtension
        }
        return name == original ? nil : name
    }
}
