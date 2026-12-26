import Foundation
import XCTest
@testable import Perch

/// The update feed that Scripts/release.sh publishes.
final class AppcastScriptTests: XCTestCase {
    private var feed: URL!

    override func setUpWithError() throws {
        feed = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppcastScriptTests-\(UUID().uuidString).xml")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: feed)
    }

    func testBuildNumbersPutBetasBetweenReleases() throws {
        let versions = ["1.12.6", "1.12.7-beta.1", "1.12.7-beta.9", "1.12.7", "1.13.0-beta.1", "1.13.0", "2.0.0-beta.1", "2.0.0"]
        let builds = try versions.map { try XCTUnwrap(Int(run("build", $0).output)) }

        XCTAssertEqual(builds, builds.sorted())
        XCTAssertEqual(Set(builds).count, builds.count)
        XCTAssertEqual(builds[0], 1_120_060, "must match what 1.12.6 shipped with")
    }

    func testOddVersionsAreRefused() throws {
        for version in ["1.2", "1.2.3-beta", "1.2.3-beta.0", "1.2.3-beta.10", "1.2.3-rc.1", "v1.2.3", "1.2.3 ", "1.100.0", "1.2.1000"] {
            XCTAssertNotEqual(try run("build", version).status, 0, version)
        }
    }

    func testABetaIsAddedNextToTheReleaseEveryoneGets() throws {
        try publish("1.12.6")
        let release = try items()[0]

        try publish("1.13.0-beta.1")

        XCTAssertEqual(try items().count, 2)
        XCTAssertTrue(try items().contains(release), "the release must not change at all")
        XCTAssertEqual(try versions(channel: nil), ["1.12.6"])
        XCTAssertEqual(try versions(channel: "beta"), ["1.13.0-beta.1"])
        XCTAssertTrue(try text().contains("<link>https://example.com/v1.12.6/Perch.zip</link>"))
    }

    func testANewBetaReplacesTheLastOne() throws {
        try publish("1.12.6")
        try publish("1.13.0-beta.1")
        try publish("1.13.0-beta.2")

        XCTAssertEqual(try versions(channel: nil), ["1.12.6"])
        XCTAssertEqual(try versions(channel: "beta"), ["1.13.0-beta.2"])
    }

    func testTheFinishedVersionReplacesItsBetas() throws {
        try publish("1.12.6")
        try publish("1.13.0-beta.2")
        try publish("1.13.0")

        XCTAssertEqual(try versions(channel: nil), ["1.13.0"])
        XCTAssertEqual(try versions(channel: "beta"), [])
    }

    func testAQuickFixKeepsANewerBeta() throws {
        try publish("1.12.6")
        try publish("1.13.0-beta.1")
        try publish("1.12.7")

        XCTAssertEqual(try versions(channel: nil), ["1.12.7"])
        XCTAssertEqual(try versions(channel: "beta"), ["1.13.0-beta.1"])
    }

    func testNothingOlderThanWhatIsOutCanBePublished() throws {
        try publish("1.12.6")
        try publish("1.13.0-beta.2")
        let before = try text()

        for version in ["1.12.5", "1.12.6-beta.1", "1.13.0-beta.1"] {
            XCTAssertNotEqual(try publish(version, mustWork: false).status, 0, version)
            XCTAssertNotEqual(try run("check", version, "--feed", feed.path).status, 0, version)
        }
        XCTAssertEqual(try text(), before)
        XCTAssertEqual(try run("check", "1.12.6", "--feed", feed.path).status, 0, "a release that failed halfway can be redone")
    }

    func testTheRealFeedStaysAsItIsWhenABetaIsAdded() throws {
        try FileManager.default.copyItem(at: Self.root.appendingPathComponent("appcast.xml"), to: feed)
        let release = try XCTUnwrap(items().first { !$0.contains("<sparkle:channel>") })

        try publish("99.0.0-beta.1")

        XCTAssertTrue(try items().contains(release))
        XCTAssertEqual(try versions(channel: "beta"), ["99.0.0-beta.1"])
    }

    /// Written once for the finished version, and shown with each of its betas.
    func testABetaUsesTheNotesOfTheVersionItLeadsTo() throws {
        let finished = try python("release-notes.py", ["1.12.6", "--format", "html"])
        let beta = try python("release-notes.py", ["1.12.6-beta.3", "--format", "html"])

        XCTAssertEqual(finished.status, 0)
        XCTAssertFalse(finished.output.isEmpty)
        XCTAssertEqual(beta.output, finished.output)
        XCTAssertNotEqual(try python("release-notes.py", ["99.0.0-beta.1"]).status, 0)
    }

    // MARK: Helpers

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @discardableResult
    private func publish(_ version: String, mustWork: Bool = true) throws -> (status: Int32, output: String) {
        let result = try run(
            "publish", version, "--feed", feed.path,
            "--url", "https://example.com/v\(version)/Perch.zip",
            "--signature", #"sparkle:edSignature="abc==" length="12""#,
            "--date", "Wed, 09 Dec 2026 13:57:42 +0000",
            "--notes", "<ul>\n  <li><b>Tom & Jerry’s \\1 fix</b></li>\n</ul>"
        )
        if mustWork { XCTAssertEqual(result.status, 0, version) }
        return result
    }

    private func run(_ arguments: String...) throws -> (status: Int32, output: String) {
        try python("appcast.py", arguments)
    }

    private func python(_ script: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", Self.root.appendingPathComponent("Scripts/\(script)").path] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines))
    }

    private func text() throws -> String { try String(contentsOf: feed, encoding: .utf8) }

    private func items() throws -> [String] {
        try text().components(separatedBy: "<item>").dropFirst().map { $0.components(separatedBy: "</item>")[0] }
    }

    /// Reads the feed as XML, so a broken one fails here.
    private func versions(channel: String?) throws -> [String] {
        let document = try XMLDocument(contentsOf: feed)
        return try document.nodes(forXPath: "/rss/channel/item").compactMap { item in
            let own = try item.nodes(forXPath: "*[local-name()='channel']").first?.stringValue
            guard own == channel else { return nil }
            XCTAssertEqual(try item.nodes(forXPath: "enclosure").count, 1)
            return try item.nodes(forXPath: "*[local-name()='shortVersionString']").first?.stringValue
        }
    }
}
