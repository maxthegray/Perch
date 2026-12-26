import Foundation

/// One line of "here is what changed", in the same shape as a welcome-window lesson so
/// the two windows can share a row view and stay visually identical.
struct ReleaseHighlight: Decodable, Equatable {
    let symbol: String
    let title: String
    let detail: String
}

/// Everything worth saying about one released version.
struct ReleaseNote: Decodable, Equatable {
    let version: SemanticVersion
    /// One line under the title. Optional: a maintenance release rarely earns one.
    let headline: String?
    let highlights: [ReleaseHighlight]
    /// When true, updating into this version opens the What's New window. Absent by
    /// default: most releases are fixes, and a window explaining one of them is a poor
    /// trade for the interruption. The notes are still published to the appcast and the
    /// release page, so nothing goes unrecorded — they simply wait to be looked up.
    let showsWhatsNew: Bool?

    /// Whether this release asked to be announced on launch.
    var announcesItself: Bool { showsWhatsNew == true }
}

/// A `MAJOR.MINOR.PATCH` version that can be ordered, so "everything since the version
/// you last saw" is a comparison rather than string matching. `1.13.0-beta.2` comes after
/// `1.13.0-beta.1` and before `1.13.0`.
struct SemanticVersion: Comparable, Hashable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let beta: Int?

    init(major: Int, minor: Int, patch: Int, beta: Int? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.beta = beta
    }

    /// Parses `1.2.3` and `1.2.3-beta.4`. Anything else — a build tag, an empty string, the "Development"
    /// placeholder an unbundled binary reports — is not a version and is refused, because
    /// guessing one would silently show or hide the wrong notes.
    init?(_ string: String) {
        let halves = string.components(separatedBy: "-beta.")
        guard halves.count <= 2 else { return nil }
        let beta = halves.count == 2 ? Int(halves[1]) : nil
        guard halves.count == 1 || (beta ?? 0) > 0 else { return nil }
        let parts = halves[0].split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        guard let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
              major >= 0, minor >= 0, patch >= 0
        else { return nil }
        self.init(major: major, minor: minor, patch: patch, beta: beta)
    }

    var description: String {
        "\(major).\(minor).\(patch)" + (beta.map { "-beta.\($0)" } ?? "")
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch, lhs.beta ?? .max) < (rhs.major, rhs.minor, rhs.patch, rhs.beta ?? .max)
    }
}

extension SemanticVersion: Decodable {
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let parsed = SemanticVersion(raw) else {
            throw DecodingError.dataCorruptedError(
                in: try decoder.singleValueContainer(),
                debugDescription: "\(raw) is not a MAJOR.MINOR.PATCH version"
            )
        }
        self = parsed
    }
}

/// Loads the bundled release notes.
///
/// The notes live in `Resources/ReleaseNotes.json` rather than in Swift so that
/// `Scripts/release.sh` can read the same file and publish the same words to the appcast
/// and the GitHub release — one place to write them, three places they appear.
enum ReleaseNotes {
    private struct Document: Decodable {
        let versions: [ReleaseNote]
    }

    static let resourceName = "ReleaseNotes"

    /// Every note in the bundle, newest first. Missing or malformed notes are not an
    /// error worth interrupting a launch for: the What's New window simply has nothing to
    /// say, which is exactly how an unbundled `swift run` build should behave.
    static func bundled(in bundle: Bundle = .main) -> [ReleaseNote] {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json") else {
            return []
        }
        do {
            return try decode(Data(contentsOf: url))
        } catch {
            NSLog("Perch could not read \(resourceName).json: \(error)")
            return []
        }
    }

    static func decode(_ data: Data) throws -> [ReleaseNote] {
        try JSONDecoder()
            .decode(Document.self, from: data)
            .versions
            .sorted { $0.version > $1.version }
    }
}
