// Config: persisted overrides never clobber a config.json the studio cannot parse.
@_spi(Internal) import SwilChainTools
import Foundation
import XCTest
@testable import StudioCore

final class BugHuntConfigTests: Base {
    // A config.json that does not parse (a hand edit with a trailing comma, one brace too many) was replaced by {} plus the one
    // new key: every other owner setting was lost silently.
    func testSetNeverOverwritesAnUnparsableConfig() throws {
        let f = Files.join(Config.home(), "config.json")
        try Files.mkdir(Config.home())
        let malformed: [(label: String, text: String)] = [
            ("trailing comma", "{\"notify\": {\"ntfy\": {\"topic\": \"mine\"}},}"),
            ("emptied, so a provider that was switched off would be on again", ""),
            ("extra closing brace", "{\"products_dir\": \"/Users/me/Apps\", \"web\": {\"search_url\": \"https://s.example/?q=\"}}}"),
        ]
        for c in malformed {
            try Files.write(f, c.text)
            XCTAssertThrowsError(try Config.set("tick_s", 5), c.label) { XCTAssertTrue("\($0)".contains("is not valid JSON"), "\($0)") }
            XCTAssertThrowsError(try Config.unset("notify.ntfy"), c.label)
            // The window said "It applies from the next agent run" for a setting that was not saved.
            let r = AppState.change("Debug rounds: 2") { try Config.set("debug_rounds", 2) }
            XCTAssertTrue(!r["ok"].truthy && r["message"].s.hasPrefix("Not changed: ") && r["message"].s.contains("is not valid JSON"), r.dump())
            XCTAssertEqual(Files.read(f), c.text, c.label)
        }
    }
}

final class ToolkitLookupTests: Base {
    func testEnvThenStudioHomeDirOrPointerThenUserHomeThenTheCheckoutAboveTheWorkingDirectory() throws {
        let old = env("GAME_STUDIO_TOOLKIT")
        addTeardownBlock { if let old { setenv("GAME_STUDIO_TOOLKIT", old, 1) } else { unsetenv("GAME_STUDIO_TOOLKIT") } }
        unsetenv("GAME_STUDIO_TOOLKIT")
        // nothing configured: the walk up from the working directory (swift test runs in studio/app) finds this checkout's toolkit
        let checkout = Files.resolve(FrameworkBoundaryTests.root.appendingPathComponent("../../plugins/game-studio").path)
        XCTAssertEqual(Files.resolve(Config.toolkit()), checkout)
        let pointed = Files.join(tmp, "kit-a"), dir = Files.join(Config.gsHome(), "toolkit")
        try Files.mkdir(pointed)
        try Files.mkdir(Config.userStudioHome)
        try Files.write(Files.join(Config.userStudioHome, "toolkit"), pointed + "\n")       // the owner's pointer file
        XCTAssertEqual(Config.toolkit(), pointed)
        try Files.write(Files.join(Config.gsHome(), "toolkit"), Files.join(tmp, "missing"))  // a stale pointer is skipped
        XCTAssertEqual(Config.toolkit(), pointed)
        try FileManager.default.removeItem(atPath: dir)
        try Files.mkdir(dir)                                                                   // GAME_STUDIO_HOME's own copy wins
        XCTAssertEqual(Config.toolkit(), Files.resolve(dir))
        setenv("GAME_STUDIO_TOOLKIT", pointed, 1)                                              // and the env override beats both
        XCTAssertEqual(Config.toolkit(), pointed)
        setenv("GAME_STUDIO_TOOLKIT", Files.join(tmp, "nope"), 1)
        XCTAssertEqual(Config.toolkit(), Files.resolve(dir))
    }
}
