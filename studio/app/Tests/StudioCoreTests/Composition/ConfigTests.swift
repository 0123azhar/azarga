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

/// The app, the CLI and the agents' MCP servers share config.json, so whatever one of them stores is what the next `get` of all gives.
final class ConfigFreshnessTests: Base {
    private var file: String { Files.join(Config.home(), "config.json") }

    /// Same length and the same times, as after two edits within one tick of the file system's clock: only the content says that it changed.
    func testSeesAnEditThatLeavesSizeAndTimesAsTheyWere() throws {
        let then = Date(timeIntervalSince1970: 1_700_000_000)
        for n in [3, 5, 4, 9] {
            let h = try XCTUnwrap(FileHandle(forWritingAtPath: file))           // in place, so it is the same file too
            try h.truncate(atOffset: 0)
            try h.write(contentsOf: Data("{\"tick_s\": \(n)}".utf8))
            try h.close()
            try FileManager.default.setAttributes([.modificationDate: then], ofItemAtPath: file)
            XCTAssertEqual(Config.get("tick_s").int, n)
        }
    }

    func testSeesAFileThatTakesItsPlaceAndOneThatIsGone() throws {
        for n in 1...20 {
            let next = file + ".next"
            try Files.write(next, "{\"tick_s\": \(n)}")
            XCTAssertEqual(rename(next, file), 0)
            XCTAssertEqual(Config.get("tick_s").int, n)
        }
        try FileManager.default.removeItem(atPath: file)
        XCTAssertEqual(Config.get("tick_s").int, 5, "the default")
        XCTAssertNil(Config.damage())
        try Config.set("tick_s", 8)
        XCTAssertEqual(Config.get("tick_s").int, 8)
    }

    /// Damage is found at once, no setting of the owner applies while it lasts, and all do again after it.
    func testDamageComesAndGoesWithTheFile() throws {
        try Config.set("tick_s", 7)
        let good = try XCTUnwrap(Files.read(file))
        for _ in 0..<2 {
            XCTAssertNil(Config.damage())
            XCTAssertEqual(Config.get("tick_s").int, 7)
            try Files.write(file, good + "}")
            XCTAssertEqual(Config.get("tick_s").int, 5)
            XCTAssertTrue(Config.damage()?.contains("is not valid JSON") == true)
            try Files.write(file, good)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        XCTAssertTrue(Config.damage()?.contains("cannot be read") == true)
        XCTAssertEqual(Config.get("tick_s").int, 5)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        XCTAssertNil(Config.damage())
        XCTAssertEqual(Config.get("tick_s").int, 7)
    }

    func testEachStudioHomeHasItsOwn() throws {
        try Config.set("tick_s", 7)
        let home = Config.gsHome()
        setenv("GAME_STUDIO_HOME", Files.join(tmp, "second"), 1)
        XCTAssertEqual(Config.get("tick_s").int, 5)
        setenv("GAME_STUDIO_HOME", home, 1)
        XCTAssertEqual(Config.get("tick_s").int, 7)
    }

    /// One state of the window reads settings some hundred times. Each time parsed 6 KB of defaults and looked for the toolkit on disk.
    func testReadingASettingParsesOnlyWhatChanged() throws {
        try Config.set("tick_s", 7)
        _ = Config.get("tick_s")
        let before = Config.parsed
        for _ in 0..<50 { _ = Config.get("tick_s"); _ = Config.get("providers.claude.models"); _ = Config.damage() }
        XCTAssertEqual(Config.parsed, before)
        try Config.set("tick_s", 8)
        XCTAssertEqual(Config.get("tick_s").int, 8)
        XCTAssertGreaterThan(Config.parsed, before)
    }

    /// Where new apps go depends on where the toolkit is, which has nothing to do with the file.
    func testTheFolderForNewAppsFollowsTheToolkit() throws {
        let old = env("GAME_STUDIO_TOOLKIT")
        addTeardownBlock { if let old { setenv("GAME_STUDIO_TOOLKIT", old, 1) } else { unsetenv("GAME_STUDIO_TOOLKIT") } }
        for name in ["one", "two"] {
            let kit = Files.join(tmp, name, "repo", "plugins", "game-studio")
            try Files.mkdir(kit)
            setenv("GAME_STUDIO_TOOLKIT", kit, 1)
            XCTAssertEqual(Config.get("products_dir").s, Files.join(tmp, name))
            XCTAssertEqual(Config.load()["products_dir"].s, Files.join(tmp, name))
        }
        try Config.set("products_dir", "/elsewhere")
        XCTAssertEqual(Config.get("products_dir").s, "/elsewhere")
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
