@_spi(Internal) import SwilChainCore
@testable import StudioCore
import XCTest

/// Agents and owners follow the documents word for word, so a link to a file that has moved or a command that has been renamed sends them
/// the wrong way. Both are read from the documents and looked up.
final class DocsTests: XCTestCase {
    private static let repo = FrameworkBoundaryTests.root.appendingPathComponent("../..").standardizedFileURL.path

    /// Commands that a document names although they are gone, and why.
    private static let gone = ["aimem": "studio/README.md says how to remove what it had installed"]

    private func documents() throws -> [(path: String, text: String)] {
        let r = Sh.run(["git", "-C", Self.repo, "ls-files", "*.md"])
        try XCTSkipUnless(r.ok, "not a Git checkout")
        return r.out.lines.filter { !$0.contains("/templates/") }.compactMap { f in Files.read(Files.join(Self.repo, f)).map { (f, $0) } }
    }

    static func brokenLinks(_ text: String, exists: (String) -> Bool) -> [String] {
        Rx("\\]\\(([^)\\s#]+)(#[^)]*)?\\)").all(text).map { $0[1] }.filter { !$0.contains("://") && !$0.hasPrefix("mailto:") && !exists($0.removingPercentEncoding ?? $0) }
    }

    /// `studio word …` in code; <placeholders> and the like are no commands.
    static func unknownCommands(_ text: String, known: Set<String>) -> [String] {
        Rx("(?:`|^)studio ([a-z][a-z-]*)(?=[ `\\n|]|$)").all(text).map { $0[1] }.filter { !known.contains($0) }
    }

    func testEveryLinkLeadsToAFile() throws {
        for (path, text) in try documents() {
            let folder = (Files.join(Self.repo, path) as NSString).deletingLastPathComponent
            XCTAssertEqual(Self.brokenLinks(text) { Files.exists(Files.join(folder, $0)) }, [], "\(path): correct the path, or remove the link")
        }
    }

    func testEveryStudioCommandExists() throws {
        let known = Set(CLI.commands.map(\.name)).union(["help"]).union(Self.gone.keys)
        for (path, text) in try documents() where !path.hasPrefix("docs/adr/") {          // a decision keeps the words of its day
            XCTAssertEqual(Self.unknownCommands(text, known: known), [], "\(path): `studio help` lists the commands there are")
        }
    }

    /// The program names commands, too: in the window, in a refusal, at the end of the demo. That one sent its visitors to `studio setup`, which never existed.
    func testEveryCommandThatTheProgramNamesExists() throws {
        let known = Set(CLI.commands.map(\.name)).union(["help"]), sources = FrameworkBoundaryTests.root.appendingPathComponent("Sources").path
        let files = try FileManager.default.subpathsOfDirectory(atPath: sources).filter { $0.hasSuffix(".swift") }
        XCTAssertGreaterThan(files.count, 100)
        for f in files { XCTAssertEqual(Self.unknownCommands(Files.read(Files.join(sources, f)) ?? "", known: known), [], "\(f): `studio help` lists the commands there are") }
    }

    func testTheCheckerFindsWhatIsWrong() {
        XCTAssertEqual(Self.brokenLinks("[a](here.md) [b](gone.md#part) [c](https://x.y/z) [d](#top)") { $0 == "here.md" }, ["gone.md"])
        XCTAssertEqual(Self.unknownCommands("run `studio usage` or `studio usge --refresh`\nstudio run --drain\n`studio …`", known: ["usage", "run"]), ["usge"])
    }
}
