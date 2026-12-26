// Owner MCP (chat apps): tools over JSON-RPC, approvals refused, stuck work answerable, and `studio connect` config writers.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class OwnerMCPTests: Base {
    var w = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        w = try project()
    }

    func rpc(_ m: OwnerMCP, _ name: String, _ args: JSON = [:]) -> String {
        m.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": J(name), "arguments": args]])!["result"]["content"][0]["text"].s
    }

    // A chat app calls an app what its owner calls it.
    func testAnAppIsFoundByItsNameAsTyped() throws {
        _ = try Projects.new("Café Timer", parent: tmp, scaffold: false)
        let m = OwnerMCP()
        XCTAssertTrue(rpc(m, "queue_work", ["app": "Café Timer", "kind": "feature", "title": "Share a recipe"]).hasPrefix("OK"))
        XCTAssertEqual(try DB.one("SELECT project FROM work WHERE title='Share a recipe'")?["project"].s, "cafe-timer")
        XCTAssertTrue(rpc(m, "set_preference", ["project": "Cafe Timer", "key": "tone", "value": "short"]).hasPrefix("OK"))
        XCTAssertEqual(try Prefs.list("cafe-timer").map { $0["project"].s }, ["cafe-timer"])
        XCTAssertTrue(rpc(m, "queue_work", ["app": "Tea Timer", "kind": "feature", "title": "x"]).contains("Tea Timer"))
    }

    func testDirectModeGivesOnlyTheStudioAgentAppDo() throws {
        XCTAssertFalse(OwnerMCP(actor: "agent:chat@claude").toolNames.contains("app_do"))               // off by default
        XCTAssertFalse(StudioAgent.system(direct: false).contains("Direct mode is on"))
        try StudioAgent.setDirect(true)
        XCTAssertTrue(StudioAgent.status()["direct"].truthy)
        XCTAssertFalse(OwnerMCP(actor: "remote").toolNames.contains("app_do"))                          // never for remote or chat apps
        XCTAssertFalse(OwnerMCP().toolNames.contains("app_do"))
        let sys = StudioAgent.system(direct: true)
        XCTAssertTrue(sys.contains("Direct mode is on") && !sys.contains("You have no shell"))
        let dir = Files.join(tmp, "direct")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        _ = try project("direct", workdir: dir)
        let m = OwnerMCP(actor: "agent:chat@claude")
        XCTAssertTrue(rpc(m, "app_do", ["app": "direct", "tool": "help"]).contains("file_write(path, content)"))
        XCTAssertTrue(rpc(m, "app_do", ["app": "direct", "tool": "file_write", "args": ["path": "App/a.txt", "content": "hi"]]).hasPrefix("OK"))
        XCTAssertEqual(try String(contentsOfFile: dir + "/App/a.txt", encoding: .utf8), "hi")
        XCTAssertTrue(rpc(m, "app_do", ["app": "direct", "tool": "file_write", "args": ["path": "../x", "content": "hi"]]).hasPrefix("FAIL"))
        try StudioAgent.setDirect(false)                                                                    // switched off mid-run: refused
        XCTAssertTrue(rpc(m, "app_do", ["app": "direct", "tool": "file_read", "args": ["path": "App/a.txt"]]).hasPrefix("FAIL"))
    }

    func testToolsListAndOverviewAndQueueAndSpecialist() throws {
        let m = OwnerMCP()
        let full = m.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])!["result"]["tools"].arr
        XCTAssertTrue(full.first { $0["name"].s == "studio_overview" }!["annotations"]["readOnlyHint"].truthy)
        XCTAssertTrue(full.first { $0["name"].s == "decide" }!["annotations"]["destructiveHint"].truthy)
        XCTAssertFalse(full.first { $0["name"].s == "queue_work" }!["annotations"]["readOnlyHint"].truthy)
        let listed = full.map { $0["name"].s }
        XCTAssertEqual(Set(listed), Set(m.toolNames))
        XCTAssertTrue(rpc(m, "studio_overview").hasPrefix("OK"))
        XCTAssertTrue(rpc(m, "queue_work", ["app": "demo", "kind": "feature", "title": "Add a pause menu", "os": "macos"]).hasPrefix("OK"))
        let item = try XCTUnwrap(DB.one("SELECT payload FROM work WHERE title='Add a pause menu'"))
        XCTAssertEqual(JSON.parse(item["payload"].str)?["platform"].s, "macos")
        XCTAssertTrue(rpc(m, "queue_work", ["app": "demo", "kind": "deploy", "title": "x"]).hasPrefix("FAIL"))
        XCTAssertTrue(rpc(m, "set_specialist", ["specialist": "apple_engineering", "effort": "high", "app": "demo", "os": "macos"]).hasPrefix("OK"))
        XCTAssertEqual(Config.get("routing.scoped")["app:demo|os:macos"]["apple_engineering"]["effort"].s, "high")
        XCTAssertTrue(rpc(m, "set_specialist", ["specialist": "apple_engineering", "app": "demo", "os": "macos", "clear": true]).hasPrefix("OK"))
        XCTAssertTrue(Config.get("routing.scoped").obj.isEmpty)
        XCTAssertTrue(rpc(m, "set_specialist", ["effort": "high"]).contains("missing argument 'specialist'"))
        // "instructions" is called "details" here. Ignored without a word, the work was queued without them.
        let odd = rpc(m, "queue_work", ["app": "demo", "kind": "fix", "title": "Odd", "instructions": "Steps: …"])
        XCTAssertTrue(odd.hasPrefix("FAIL") && odd.contains("unknown argument 'instructions'; it takes app, kind, title, os, details"), odd)
        XCTAssertNil(try DB.one("SELECT id FROM work WHERE title='Odd'"))
        XCTAssertTrue(rpc(m, "queue_work", ["project": "demo", "name": "x"]).contains("unknown arguments 'name', 'project'"), "what is wrong comes before what is missing")
        XCTAssertTrue(rpc(m, "studio_overview", ["verbose": true]).hasPrefix("OK"), "nothing is lost where there is nothing to say")
        XCTAssertTrue(try dumpRows("SELECT * FROM audit WHERE actor='chat'").contains("queue_work"))
    }

    func testAuthenticatedOwnerCanAnswerApprovalsAndRetryStuckWork() throws {
        let m = OwnerMCP(actor: "remote")
        try DB.workSet(w, ["state": "waiting_approval"])
        let (id, _) = try Approvals.request("demo", "upload", SCOPE, workId: w, summary: "Upload build 7")
        try DB.workSet(w, ["blocker": J("approval \(id)")])
        let out = rpc(m, "decide", ["work": .int(w), "choice": J(Decide.approve)])
        XCTAssertTrue(out.hasPrefix("OK") && out.contains("approved"), out)
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", id)?["state"].s, "approved")
        try DB.workSet(w, ["state": "failed", "blocker": "tests failed"])
        let starter = Decide.starter
        Decide.starter = {}
        defer { Decide.starter = starter }
        let retried = rpc(m, "decide", ["work": .int(w), "choice": J(Decide.retry)])
        XCTAssertTrue(retried.hasPrefix("OK") && retried.contains(". The studio has started working."), retried)                      // two sentences ran together
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued")
        try Files.write(Files.join(Config.home(), "config.json"), "{]")                                                             // the default allows remote approvals
        XCTAssertFalse(OwnerMCP(actor: "remote").approves)
    }

    /// A work item that waits for the owner's approval of an upload.
    func waitForApproval() throws -> String {
        try DB.workSet(w, ["state": "waiting_approval"])
        let (id, _) = try Approvals.request("demo", "upload", SCOPE, workId: w, summary: "Upload build 7")
        try DB.workSet(w, ["blocker": J("approval \(id)")])
        return id
    }

    // Each of these was answered with OK: the work then ran for no OS, from the first step, or failed at every run on a model that nobody has.
    func testWhatDoesNotExistIsRefused() throws {
        let m = OwnerMCP()
        for (tool, args, why) in [("queue_work", ["kind": "fix", "title": "x", "os": "andriod"], "unknown OS andriod (choose from ios, ipados, macos)"),
                                  ("queue_work", ["kind": "fix", "title": "x", "start": "bild"], "unknown workflow step bild"),
                                  ("suggest_work", ["os": "andriod"], "unknown OS andriod"),
                                  ("set_specialist", ["specialist": "apple_engineering", "provider": "claude", "model": "opsu"], "claude does not list model opsu"),
                                  ("set_work_model", ["work": .int(w), "provider": "claude", "model": "opsu"], "claude does not list model opsu")] as [(String, JSON, String)] {
            let out = rpc(m, tool, tool == "set_work_model" ? args : args.merging(["app": "demo"]))
            XCTAssertTrue(out.hasPrefix("FAIL") && out.contains(why), "\(tool): \(out)")
        }
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM work")!["n"].int, 1)
        try DB.x("UPDATE projects SET kind='tool', platforms=? WHERE slug='demo'", "[\"python\"]")
        XCTAssertTrue(rpc(m, "queue_work", ["app": "demo", "kind": "fix", "title": "x", "os": "python", "start": "build"]).hasPrefix("OK"), "a tool's own platform")
    }

    // Open work behind the newest 200 items did not exist for a chat; one item with long criteria filled a page of 66 KB, and 22 restore points
    // were announced where 18 followed.
    func testAListSaysHowMuchThereIsAndStaysShort() throws {
        let m = OwnerMCP(), long = String(repeating: "The alarm rings. ", count: 60)
        try DB.workSet(w, ["payload": (["acceptance": J((1...20).map { "\($0). \(long)" })] as JSON).dump()])
        for _ in 1...201 { try DB.x("INSERT INTO work(project,kind,title,state,created,updated) VALUES('demo','fix','old','done',?,?)", now(), now()) }
        let out = rpc(m, "list_work", ["app": "demo"])
        XCTAssertTrue(out.hasPrefix("OK: 1 work item(s) for demo"), out)
        XCTAssertTrue(out.contains("and 12 more (work_proof)"), out)
        XCTAssertLessThan(out.utf8.count, 3000)
        XCTAssertTrue(rpc(m, "list_work", ["app": "demo", "all": true]).hasPrefix("OK: 202 work item(s) for demo; 184 more from offset 18"))
        for i in 1...22 { try Files.write(Files.join(Restore.dir(), "p\(i)", "meta.json"), (["name": J("p\(i)"), "at": .int(i)] as JSON).dump()) }
        let points = rpc(m, "restore_point", ["action": "list"])
        XCTAssertTrue(points.hasPrefix("OK: 22 restore points, newest first; these are the newest 18, `studio restore list` on the Mac shows all"), points)
    }

    /// Any text was taken: an approval sent for another item approved the first request in the outbox, and a misspelled choice answered OK.
    func testDecideTakesOnlyAChoiceThatTheItemOffers() throws {
        let id = try waitForApproval(), stuck = try Projects.enqueue("demo", "fix", "Stuck"), m = OwnerMCP(actor: "remote")
        try DB.workSet(stuck, ["state": "blocked", "blocker": "needs a key"])
        for choice in [Decide.approve, Decide.failsPrefix + "AC1", "nonsense", ""] {
            let out = rpc(m, "decide", ["work": .int(stuck), "choice": J(choice)])
            XCTAssertTrue(out.hasPrefix("FAIL: work #\(stuck) does not offer that choice") && out.contains(Decide.retry), out)
        }
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", id)?["state"].s, "pending")
        XCTAssertEqual(try DB.work(stuck)?["state"].s, "blocked")
        XCTAssertEqual(Decide.outboxCode(""), "")
        let row = try XCTUnwrap(DB.one("SELECT data FROM audit WHERE ref='decide' ORDER BY seq DESC LIMIT 1")).at("data")
        XCTAssertEqual(JSON.parse(row.s)?["ok"], false)                                             // the audit counted a refusal as a success
    }

    /// The manual promised chats that they can approve; they were offered it, and refused with "identity 'chat' is not the owner".
    func testAChatIsToldWhereTheOwnerApproves() throws {
        let id = try waitForApproval(), where_ = "in the Studio app, or with `studio approve CODE` on the Mac"
        func overview(_ actor: String) -> String { rpc(OwnerMCP(actor: actor), "studio_overview").lines.first { $0.hasPrefix("DECISION work #\(w)") } ?? "" }
        for actor in ["chat", "vscode", "agent:chat@claude", "agent:a2a@codex"] {
            XCTAssertTrue(overview(actor).contains(where_) && overview(actor).contains(Decide.later), overview(actor))
            for choice in [Decide.approve, Decide.deny] {
                XCTAssertFalse(overview(actor).contains(choice), actor)
                XCTAssertEqual(rpc(OwnerMCP(actor: actor), "decide", ["work": .int(w), "choice": J(choice)]), "FAIL: only the owner approves or denies this: \(where_)")
            }
        }
        XCTAssertTrue(overview("remote").contains(Decide.approve))
        try Config.set("security.remote.approvals", false)
        XCTAssertFalse(overview("remote").contains(Decide.approve))
        XCTAssertTrue(rpc(OwnerMCP(actor: "remote"), "decide", ["work": .int(w), "choice": J(Decide.approve)]).hasPrefix("FAIL: remote approvals are turned off"))
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", id)?["state"].s, "pending")
    }

    /// An answer is cut at 20 lines. With every item spread over several, "5 passages" showed two and "4 suggestions" none.
    func testAListTakesOneLinePerItem() throws {
        XCTAssertEqual(MCPServer.fmt(true, "n", [["a": 1, "b": ["c": 2]], ["a": 3]]).lines.count, 5)
        XCTAssertEqual(MCPServer.fmt(true, "n", ["one": [1, 2], "two": []]).lines, ["OK: n", "{", " \"one\": [1,2],", " \"two\": []", "}"])
        let m = OwnerMCP()
        for i in 1...40 { try Projects.enqueue("demo", "fix", "Item \(i)") }
        var seen: [Int] = [], from = 0
        while true {
            let out = m.call("list_work", ["app": "demo", "offset": .int(from)])
            let page = JSON.parse(out.lines.dropFirst().joined(separator: "\n"))?.arr ?? []
            seen += page.map { $0["id"].int }; from += page.count
            guard from < 41, !page.isEmpty else { XCTAssertEqual(out.lines[0], "OK: 41 work item(s) for demo"); break }
            XCTAssertEqual(out.lines[0], "OK: 41 work item(s) for demo; \(41 - from) more from offset \(from)")
        }
        XCTAssertEqual(Set(seen).count, 41)
        _ = try Projects.new("Nudge", parent: tmp, scaffold: false)
        let advice = m.call("suggest_work", ["app": "nudge"]), said = Rx("(\\d+) suggestion").first(advice)?[1] ?? ""
        XCTAssertEqual(advice.components(separatedBy: "\"title\"").count - 1, Int(said), advice)
        XCTAssertGreaterThan(Int(said) ?? 0, 0)
        for i in 1...6 { try Rag.ingestText("project:demo", "doc\(i).md", "# Pause menu \(i)\n\nThe pause menu number \(i) stops the clock.", "doc", title: "doc\(i)") }
        let hits = try MCPServer(role: "engineer", project: "demo").call("rag_search", ["query": "pause menu clock"])
        XCTAssertTrue(hits.hasPrefix("OK: 5 passages"), hits)
        XCTAssertEqual(hits.components(separatedBy: "\"text\"").count - 1, 5, hits)
    }

    /// Home showed every connected chat app as "not running": only the agents' own servers said that somebody was there.
    func testAConnectedChatAppIsLive() {
        defer { Presence.clear() }
        let hello: JSON = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": "claude-code"]]]
        for actor in ["remote", "agent:chat@claude"] { _ = OwnerMCP(actor: actor).handle(hello); XCTAssertTrue(Presence.sessions().isEmpty, actor) }
        _ = OwnerMCP().handle(hello)
        XCTAssertEqual(Presence.sessions().map { $0["client"].s }, ["claude-code"])
    }

    func testConnectWritesAndRemovesClientConfigs() throws {
        let home = tmp
        let desktop = "\(home)/Library/Application Support/Claude/claude_desktop_config.json", code = "\(home)/.claude.json"
        let toml = "\(home)/.codex/config.toml"
        try Files.write(code, #"{"theme": "dark", "mcpServers": {"other": {"command": "x"}}}"#)
        try Files.write(toml, "model = \"gpt-5\"\n\n[mcp_servers.other]\ncommand = \"x\"\n")
        let r = OwnerMCP.connect("all", studio: "/opt/homebrew/bin/studio", home: home)
        XCTAssertEqual(r.filter { $0.hasPrefix("OK") }.count, 3, r.joined(separator: "\n"))
        XCTAssertTrue(r.contains { $0.hasPrefix("skip Xcode") })                                       // Xcode agents not set up here
        XCTAssertTrue(Files.read(toml)!.contains("tool_timeout_sec = 1800"))
        XCTAssertEqual(JSON.parse(Files.read(desktop)!)?["mcpServers"]["game-studio"]["args"].strings, ["mcp", "--role", "owner"])
        let c = JSON.parse(Files.read(code)!)!
        XCTAssertEqual([c["theme"].s, c["mcpServers"]["other"]["command"].s], ["dark", "x"])         // other settings kept
        XCTAssertTrue(FileManager.default.fileExists(atPath: code + ".bak-studio"))
        XCTAssertTrue(r.contains { $0.hasPrefix("skip VS Code") })
        try FileManager.default.createDirectory(atPath: "\(home)/Library/Application Support/Code/User", withIntermediateDirectories: true)
        XCTAssertTrue(OwnerMCP.connect("vscode", studio: "s", home: home)[0].hasPrefix("OK"))
        XCTAssertEqual(JSON.parse(Files.read("\(home)/Library/Application Support/Code/User/mcp.json")!)?["servers"]["game-studio"]["command"].s, "s")
        let links = OwnerMCP.links(home: home, remote: ["running": false, "clients": []], github: "off").arr
        XCTAssertEqual(links.map { $0["id"].s }, ["vscode", "claude-desktop", "claude-code", "codex", "xcode", "github", "xcode-tools", "vscode-tools", "remote"])
        XCTAssertEqual(links.map { $0["state"].s }, ["off", "off", "off", "off", "none", "off", "on", "none", "none"])    // configured, no live sessions (test fakes the Xcode bridge)
        for (client, i) in [("Visual Studio Code", 0), ("claude-code", 2), ("codex-mcp-client", 3)] {   // this process poses as each client
            Presence.mark(client)
            let l = OwnerMCP.links(home: home, remote: ["running": false, "clients": []], github: "off").arr
            XCTAssertEqual(l.map { $0["state"].s == "on" }, (0..<9).map { $0 == i || $0 == 6 }, client)
            XCTAssertTrue(l[i]["detail"].s.contains("live"), l[i]["detail"].s)
        }
        Presence.mark("renamed-editor")                                                                // a client name no connection expects
        XCTAssertEqual(Connections.unmatched(), ["renamed-editor"])
        Presence.clear()
        XCTAssertEqual(links[2]["defaults"]["key"].s, "mcpServers")                                    // assumed defaults are reported, unedited
        XCTAssertFalse(links[2]["edited"].truthy)
        XCTAssertTrue(links[5]["assumes"].s.contains("github-mcp-server stdio"))
        let remote = OwnerMCP.links(home: home, remote: ["running": true, "clients": [["signed_in": true]]], github: "off").arr
        XCTAssertEqual(remote.last?["state"].s, "on")
        // deactivate / reactivate / delete / re-add a built-in client through the common registry
        XCTAssertTrue(Connections.setActive("vscode", false, studio: "s", home: home).hasPrefix("OK"))
        XCTAssertFalse(Connections.isActive("vscode", home: home))
        XCTAssertEqual(OwnerMCP.links(home: home, remote: [:], github: "off").arr[0]["detail"].s, "deactivated")
        XCTAssertTrue(Connections.setActive("vscode", true, studio: "s", home: home).hasPrefix("OK"))
        XCTAssertTrue(Connections.isActive("vscode", home: home))
        XCTAssertTrue(Connections.delete("vscode", studio: "s", home: home).hasPrefix("OK"))
        XCTAssertNil(Connections.get("vscode"))
        XCTAssertTrue(Connections.addable().contains { $0.id == "vscode" })
        XCTAssertTrue(Connections.addClient(preset: "vscode", studio: "s", home: home).hasPrefix("OK"))
        XCTAssertTrue(Connections.isActive("vscode", home: home))
        // a config that cannot be changed still starts the studio, so the connection is not reported deleted
        let vscode = "\(home)/Library/Application Support/Code/User/mcp.json", broken = Files.read(vscode)! + "}"
        try Files.write(vscode, broken)
        let refused = Connections.delete("vscode", studio: "s", home: home)
        XCTAssertTrue(refused.hasPrefix("FAIL") && refused.contains("not valid JSON"), refused)
        XCTAssertNotNil(Connections.get("vscode"))
        XCTAssertEqual(Files.read(vscode), broken)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: toml)                 // unreadable is not empty
        XCTAssertTrue(Connections.setActive("codex", true, studio: "s", home: home).hasPrefix("FAIL"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: toml)
        XCTAssertTrue(Files.read(toml)!.contains("[mcp_servers.other]"))
        // built-in servers: switch off, not reconfigurable
        XCTAssertTrue(Connections.setActive("github", false).hasPrefix("OK"))
        XCTAssertEqual(GitHubBridge.status(), "none")
        XCTAssertTrue(Connections.update("github", ["name": "x"]).hasPrefix("FAIL"))
        XCTAssertTrue(Connections.setActive("github", true).hasPrefix("OK"))
        _ = OwnerMCP.connect("codex", studio: "/opt/homebrew/bin/studio", home: home)                    // idempotent
        XCTAssertEqual(Files.read(toml)!.components(separatedBy: "[mcp_servers.game-studio]").count, 2)
        XCTAssertTrue(Files.read(toml)!.contains("[mcp_servers.other]"))
        _ = OwnerMCP.connect("all", remove: true, studio: "", home: home)
        XCTAssertFalse(Files.read(toml)!.contains("game-studio"))
        XCTAssertNil(JSON.parse(Files.read(code)!)?["mcpServers"].obj["game-studio"])
        try Files.write(code, "{broken")
        XCTAssertTrue(OwnerMCP.connect("claude-code", studio: "s", home: home)[0].hasPrefix("FAIL"))
        XCTAssertEqual(Files.read(code), "{broken")
    }
}

final class OwnerWorkEditTests: Base {
    func testSetupChecklistAndFormatDrift() throws {
        defer { Setup.find = Setup.locate; Setup.invalidate() }
        Setup.find = { _ in "" }; Setup.ghSignedIn = { false }
        var r = Setup.check()
        XCTAssertEqual([r["required_missing"].int, r["missing"].int], [2, r["items"].arr.count])
        XCTAssertTrue(r["items"].arr.allSatisfy { !$0["fix"].s.isEmpty || !$0["note"].s.isEmpty })     // every missing tool says how to get it
        Setup.find = { "/bin/\($0)" }
        r = Setup.check()
        XCTAssertEqual([r["required_missing"].int, r["missing"].int], [0, 1])                           // gh installed, not signed in
        XCTAssertEqual(r["items"].arr.first { !$0["ok"].truthy }?["fix"].s, "gh auth login")
        Setup.ghSignedIn = { true }
        XCTAssertEqual(Setup.check()["missing"].int, 0)
        // An app that moved its servers to another key: the row explains it instead of silently staying off.
        let home = Files.join(tmp, "drift")
        try Files.mkdir(home)
        try Files.write(Files.join(home, ".claude.json"), "{\"servers\": {}}")
        let row = OwnerMCP.links(home: home, remote: [:], github: "off").arr.first { $0["id"].s == "claude-code" }!
        XCTAssertTrue(row["hint"].s.contains("`servers`"), row["hint"].s)
    }

    func testQueueListUpdate() throws {
        _ = try Projects.new("Edit Me", parent: tmp, scaffold: false)
        try Projects.pauseAll(true)
        let m = OwnerMCP()
        XCTAssertTrue(m.call("queue_work", ["app": "edit-me", "kind": "feature", "title": "Dark mode", "details": "Follow system",
                                            "acceptance": "toggle in settings\nremembers choice", "priority": 2]).hasPrefix("OK"))
        let w = try XCTUnwrap(try AppState.listWork("edit-me").first)
        let pl = JSON.parse(w["payload"].s)!
        XCTAssertEqual([pl["instructions"].s, w["priority"].int.description], ["Follow system", "2"])
        XCTAssertEqual(pl["acceptance"].strings, ["toggle in settings", "remembers choice"])
        let id = w["id"].int
        XCTAssertTrue(m.call("update_work", ["work": .int(id), "title": "Dark theme", "priority": 5]).hasPrefix("OK"))
        let w2 = try DB.work(id)!
        XCTAssertEqual([w2["title"].s, w2["priority"].int.description], ["Dark theme", "5"])
        XCTAssertEqual(try AppState.listWork("edit-me").first.flatMap { JSON.parse($0["payload"].s) }?["acceptance"].strings.count, 2)            // untouched fields kept
        let out = m.call("list_work", ["app": "edit-me"]); XCTAssertTrue(out.contains("Dark theme"), out)
        try DB.workSet(id, ["state": "running"])
        XCTAssertTrue(m.call("update_work", ["work": .int(id), "title": "x"]).hasPrefix("FAIL"))
        XCTAssertTrue(m.call("update_work", ["work": .int(id), "action": "cancel"]).contains("cancelled"))
    }
}

final class OwnerServerStartTests: Base {
    /// An app that connects waited for Xcode's bridge and the GitHub server before its first answer, also for one from the studio's own
    /// database. They start when the list of tools or one of theirs is asked for.
    func testOutsideServersStartWithTheFirstUseOfTheirTools() throws {
        let asked = try outsideServers(), m = OwnerMCP()
        XCTAssertNotNil(m.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["clientInfo": ["name": "t"]]]))
        XCTAssertTrue(m.call("studio_overview").hasPrefix("OK"))
        XCTAssertTrue(m.call("no_such_tool").contains("unknown tool no_such_tool"))
        XCTAssertEqual(asked.v, [])
        XCTAssertTrue(m.call("xcode_DocumentationSearch", ["query": "SwiftData"]).hasPrefix("OK"), "without a list before it")
        XCTAssertEqual(asked.v.filter { $0.hasSuffix("tools/list") }.count, 3)
        let list = m.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])?["result"]["tools"].arr.map { $0["name"].s } ?? []
        XCTAssertTrue(Set(["studio_overview", "xcode_DocumentationSearch", "github_list_issues", "vscode_hover"]).isSubset(of: list), "\(list)")
        XCTAssertEqual(asked.v.filter { $0.hasSuffix("tools/list") }.count, 3, "one list for as long as the server runs")
    }
}

final class SuggestionTests: Base {
    func testNextObviousTask() throws {
        _ = try Projects.new("Nudge", parent: tmp, scaffold: false)
        var s = try AppState.suggestions("nudge", "ios")
        XCTAssertEqual(s.first?["kind"].s, "feature")                              // no work yet → first version
        XCTAssertTrue(s.contains { $0["kind"].s == "product" })
        XCTAssertEqual(s.last?["title"].s, "")                                     // always a blank own-idea option
        let id = try Projects.enqueue("nudge", "feature", "Dark mode")
        try DB.workSet(id, ["state": "done"])
        s = try AppState.suggestions("nudge", "ios")
        XCTAssertEqual(s.first?["kind"].s, "qa")                                   // built, not QA'd → QA
        let q = try Projects.enqueue("nudge", "qa", "QA")
        try DB.workSet(q, ["state": "done"])
        XCTAssertEqual(try AppState.suggestions("nudge", "ios").first?["kind"].s, "release")
    }

    func testLifecyclePhasesAndSignals() throws {
        let p = try Projects.new("Orbit", parent: tmp, scaffold: false)
        XCTAssertEqual(try AppState.lifecycle("orbit", "ios")["phase"].s, "idea")
        let first = try Projects.enqueue("orbit", "product", "First version")
        XCTAssertEqual(try AppState.lifecycle("orbit", "ios")["phase"].s, "building")
        XCTAssertFalse(try AppState.suggestions("orbit", "ios").contains { $0["kind"].s == "product" })      // already queued: not suggested again
        try DB.workSet(first, ["state": "done"])
        // A failing check outranks everything and moves the app to stabilizing.
        try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,result,summary) VALUES(?,?,?,?,?,?,?,?)", now(), "orbit", first, "mac", "test", "macOS", "fail", "2 tests failed")
        var s = try AppState.suggestions("orbit", "ios")
        XCTAssertEqual(s.first?["kind"].s, "fix")
        XCTAssertEqual(s.first?["phase"].s, "stabilizing")
        XCTAssertFalse(s.contains { $0["kind"].s == "release" })
        try DB.x("INSERT INTO evidence(ts,project,work_id,kind,check_name,target,result,summary) VALUES(?,?,?,?,?,?,?,?)", now(), "orbit", first, "mac", "test", "macOS", "pass", "")
        // Work that gave up leaves an unresolved failure until a later build finishes.
        let bad = try Projects.enqueue("orbit", "fix", "Crash on launch")
        try DB.workSet(bad, ["state": "failed"])
        try DB.x("INSERT INTO failures(ts,project,work_id,check_name,symptoms,next_action) VALUES(?,?,?,?,?,?)", now() + 1, "orbit", bad, "launch", "crashes at start", "check the storyboard")
        s = try AppState.suggestions("orbit", "ios")
        XCTAssertEqual(s.first?["title"].s, "Fix launch")
        XCTAssertEqual(try AppState.lifecycle("orbit", "ios")["attention"].arr.count, 1)
        try DB.x("DELETE FROM failures")
        // Checks that never ran are offered as a verify run; QA is due; no release before QA.
        s = try AppState.suggestions("orbit", "ios")
        XCTAssertEqual(s.first?["kind"].s, "qa")
        XCTAssertTrue(s.contains { $0["start"].s == "verify" })
        let qa = try Projects.enqueue("orbit", "qa", "QA", payload: ["platform": "macos"])
        try DB.workSet(qa, ["state": "done"])
        XCTAssertEqual(try AppState.lifecycle("orbit", "ios")["phase"].s, "testing")                         // macOS QA does not count for iOS
        let qa2 = try Projects.enqueue("orbit", "qa", "QA")
        try DB.workSet(qa2, ["state": "done"])
        XCTAssertEqual(try AppState.lifecycle("orbit", "ios")["phase"].s, "release")
        let rel = try Projects.enqueue("orbit", "release", "Ship")
        try DB.workSet(rel, ["state": "done"])
        XCTAssertEqual(try AppState.lifecycle("orbit", "ios")["phase"].s, "live")
        // Released: features the plan deferred come next; an update is due only after new QA'd changes.
        try Files.write(Files.join(p["workdir"].s, "docs/plan/work-\(first).json"), "{\"out_of_scope\": [\"iCloud sync\", \"Widgets\"]}")
        s = try AppState.suggestions("orbit", "ios")
        XCTAssertTrue(s.contains { $0["title"].s == "iCloud sync" && $0["kind"].s == "feature" })
        XCTAssertFalse(s.contains { $0["kind"].s == "release" })
        let feat = try Projects.enqueue("orbit", "feature", "iCloud sync")
        XCTAssertFalse(try AppState.suggestions("orbit", "ios").contains { $0["title"].s == "iCloud sync" })    // open work is not suggested again
        try DB.workSet(feat, ["state": "done"])
        XCTAssertEqual(try AppState.lifecycle("orbit", "ios")["phase"].s, "updating")
        let qa3 = try Projects.enqueue("orbit", "qa", "QA again")
        try DB.workSet(qa3, ["state": "done"])
        s = try AppState.suggestions("orbit", "ios")
        XCTAssertTrue(s.contains { $0["kind"].s == "release" && $0["title"].s.hasPrefix("Release an update") })
        XCTAssertEqual(s.last?["title"].s, "")
        // Every OS at once, each suggestion with its OS; the CLI and the owner tool use this.
        let all = try AppState.advise("orbit")
        XCTAssertEqual(all["lifecycle"].arr.count, p["platforms"].strings.count)
        XCTAssertFalse(all["suggestions"].arr.contains { $0["title"].s.isEmpty })
    }
}
