// Connections that prove themselves: how an entry is written for each app, what is wrong with it, and what a check finds.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class ConnectionTests: Base {
    private var home: String { Files.join(tmp, "home") }
    private func studio(_ name: String = "studio") throws -> String {
        let p = Files.join(tmp, name)
        try Files.write(p, "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p)
        return p
    }
    private func row(_ id: String, _ studio: String) -> JSON { Connections.links([], home: home, github: "off", studio: studio).first { $0["id"].s == id } ?? .null }

    /// Every app of the catalogue takes the entry, shows it, and gives it back.
    func testEveryAppOfTheCatalogueConnectsAndLetsGo() throws {
        let me = try studio()
        for h in Harness.all {
            if Connections.get(h.id) == nil { XCTAssertTrue(Connections.addClient(preset: h.id, studio: me, home: home).hasPrefix("OK"), h.id) }
            else { XCTAssertTrue(Connections.setActive(h.id, true, studio: me, home: home).hasPrefix("OK"), h.id) }
            let c = try XCTUnwrap(Connections.get(h.id)), e = try XCTUnwrap(Connections.launch(c, home: home), h.id)
            XCTAssertEqual([e.command] + e.args, [me, "mcp", "--role", "owner"], h.id)
            XCTAssertTrue(e.on)
            XCTAssertNil(Connections.trouble(c, home: home, studio: me), h.id)
            XCTAssertTrue(Connections.setActive(h.id, false, studio: me, home: home).hasPrefix("OK"), h.id)
            XCTAssertFalse(Connections.isActive(h.id, home: home), h.id)
            XCTAssertFalse(Files.read(Connections.file(c, home))!.contains("game-studio"), h.id)
        }
        XCTAssertEqual(Set(Harness.all.map(\.id)).count, Harness.all.count)
    }

    /// opencode reads the last rule that fits, so the order of its file is its meaning; and its first version kept servers one level higher.
    func testOpencodeKeepsItsOrderAndItsVersion() throws {
        let me = try studio(), file = Files.join(home, ".config/opencode/opencode.jsonc")
        try Files.write(file, "{\n  // rules\n  \"permission\": {\"*\": \"ask\", \"bash\": \"allow\", \"a\": \"deny\"}\n}\n")
        XCTAssertTrue(Connections.addClient(preset: "opencode", studio: me, home: home).hasPrefix("OK"))
        let text = Files.read(file)!
        XCTAssertTrue(text.hasPrefix("{\n  // rules\n  \"permission\": {\"*\": \"ask\", \"bash\": \"allow\", \"a\": \"deny\"}"), text)
        XCTAssertEqual(ConfigFile.value(text, ["mcp", "servers", "game-studio", "command"])?.strings, [me, "mcp", "--role", "owner"])
        XCTAssertFalse(Files.exists(Files.join(home, ".config/opencode/opencode.json")), "the file that is there is the one")
        try Files.write(file, "{\"mcp\": {\"docs\": {\"type\": \"local\", \"command\": [\"x\"]}}}")
        XCTAssertTrue(Connections.setActive("opencode", true, studio: me, home: home).hasPrefix("OK"))
        XCTAssertNotNil(ConfigFile.value(Files.read(file)!, ["mcp", "game-studio"]))
        XCTAssertTrue(Connections.isActive("opencode", home: home))
    }

    func testWhatIsWrongWithAnEntryIsSaidAndRepaired() throws {
        let me = try studio(), other = try studio("copy"), cursor = Files.join(home, ".cursor/mcp.json")
        XCTAssertTrue(Connections.addClient(preset: "cursor", studio: me, home: home).hasPrefix("OK"))
        func entry(_ command: String, _ more: String = "") throws { try Files.write(cursor, "{\"mcpServers\": {\"game-studio\": {\"command\": \"\(command)\", \"args\": [\"mcp\", \"--role\", \"owner\"]\(more)}}}") }
        for (command, more, word) in [("/gone/studio", "", "no longer there"), (other, "", "another copy"), (me, ", \"disabled\": true", "switched off")] {
            try entry(command, ", \"autoApprove\": [\"studio_overview\"]" + more)
            XCTAssertTrue(row("cursor", me)["trouble"]["say"].s.contains(word), "\(row("cursor", me)["trouble"])")
            XCTAssertEqual(row("cursor", me)["trouble"]["fix"].s, "repair")
            XCTAssertTrue(Connections.repair("cursor", studio: me, home: home).hasPrefix("OK"))
            XCTAssertTrue(row("cursor", me)["trouble"].isNull)
            XCTAssertNil(ConfigFile.value(Files.read(cursor)!, ["mcpServers", "game-studio", "disabled"]))
            XCTAssertEqual(ConfigFile.value(Files.read(cursor)!, ["mcpServers", "game-studio", "autoApprove"])?.strings, ["studio_overview"], "what the owner allowed stays")
        }
        try FileManager.default.createSymbolicLink(atPath: Files.join(tmp, "link"), withDestinationPath: me)
        try entry(Files.join(tmp, "link"))
        XCTAssertTrue(row("cursor", me)["trouble"].isNull, "a link to this studio is this studio")
        try Files.write(cursor, "{broken")
        XCTAssertTrue(row("cursor", me)["trouble"]["say"].s.contains("cannot be read"))
        XCTAssertEqual(row("cursor", me)["trouble"]["fix"].s, "open")
        XCTAssertTrue(Connections.setActive("codex", true, studio: me, home: home).hasPrefix("OK"))
        let toml = Files.join(home, ".codex/config.toml")
        try Files.write(toml, Files.read(toml)! + "enabled = false\n")
        XCTAssertTrue(row("codex", me)["trouble"]["say"].s.contains("switched off"))
        XCTAssertTrue(Connections.repair("codex", studio: me, home: home).hasPrefix("OK"))
        XCTAssertTrue(row("codex", me)["trouble"].isNull)
    }

    func testAppsOnThisMacAreOffered() throws {
        let before = Harness.found
        defer { Harness.found = before }
        Harness.found = { h, _ in ["cursor", "codex"].contains(h.id) }
        XCTAssertEqual(Connections.offers(home: home).filter { $0["found"].truthy }.map { $0["id"].s }, ["cursor"])
        XCTAssertTrue(Connections.offers(home: home).contains { $0["id"].s == "zed" && !$0["found"].truthy })
        XCTAssertTrue(row("codex", "s")["found"].truthy)
        XCTAssertFalse(row("vscode", "s")["found"].truthy)
        XCTAssertTrue(Connections.addClient(preset: "cursor", studio: "s", home: home).hasPrefix("OK"))
        XCTAssertFalse(Connections.offers(home: home).contains { $0["id"].s == "cursor" })
    }

    /// "amp.mcpServers" is one name, as in the settings of VS Code; "mcp.servers" of an own app leads deeper when its file is like that.
    func testADotInTheServersKey() throws {
        let me = try studio(), flat = Files.join(home, "amp.json"), deep = Files.join(home, "deep.json")
        try Files.write(flat, "{\"amp.mcpServers\": {\"docs\": {\"command\": \"x\"}}}")
        try Files.write(deep, "{\"mcp\": {\"servers\": {}}}")
        for (name, file, at) in [("Amp", flat, ["amp.mcpServers"]), ("Deep", deep, ["mcp", "servers"])] {
            XCTAssertTrue(Connections.addClient(name: name, path: file, key: at.joined(separator: "."), studio: me, home: home).hasPrefix("OK"))
            XCTAssertNotNil(ConfigFile.value(Files.read(file)!, at + ["game-studio"]), Files.read(file)!)
            XCTAssertTrue(Connections.isActive(name.lowercased(), home: home))
        }
        XCTAssertNotNil(ConfigFile.value(Files.read(flat)!, ["amp.mcpServers", "docs"]))
        XCTAssertNil(ConfigFile.value(Files.read(flat)!, ["amp"]))
        try Files.write(flat, "{}")
        XCTAssertTrue(Connections.setActive("amp", true, studio: me, home: home).hasPrefix("OK"))
        XCTAssertNotNil(ConfigFile.value(Files.read(flat)!, ["amp.mcpServers", "game-studio"]))
    }

    /// Without another server its file does not tell which opencode reads it; the program does.
    func testAnEmptyFileOfOpencode() throws {
        let me = try studio(), before = Harness.oldOpencode
        defer { Harness.oldOpencode = before }
        for (old, at) in [(true, ["mcp", "game-studio"]), (false, ["mcp", "servers", "game-studio"])] {
            Harness.oldOpencode = { old }
            let file = Files.join(home, ".config/opencode/opencode.json")
            try Files.write(file, "{}")
            XCTAssertTrue((Connections.get("opencode") == nil ? Connections.addClient(preset: "opencode", studio: me, home: home) : Connections.setActive("opencode", true, studio: me, home: home)).hasPrefix("OK"))
            XCTAssertNotNil(ConfigFile.value(Files.read(file)!, at), Files.read(file)!)
            XCTAssertTrue(Connections.isActive("opencode", home: home))
        }
    }

    /// `studio connect cursor` and the page speak of the same apps.
    func testAnAppAttachedByTheCommandIsListed() throws {
        let me = try studio()
        XCTAssertNil(Connections.get("cursor"))
        XCTAssertTrue(OwnerMCP.connect("cursor", remove: false, studio: me, home: home).allSatisfy { $0.hasPrefix("OK") })
        XCTAssertTrue(row("cursor", me)["active"].truthy)
        XCTAssertTrue(OwnerMCP.connect("cursor", remove: true, studio: me, home: home).allSatisfy { $0.hasPrefix("OK") })
        XCTAssertFalse(row("cursor", me)["active"].truthy)
    }

    // ------------------------------------------------------------ the check

    func testACheckStartsWhatTheAppWouldStart() throws {
        let me = try studio(), before = ConnectionCheck.ask
        defer { ConnectionCheck.ask = before }
        var asked: [ConnectionCheck.Launch] = []
        ConnectionCheck.ask = { _, l in asked.append(l); return ["studio_overview", "queue_work"] }
        XCTAssertTrue(Connections.setActive("claude-code", true, studio: me, home: home).hasPrefix("OK"))
        let r = ConnectionCheck.run("claude-code", studio: me, home: home)
        XCTAssertTrue(r["ok"].truthy, r["say"].s)
        XCTAssertEqual(r["tools"].int, 2)
        XCTAssertEqual(asked.first?.command, me)
        XCTAssertEqual(asked.first?.env["PATH"], "/usr/bin:/bin:/usr/sbin:/sbin", "an app started from the Finder has no more than this")
        XCTAssertEqual(ConnectionCheck.last()["claude-code"]["tools"].int, 2, "kept for the page")
        XCTAssertEqual(row("claude-code", me)["check"]["tools"].int, 2)
        // what the config already tells needs no start
        try FileManager.default.removeItem(atPath: me)
        XCTAssertTrue(ConnectionCheck.run("claude-code", studio: me, home: home)["say"].s.contains("no longer there"))
        XCTAssertEqual(asked.count, 1)
        // an answer counts only for the entry it was given for
        XCTAssertTrue(Connections.setActive("claude-code", true, studio: try studio("newer"), home: home).hasPrefix("OK"))
        XCTAssertTrue(row("claude-code", Files.join(tmp, "newer"))["check"].isNull)
    }

    func testACheckSaysWhyItFailed() throws {
        let me = try studio(), before = (ConnectionCheck.ask, ConnectionCheck.verdict)
        defer { (ConnectionCheck.ask, ConnectionCheck.verdict) = before }
        ConnectionCheck.ask = { _, _ in throw StudioError.value("it closed the connection") }
        XCTAssertTrue(Connections.addServer(name: "Docs", target: "\(me) serve").hasPrefix("OK"))
        let r = ConnectionCheck.run("docs", studio: me, home: home)
        XCTAssertFalse(r["ok"].truthy)
        XCTAssertTrue(r["say"].s.contains("it closed the connection"), r["say"].s)
        XCTAssertEqual(row("docs", me)["trouble"]["say"].s, r["say"].s, "a check that failed is a trouble")
        XCTAssertTrue(Connections.addServer(name: "Gone", target: "no-such-command-here x").hasPrefix("OK"))
        XCTAssertTrue(ConnectionCheck.run("gone", studio: me, home: home)["say"].s.contains("not found"))
        ConnectionCheck.ask = { _, _ in ["a"] }
        ConnectionCheck.verdict = { _ in "blocked by requirements" }                      // the app's own word, for instance under an organisation's rules
        XCTAssertTrue(Connections.setActive("codex", true, studio: me, home: home).hasPrefix("OK"))
        XCTAssertTrue(ConnectionCheck.run("codex", studio: me, home: home)["say"].s.contains("blocked by requirements"))
        XCTAssertFalse(ConnectionCheck.run("nothing", studio: me, home: home)["ok"].truthy)
        XCTAssertFalse(row("codex", me)["trouble"].isNull)
        XCTAssertTrue(Connections.links([["client": "codex", "since": .double(now())]], home: home, github: "off", studio: me).first { $0["id"].s == "codex" }!["trouble"].isNull, "it is connected now, so the old no is out of date")
        XCTAssertFalse(Connections.links([["client": "codex", "since": .double(now() - 3600)]], home: home, github: "off", studio: me).first { $0["id"].s == "codex" }!["trouble"].isNull,
                       "it connected before that check, which says nothing about its entry now")
        GitHubBridge.shared.reset()
        GitHubBridge.transport = { _ in throw StudioError.value("github-mcp-server closed the connection") }
        XCTAssertFalse(ConnectionCheck.run("github", studio: me, home: home)["ok"].truthy)
        XCTAssertFalse(Connections.links([], home: home, github: "on", studio: me).first { $0["id"].s == "github" }!["trouble"].isNull, "signed in is not the same as working")
        XCTAssertNil(ConnectionCheck.runAll()["vscode-tools"], "no window of VS Code is open, which is no fault")
        XCTAssertTrue(ConnectionCheck.refusal("Error: No MCP server named 'game-studio' found.", "Codex", "CODEX_HOME")!.contains("CODEX_HOME"))
        XCTAssertEqual(ConnectionCheck.refusal("\n  blocked by your organisation\nmore", "Codex", "CODEX_HOME"), "blocked by your organisation")
    }

    /// The studio's own check is no app, and it must not wake Xcode.
    func testTheCheckIsNotTakenForAnApp() throws {
        let server = OwnerMCP()
        _ = server.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["clientInfo": ["name": J(ConnectionCheck.client)]]])
        XCTAssertEqual(Presence.sessions(), [])
        _ = server.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["clientInfo": ["name": "claude-code"]]])
        XCTAssertEqual(Presence.sessions().count, 1)
        Presence.clear()
        _ = server.call("studio_overview")
        XCTAssertEqual(try DB.one("SELECT data FROM audit WHERE event='mcp.call' ORDER BY seq DESC LIMIT 1").flatMap { JSON.parse($0["data"].s) }?["client"].s, "claude-code", "the log says which app asked")
        XCTAssertEqual(Connections.use(home: home)["claude-code"]["calls"].int, 1)
    }

    func testACommandWithSpacesIsOneWord() throws {
        XCTAssertTrue(Connections.addServer(name: "Disk", target: "\"/Volumes/My Disk/server\" --root '/a b' c\\ d").hasPrefix("OK"))
        let c = try XCTUnwrap(Connections.get("disk"))
        XCTAssertEqual([c["command"].s] + c["args"].strings, ["/Volumes/My Disk/server", "--root", "/a b", "c d"])
        XCTAssertEqual(Connections.words(Connections.target(c)), ["/Volumes/My Disk/server", "--root", "/a b", "c d"], "shown so that it can be saved again")
    }
}
