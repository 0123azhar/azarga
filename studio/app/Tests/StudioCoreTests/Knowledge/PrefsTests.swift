import XCTest
@testable import StudioCore

final class PrefsTests: Base {
    func testPreferences() throws {
        try project("demo")
        try Prefs.set("", "language", "British English")
        try Prefs.set("", "tests", "XCTest")
        try Prefs.set("demo", "tests", "Swift Testing")
        XCTAssertEqual(try Prefs.list("demo").map { "\($0["key"].s)=\($0["value"].s)" }, ["language=British English", "tests=Swift Testing"])
        XCTAssertEqual(try Prefs.list().count, 3)
        XCTAssertTrue(Prefs.forPrompt("demo").contains("- tests: Swift Testing\n"))
        try Prefs.set("demo", "tests", "")
        XCTAssertEqual(try Prefs.list("demo").map { $0["value"].s }, ["British English", "XCTest"])
        XCTAssertThrowsError(try Prefs.set("", "key", "sk-abcdefghijklmnopqrstuvwx"))
        XCTAssertThrowsError(try Prefs.set("nope", "a", "b"))
        try Prefs.set("", "language", "")
        try Prefs.set("", "tests", "")
        XCTAssertEqual(Prefs.forPrompt("demo"), "")
        XCTAssertEqual(CLI.main(["prefs", "--set", "style", "--value", "short sentences"]).code, 0)
        XCTAssertTrue(CLI.main(["prefs"]).out.contains("style: short sentences"))
    }
}
