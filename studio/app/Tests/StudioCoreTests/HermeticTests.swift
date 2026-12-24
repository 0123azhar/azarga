// Nobody outside a test answers it: no real Xcode, GitHub or VS Code, no Keychain and no network, whenever the test's code runs.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

/// Not a `Base`, so that no stub is in place, as before the first `setUp` and on a thread that outlives its test.
final class HermeticTests: XCTestCase {
    // The suite had Xcode's mcpbridge and github-mcp-server running, with the owner's GitHub token.
    func testNoRealServerStartsWithoutAStub() {
        let started = Locked(false)
        let server = StdioMCP("Fake", client: "test") { started.v = true; throw StudioError.value("this is the real one") }
        XCTAssertThrowsError(try server.tools()) { XCTAssertTrue("\($0)".contains("no real Fake server"), "\($0)") }
        XCTAssertFalse(started.v)
        server.transport = { _ in ["result": ["tools": []]] }
        XCTAssertEqual(try server.tools(), [])
    }

    /// XCTest makes all tests before it sets up the first, also to list them, and with `--parallel` once for each test. A stored property with
    /// a server asked the owner's own studio which connections are on, and then started those.
    func testNoTestHasAServerBeforeItsSetUp() throws {
        let root = FrameworkBoundaryTests.root.appendingPathComponent("Tests/StudioCoreTests")
        let files = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path)).compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }
        XCTAssertGreaterThan(files.count, 50)
        let stored = Rx(#"^    (?:(?:private|fileprivate|static|final) )*(?:let|var) [^=]*= *(?:OwnerMCP|MCPServer)\("#)
        let found = try files.filter { file in
            try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8).lines.contains { $0.contains("MCP") && stored.test($0) }
        }
        XCTAssertEqual(found.sorted(), [], "make it a lazy var")
    }

    /// What a test has replaced must not stay for the next one, and what is real must not come back for a thread that still runs.
    func testTheStubsStayAfterATest() throws {
        let test = StubbedTest(selector: #selector(StubbedTest.testReplacesTheStubs))
        test.run()
        XCTAssertEqual(test.testRun?.failureCount, 0)
        XCTAssertEqual(try XcodeBridge.transport?([:])["result"]["tools"].arr, [], "Xcode")
        XCTAssertEqual(try GitHubBridge.transport?([:])["result"]["tools"].arr, [], "GitHub")
        XCTAssertFalse(Projects.gh(["auth", "token"], "/").ok, "the owner's gh")
        XCTAssertFalse(Setup.ghSignedIn(), "the owner's gh")
        XCTAssertThrowsError(try DirectUsage.http("https://example.com", [:]), "network") { XCTAssertTrue("\($0)".contains("no network in tests"), "\($0)") }
        XCTAssertFalse(Config.gsHome() == Files.join(NSHomeDirectory(), ".game-studio"), "the owner's studio")
    }
}

/// Run by the test above.
final class StubbedTest: Base {
    override class var defaultTestSuite: XCTestSuite { XCTestSuite(name: "StubbedTest") }

    @objc func testReplacesTheStubs() {
        XcodeBridge.transport = nil
        GitHubBridge.transport = nil
        Projects.gh = { _, _ in ShResult(code: 0, out: "a real token", err: "") }
        Setup.ghSignedIn = { true }
        unsetenv("GAME_STUDIO_HOME")
    }
}
