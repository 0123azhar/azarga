// Tests for risky paths (hostile or out-of-range inputs, error handling) that had no coverage.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

// Tests that expose open bugs stay in the suite without breaking it (build_app.sh --install runs the tests):
// a crash (trap, stack overflow) would kill the whole run, so those run only with STUDIO_KNOWN_BUGS=1;
// plain failures are expected failures, and turn red once the bug is fixed so the marker gets removed.
func knownCrash() throws {
    try XCTSkipUnless(env("STUDIO_KNOWN_BUGS") == "1", "known bug: crashes the test process (run with STUDIO_KNOWN_BUGS=1)")
}
func knownBug() { XCTExpectFailure("known bug, not fixed yet") }

final class RiskyDiagTests: Base {
    private func log(_ name: String, _ text: String) throws {
        try Files.mkdir(Diag.logDir())
        try Files.write(Files.join(Diag.logDir(), name), text)
    }

    // offset comes from the owner tool studio_diagnostics (a remote caller): any JSON integer.
    func testHugeOffsetOnLogsIsNotACrash() throws {
        try log("a.log", "x\n")
        let r = try Diag.run("logs", ["offset": .int(Int.max)])
        XCTAssertTrue(r.lines.isEmpty)
    }

    func testHugeOffsetOnSqlIsNotACrash() throws {
        _ = try project()
        let result = try Diag.run("sql", ["query": "SELECT id FROM work", "offset": .int(Int.max)])
        XCTAssertTrue(result.ok)
        XCTAssertTrue(result.lines.isEmpty)
    }

    func testHugeOffsetOnShortLogIsNotACrash() throws {
        try log("b.log", "one\ntwo\n")
        let r = try Diag.run("log", ["file": "b.log", "offset": .int(Int.max)])
        XCTAssertTrue(r.ok)
    }

    func testNegativeOffsetIsTreatedAsZero() throws {
        try log("c.log", (1...30).map { "line \($0)" }.joined(separator: "\n"))
        let r = try Diag.run("grep", ["file": "c.log", "pattern": "line", "offset": -5])
        XCTAssertEqual(r.lines.count, 20)
        XCTAssertEqual(r.lines.last, "30: line 30")
    }

    func testLogNamesRejectPathsAndHiddenFiles() {
        for bad in ["../studio.db", "/etc/passwd", ".secret", "", "  ", "a/b"] {
            XCTAssertThrowsError(try Diag.run("log", ["file": J(bad)]), bad)
        }
    }

    func testGrepRejectsBadAndEmptyPatterns() throws {
        try log("d.log", "x\n")
        XCTAssertThrowsError(try Diag.run("grep", ["file": "d.log", "pattern": "("]))
        XCTAssertThrowsError(try Diag.run("grep", ["file": "d.log", "pattern": ""]))
    }

    func testLogLinesWithNegativeLastIsNotACrash() throws {
        try log("e.log", "a\nb\n")
        let result = try Diag.logLines("e.log", last: -1)
        XCTAssertTrue(result.lines.isEmpty)
        XCTAssertEqual(result.matched, 2)
        XCTAssertEqual(result.total, 2)
    }

    func testLogLinesFilterMustBeARegex() throws {
        try log("f.log", "a\n")
        XCTAssertThrowsError(try Diag.logLines("f.log", filter: "[unclosed"))
    }
}

final class RiskyGlobTests: XCTestCase {
    // Write scopes (MCPServer file_write) and the out-of-scope check use these globs.
    func testDoubleStarSlashAlsoMatchesTopLevel() {
        XCTAssertTrue(Git.globRx("**/*.swift").test("a.swift"))
        XCTAssertTrue(Git.globRx("**/*.swift").test("x/y/a.swift"))
    }

    func testSingleStarStaysInOneFolder() {
        XCTAssertTrue(Git.globRx("App/*").test("App/a.swift"))
        XCTAssertFalse(Git.globRx("App/*").test("App/x/a.swift"))
        XCTAssertFalse(Git.globRx("*.md").test("docs/a.md"))
    }

    func testRegexCharactersInGlobsAreLiteral() {
        XCTAssertTrue(Git.globRx("a+b(1).txt").test("a+b(1).txt"))
        XCTAssertFalse(Git.globRx("a.txt").test("abtxt"))
        XCTAssertFalse(Git.globRx("a?.txt").test("ab.txt"))
        XCTAssertTrue(Git.globRx("weird\\name[1]").test("weird\\name[1]"))
    }
}

final class RiskyJSONTests: XCTestCase {
    // Truncated, trailing and deeply nested input: SwilChain JSONTests (the parser is the framework's).

    func testControlCharactersAndEscapesRoundTrip() {
        let s = JSON.string("a\u{0}b\u{1f}\"\\\n\t😀")
        XCTAssertEqual(JSON.parse(s.dump()), s)
    }

    func testHugeNumbersDoNotTrapIntConversion() {
        XCTAssertNil(JSON.parse("1e300")?.optInt)
        XCTAssertNil(JSON.parse("99999999999999999999")?.optInt)
        XCTAssertEqual(JSON.parse("-9223372036854775808")?.optInt, Int.min)
    }
}

final class RiskyRemoteTests: Base {
    let base = "https://demo.trycloudflare.com"

    // /register is reachable without a token through the public tunnel; its body (up to 1 MB) goes straight to JSON.parse.
    func testUnauthenticatedRegisterWithDeeplyNestedBodyIsNotACrash() throws {
        let body = Data(String(repeating: "[", count: 1_000_000).utf8)
        let r = Remote.handle(.init(method: "POST", path: "/register", query: [:], headers: [:], body: body), base: base, mcp: OwnerMCP(actor: "remote"))
        XCTAssertEqual(r.status, 400)
    }

    func testQueryParsingSurvivesBadPercentEncoding() {
        XCTAssertEqual(Remote.query("a=%zz&=x&b=1+2&c&d=%41"), ["a": "", "b": "1 2", "c": "", "d": "A"])
    }

    func testHostCheckRefusesLookalikesAndIPv6() {
        func ok(_ h: String) -> Bool { Remote.hostAllowed(.init(method: "GET", path: "/", query: [:], headers: ["host": h], body: Data()), base: base) }
        XCTAssertTrue(ok("demo.trycloudflare.com"))
        XCTAssertTrue(ok("127.0.0.1:8797"))
        XCTAssertFalse(ok("demo.trycloudflare.com.evil.com"))
        XCTAssertFalse(ok("[::1]:8797"))
        XCTAssertFalse(ok("evil.com:443"))
    }

    func testExpiredAccessTokenIsRefused() throws {
        _ = try project()
        try Remote.change { s in
            s["clients"]["c1"] = ["name": "x", "redirect_uris": ["https://a.example/cb"], "created": .double(now())]
            s["tokens"][sha256Hex("old")] = ["client": "c1", "kind": "access", "exp": .double(now() - 1)]
            s["tokens"][sha256Hex("ref")] = ["client": "c1", "kind": "refresh", "exp": .double(now() + 999)]
        }
        func status(_ tok: String) -> Int {
            Remote.handle(.init(method: "GET", path: "/api/v1/state", query: [:], headers: ["authorization": "Bearer \(tok)"], body: Data()),
                          base: base, mcp: OwnerMCP(actor: "remote")).status
        }
        XCTAssertEqual(status("old"), 401)
        XCTAssertEqual(status("ref"), 401)            // a refresh token is not an access token
        XCTAssertEqual(status(""), 401)
    }
}
