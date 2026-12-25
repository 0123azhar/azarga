// The config files of other apps are their owners': the studio changes its own entry and nothing around it.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class ConfigFileTests: Base {
    let entry: JSON = ["command": "/Apps/studio", "args": ["mcp"]]

    /// Set and removed again, a file is what it was. What is around the entry never moves.
    func testAnEntryComesAndGoesWithoutATrace() throws {
        let files = [
            "{\n  // mine\n  \"theme\": \"dark\", /* why */\n  \"zoom\": 1.0,\n  \"mcpServers\": {\n    \"b\": {\"command\": \"x\"}, // first\n    \"a\": {\"command\": \"y\"} // last\n  }\n}\n",
            "{\n\t\"z\": 1,\n\t\"mcpServers\": {\n\t\t\"b\": {\n\t\t\t\"command\": \"x\"\n\t\t},\n\t},\n}",
            "{\"z\": 1, \"mcpServers\": {\"b\": {\"command\": \"x\"}}, \"a\": 2}",
            "{\r\n    \"mcpServers\": {\r\n        \"b\": {}\r\n    },\r\n    \"a\": 1e3\r\n}\r\n",
            "{\n  \"mcpServers\": {\n    \"b\": 1}\n}",
            "\u{FEFF}{\n  \"mcpServers\": {\n    \"b\": \"a, } // no comment\"\n    /* two\n       lines */\n  }\n}\n",
        ]
        for text in files {
            let with = try ConfigFile.json(text, ["mcpServers", "game-studio"], to: entry)
            XCTAssertEqual(ConfigFile.value(with, ["mcpServers", "game-studio"]), entry, with)
            XCTAssertEqual(try ConfigFile.json(with, ["mcpServers", "game-studio"], to: nil), text)
            XCTAssertEqual(try ConfigFile.json(with, ["mcpServers", "game-studio"], to: entry), with, "once is enough")
        }
    }

    func testAnEntryIsMadeWhereNothingWas() throws {
        for text in ["", "\n", "{}", "{ }", "{\n}", "{\n  // nothing yet\n}\n", "// only this\n", "{\"mcp\": {}}", "{\n  \"mcp\": {\"servers\": {}}\n}", "{\"mcp\": {\"servers\": {\"a\": 1,},},}"] {
            let with = try ConfigFile.json(text, ["mcp", "servers", "game-studio"], to: entry)
            XCTAssertEqual(ConfigFile.value(with, ["mcp", "servers", "game-studio"]), entry, with)
            for comment in ["// nothing yet", "// only this"] where text.contains(comment) { XCTAssertTrue(with.contains(comment), with) }
            XCTAssertNil(ConfigFile.value(try ConfigFile.json(with, ["mcp", "servers", "game-studio"], to: nil), ["mcp", "servers", "game-studio"]))
        }
        XCTAssertEqual(try ConfigFile.json("{\n\t\"a\": 1\n}\n", ["m", "s"], to: ["x": 1]), "{\n\t\"a\": 1,\n\t\"m\": {\n\t\t\"s\": {\n\t\t\t\"x\": 1\n\t\t}\n\t}\n}\n", "in the file's own indentation")
    }

    func testWhatCannotBeChangedSafelyIsLeftAlone() throws {
        for text in ["{broken", "[1]", "{\"a\": 1} x", "{\"mcpServers\": [1]}", "{\"mcpServers\": \"x\"}", String(repeating: "[", count: 60_000)] {
            XCTAssertThrowsError(try ConfigFile.json(text, ["mcpServers", "game-studio"], to: entry), text.cut(40))
        }
        XCTAssertEqual(try ConfigFile.json("{\"mcpServers\": null, \"a\": 1}", ["mcpServers", "game-studio"], to: nil), "{\"mcpServers\": null, \"a\": 1}")
        let twice = "{\"s\": {\"game-studio\": 1, \"b\": 2, \"game-studio\": 3}}"
        XCTAssertEqual(try ConfigFile.json(twice, ["s", "game-studio"], to: nil), "{\"s\": {\"b\": 2}}")
    }

    /// Made-up files with comments and commas in odd places: only the entry differs, whatever they look like.
    func testAnyFileKeepsEverythingElse() throws {
        var seed: UInt64 = 7
        func roll(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        func gap() -> String { ["", " ", "\n", "\n  ", "/* c } */", " // x, \"y\"\n", "\t"][roll(7)] }
        func value(_ depth: Int) -> String {
            switch roll(depth > 2 ? 4 : 6) {
            case 0: return "\(roll(100)).50"
            case 1: return "\"t\\\"e//xt\""
            case 2: return "null"
            case 3: return "true"
            case 4: return "[" + (0..<roll(3)).map { _ in gap() + value(depth + 1) + gap() }.joined(separator: ",") + "]"
            default: return object(depth + 1, [])
            }
        }
        func object(_ depth: Int, _ more: [String]) -> String {
            let members = (0..<roll(4)).map { "\"k\($0)\"\(gap()):\(gap())\(value(depth))\(gap())" } + more
            return "{" + gap() + members.joined(separator: "," + gap()) + (!members.isEmpty && roll(2) == 0 ? "," : "") + gap() + "}"
        }
        for n in 0..<400 {
            let text = object(0, roll(2) == 0 ? [] : ["\"servers\":\(gap())\(object(1, []))"])
            let path = ["servers", "game-studio"], with = try ConfigFile.json(text, path, to: entry), without = try ConfigFile.json(with, path, to: nil)
            XCTAssertEqual(ConfigFile.value(with, path), entry, "\(n): \(text)")
            for k in 0..<4 { XCTAssertEqual(ConfigFile.value(with, ["k\(k)"]), ConfigFile.value(text, ["k\(k)"]), "\(n): \(text)") }
            for k in 0..<4 { XCTAssertEqual(ConfigFile.value(without, ["servers", "k\(k)"]), ConfigFile.value(text, ["servers", "k\(k)"]), "\(n): \(text)") }
        }
    }

    // ------------------------------------------------------------ the file itself

    func testALinkStaysALinkAndPermissionsStay() throws {
        let real = Files.join(tmp, "dotfiles.json"), link = Files.join(tmp, "app.json"), fm = FileManager.default
        try Files.write(real, "{\"a\": 1}")
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: real)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: real)
        XCTAssertTrue(try ConfigFile.change(link) { try ConfigFile.json($0, ["s", "x"], to: 1) })
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: link), real)
        XCTAssertEqual(ConfigFile.value(Files.read(real)!, ["s", "x"]), 1)
        XCTAssertEqual((try fm.attributesOfItem(atPath: real)[.posixPermissions] as? NSNumber)?.intValue, 0o640)
        XCTAssertEqual(Files.read(link + ".bak-studio"), "{\"a\": 1}", "a copy, not another link")
        XCTAssertFalse(try ConfigFile.change(link) { $0 }, "nothing to change")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: tmp).filter { $0.contains(".studio-") }, [], "nothing is left lying about")
    }

    /// Claude Code rewrites its file all the time. What it wrote between our reading and our writing must not be lost.
    func testWhatTheAppWritesMeanwhileIsKept() throws {
        let file = Files.join(tmp, "live.json")
        try Files.write(file, "{\"n\": 1}")
        var turns = 0
        try ConfigFile.change(file) { text in
            turns += 1
            if turns == 1 { try Files.write(file, "{\"n\": 2}") }
            return try ConfigFile.json(text, ["s", "x"], to: 1)
        }
        XCTAssertEqual(turns, 2)
        XCTAssertEqual(ConfigFile.value(Files.read(file)!, ["n"]), 2)
        XCTAssertEqual(ConfigFile.value(Files.read(file)!, ["s", "x"]), 1)
        XCTAssertThrowsError(try ConfigFile.change(file) { text in turns += 1; try Files.write(file, "{\"n\": \(turns)}"); return text + " " }, "an app that never rests")
        try Data([0x7B, 0xFF, 0x7D]).write(to: URL(fileURLWithPath: file))
        XCTAssertThrowsError(try ConfigFile.change(file) { _ in "{}" }, "not text")
    }

    // ------------------------------------------------------------ TOML

    let keys: [ConfigFile.Key] = [.init("command", "\"/Apps/studio\""), .init("args", "[\"mcp\"]"), .init("tool_timeout_sec", "1800", keep: true)]

    /// Codex keeps "always allow" of a tool in a table below the server's. Left behind, it was a server without a command, and Codex did not start.
    func testCodexLosesAllOfTheEntryAndNothingElse() throws {
        let text = """
        model = "gpt-5"
        notes = \"\"\"
        [mcp_servers.game-studio]
        in a text\"\"\"

        [mcp_servers.game-studio]
        command = "/old/studio"
        args = [
          "mcp", # a [bracket]
        ]
        tool_timeout_sec = 60

        [mcp_servers.game-studio.tools.queue_work]
        approval_mode = "approve"

        # the owner's documents
        [mcp_servers."docs.site"]
        command = "x"

        """
        let without = try ConfigFile.toml(text, ["mcp_servers", "game-studio"], to: nil)
        XCTAssertEqual(without, """
        model = "gpt-5"
        notes = \"\"\"
        [mcp_servers.game-studio]
        in a text\"\"\"

        # the owner's documents
        [mcp_servers."docs.site"]
        command = "x"

        """)
        let with = try ConfigFile.toml(text, ["mcp_servers", "game-studio"], to: keys)
        XCTAssertEqual(with, text.replacingOccurrences(of: "\"/old/studio\"", with: "\"/Apps/studio\""),
                       "what was allowed, the owner's own limit and what is right already stay")
        XCTAssertEqual(ConfigFile.tomlValue(text, ["mcp_servers", "game-studio"], "args"), ["mcp"])
        XCTAssertEqual(ConfigFile.tomlValue(with, ["mcp_servers", "game-studio"], "tool_timeout_sec"), 60)
        XCTAssertNil(ConfigFile.tomlValue(without, ["mcp_servers", "game-studio"], "command"))
        for file in ["", "model = \"x\"\n", "a = 1\r\n[t]\r\nb = 2\r\n"] {
            let added = try ConfigFile.toml(file, ["mcp_servers", "game-studio"], to: keys)
            XCTAssertEqual(ConfigFile.tomlValue(added, ["mcp_servers", "game-studio"], "command"), "/Apps/studio", added)
            XCTAssertEqual(try ConfigFile.toml(added, ["mcp_servers", "game-studio"], to: nil), file)
        }
    }

    func testCodexEntriesInAnotherFormAreLeftAlone() throws {
        for text in ["mcp_servers.game-studio.command = \"x\"\n", "[mcp_servers]\ngame-studio = { command = \"x\" }\n", "mcp_servers = {}\n"] {
            XCTAssertThrowsError(try ConfigFile.toml(text, ["mcp_servers", "game-studio"], to: keys), text)
        }
        XCTAssertEqual(try ConfigFile.toml("[mcp_servers.'game-studio'] # mine\ncommand='x'\n", ["mcp_servers", "game-studio"], to: nil), "")
        XCTAssertEqual(ConfigFile.tomlValue("[mcp_servers.game-studio]\ncommand = 'C:\\x' # y\nenabled = false\n", ["mcp_servers", "game-studio"], "command"), "C:\\x")
    }
}
