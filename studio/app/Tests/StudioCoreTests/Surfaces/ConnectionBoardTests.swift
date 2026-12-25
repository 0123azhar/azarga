// The board of connections: every agent, app and tool server in one word and one line, what needs the owner, and what the command and the owner tool do about it.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class ConnectionBoardTests: Base {
    private var home: String { Files.join(tmp, "home") }
    private var restore: [() -> Void] = []
    private let key = "sk-ant-api03-abcdefghij-WXYZ"

    override func setUpWithError() throws {
        try super.setUpWithError()
        let ask = ConnectionCheck.ask, cli = Accounts.cli, http = Accounts.http, found = Harness.found
        restore = [{ ConnectionCheck.ask = ask; Accounts.cli = cli; Accounts.http = http; Harness.found = found; Config.binOverride = nil; Secrets.memory = [:]; Secrets.seen = [:] }]
        Secrets.memory = [:]; Secrets.seen = [:]
        for p in Config.get("providers").obj.keys { try Config.set("providers.\(p).sim", false) }          // a simulated provider needs no key
        Config.binOverride = { $0 == "gemini" ? "" : "/x/\($0)" }
        Harness.found = { h, _ in ["claude-code", "codex", "zed"].contains(h.id) }
        ConnectionCheck.ask = { _, _ in ["a", "b"] }
        signedIn(true)
        Accounts.http = { _, _ in (200, Data(#"{"data": [{"id": "claude-opus-5-5"}, {"id": "claude-sonnet-5"}]}"#.utf8)) }
    }
    override func tearDownWithError() throws { restore.forEach { $0() }; try super.tearDownWithError() }

    private func signedIn(_ yes: Bool) {
        Accounts.cli = { bin, args in
            if args.contains("--version") { return ShResult(code: 0, out: "2.1.353", err: "") }
            if bin.hasSuffix("codex") { return ShResult(code: yes ? 0 : 1, out: yes ? "Logged in using ChatGPT" : "Not logged in", err: "") }
            return ShResult(code: 0, out: yes ? #"{"loggedIn": true, "authMethod": "claude.ai", "subscriptionType": "max", "orgName": "Acme"}"# : #"{"loggedIn": false}"#, err: "")
        }
    }
    private func agent(_ id: String) -> JSON { Connections.agents().first { $0["id"].s == id } ?? .null }
    private func words(_ b: JSON) -> [String: String] { Dictionary(uniqueKeysWithValues: (b["agents"].arr + b["rows"].arr).map { ($0["kind"].s + ":" + $0["id"].s, Connections.word($0)) }) }

    func testAnAgentSaysHowItIsPaidAndWhatItDid() throws {
        try DB.x("INSERT INTO steps(provider,state,started) VALUES('claude','done',?)", now() - 2 * 3600)
        try DB.x("INSERT INTO steps(provider,state,started) VALUES('claude','failed',?)", now() - 3 * 3600)
        try DB.x("INSERT INTO steps(provider,state,started) VALUES('claude','done',?)", now() - 30 * 86400)
        XCTAssertEqual(Connections.line(agent("claude")), "installed", "nobody has asked yet")
        Connections.lookAtAgents()
        let claude = agent("claude")
        XCTAssertEqual([claude["name"].s, claude["maker"].s, claude["look"]["login"].s, claude["look"]["organisation"].s], ["Claude Code", "Anthropic", "Max plan", "Acme"])
        XCTAssertEqual([claude["runs"]["n"].int, claude["runs"]["ok"].int], [2, 1], "of the last seven days")
        XCTAssertTrue(claude["trouble"].isNull)
        XCTAssertEqual(Connections.word(claude), "ready")
        XCTAssertTrue(agent("codex")["runs"].isNull)
        XCTAssertEqual(Connections.lookAtAgents(after: 600), [:], "asked a moment ago")
        XCTAssertEqual(Set(Connections.lookAtAgents(after: 0.000001).obj.keys), Set(Providers.allNames()))
        try fresh("claude_sub", 100)
        XCTAssertEqual(Connections.word(agent("claude")), "waits")
        XCTAssertTrue(Connections.line(agent("claude")).contains("100% used"), Connections.line(agent("claude")))
        XCTAssertEqual(agent("claude")["windows"].arr.first?["used"].dbl, 100)
    }

    /// Each trouble comes with the one thing that puts it right.
    func testWhatAnAgentNeeds() throws {
        signedIn(false)
        Connections.lookAtAgents()
        XCTAssertEqual([agent("codex")["trouble"]["fix"].s, Connections.word(agent("codex"))], ["signin", "needs you"])
        try Accounts.use(key: key, for: "claude", limit: 10)
        Connections.lookAtAgents(["claude"])
        XCTAssertTrue(agent("claude")["trouble"].isNull, "a key needs no sign-in: \(agent("claude")["trouble"])")
        XCTAssertEqual(agent("claude")["look"]["login"].s, "API key …WXYZ")
        try Models.add("claude", "claude-of-tomorrow")
        try Config.set("providers.claude.models.deep", "claude-of-tomorrow")
        XCTAssertTrue(agent("claude")["trouble"]["say"].s.contains("claude-of-tomorrow"))
        try Config.set("providers.claude.models.deep", "claude-opus-5-5")
        XCTAssertTrue(agent("claude")["trouble"].isNull)
        Accounts.add("claude", usd: 10, tokens: 5)
        XCTAssertEqual(agent("claude")["used_pct"].dbl, 100)
        XCTAssertTrue(Connections.line(agent("claude")).contains("$10 a month"), Connections.line(agent("claude")))
        Secrets.memory = [:]; Secrets.seen = [:]
        XCTAssertEqual(agent("claude")["trouble"]["fix"].s, "account")
        Config.binOverride = { _ in "" }
        XCTAssertEqual(agent("claude")["trouble"]["fix"].s, "install")
        let b = Connections.board([], home: home)
        XCTAssertEqual(Set(b["attention"].arr.map { $0["id"].s }), ["claude", "codex"])
        XCTAssertFalse(b.dump().contains("abcdefghij"), "a key is on no page")
    }

    /// The Keychain is asked through another program, and Home asks for the state of every provider every few seconds.
    func testTheKeychainIsNotAskedAgainAndAgain() throws {
        try Accounts.use(key: key, for: "claude")
        XCTAssertTrue(Accounts.state("claude")["eligible"].truthy)
        Secrets.memory = [:]                                    // deleted in Keychain Access, so the studio does not know yet
        XCTAssertTrue(Accounts.state("claude")["eligible"].truthy)
        XCTAssertThrowsError(try Accounts.prepare("claude", ["claude"], [:]), "a run asks itself")
        XCTAssertFalse(Accounts.state("claude")["eligible"].truthy, "and what it found out counts")
        try Accounts.use(key: key, for: "claude")
        XCTAssertTrue(Accounts.state("claude")["eligible"].truthy)
        Secrets.seen["claude"]?.at -= 3600
        Secrets.memory = [:]
        XCTAssertFalse(Accounts.state("claude")["eligible"].truthy, "after a while it is asked again")
    }

    func testOneWordForEveryRow() throws {
        XCTAssertTrue(Connections.setActive("codex", true, studio: "/gone", home: home).hasPrefix("OK"))
        XCTAssertTrue(Connections.addServer(name: "Docs", target: "https://docs.example/mcp").hasPrefix("OK"))
        XCTAssertTrue(Connections.addServer(name: "Off", target: "https://off.example/mcp").hasPrefix("OK"))
        XCTAssertTrue(Connections.setActive("off", false).hasPrefix("OK"))
        let rows = Connections.links([["client": "claude-code", "since": .double(now())]], home: home, github: "off", studio: "/x/studio")
        let b = Connections.board(rows, home: home), w = words(b)
        XCTAssertEqual(w["client:codex"], "needs you")
        XCTAssertEqual(w["client:claude-code"], "off")
        XCTAssertEqual(w["client:vscode"], "absent")
        XCTAssertEqual(w["server:docs"], "ready")
        XCTAssertEqual(w["server:off"], "off")
        XCTAssertEqual(b["attention"].arr.map { $0["id"].s }, ["codex"])
        let text = Connections.text(b)
        XCTAssertTrue(text.contains { $0.hasPrefix("codex            app    needs you") }, text.joined(separator: "\n"))
        XCTAssertTrue(text.last!.contains("zed"), "on this Mac and not connected")
        XCTAssertEqual(Set(text.map(\.count)).isEmpty, false)
    }

    func testTheCommandAndTheOwnerToolPutThingsRight() throws {
        XCTAssertThrowsError(try Connections.act("check", "nobody"))
        XCTAssertThrowsError(try Connections.act("explode", ""))
        XCTAssertThrowsError(try Connections.act("on", ""))
        XCTAssertTrue(Connections.addServer(name: "Docs", target: "https://docs.example/mcp").hasPrefix("OK"))
        let one = try Connections.act("check", "docs")
        XCTAssertTrue(one.ok)
        XCTAssertTrue(one.head.hasPrefix("Docs: answers with 2 tools"), one.head)
        let both = try Connections.act("check", "claude")
        XCTAssertTrue(both.ok, "\(both)")
        XCTAssertTrue(both.head.contains("Max plan, version 2.1.353"), both.head)
        XCTAssertTrue(Connections.setActive("codex", true, studio: "/gone", home: NSHomeDirectory() == home ? home : home).hasPrefix("OK"))
        XCTAssertTrue(try Connections.act("check", "agent:codex").ok, "the agent alone")
        XCTAssertFalse(try Connections.act("check", "app:codex").ok, "the app of the same name is not connected")
        XCTAssertThrowsError(try Connections.act("check", "agent:docs"))
        signedIn(false)
        XCTAssertFalse(try Connections.act("check", "codex").ok, "an agent that is signed out does not work")
        XCTAssertTrue(try Connections.act("off", "docs").ok)
        XCTAssertFalse(Connections.isActive("docs"))
        XCTAssertTrue(try Connections.act("on", "docs").ok)
        XCTAssertTrue(Connections.isActive("docs"))
        XCTAssertTrue(try Connections.act("list", "").rows.contains { $0.hasPrefix("docs") })
        let server = OwnerMCP()
        for action in ["key", "plan", "forget", "limit"] {
            let r = server.call("connections", ["action": J(action), "id": "claude"])
            XCTAssertTrue(r.contains("unknown action"), "only the owner on the Mac sets a key: \(r)")
        }
        XCTAssertTrue(server.call("connections").contains("docs"))
    }

    /// Gemini's settings are written when it is switched on for the first time. A key that was given before must still pay then.
    func testSwitchingAnAgentOnKeepsItsKey() throws {
        Config.binOverride = { "/x/\($0)" }
        try Config.unset("providers.gemini")
        Accounts.http = { _, _ in (200, Data(#"{"models": [{"name": "models/gemini-3.5-flash"}]}"#.utf8)) }
        try Accounts.use(key: "AIzaSy-google-1234", for: "gemini", limit: 5)
        XCTAssertEqual(Providers.adapter("gemini"), "gemini")
        try Models.onboard("gemini")
        XCTAssertEqual(Accounts.mode("gemini"), .key)
        XCTAssertEqual(Accounts.info("gemini")["limit"].dbl, 5)
        XCTAssertTrue(agent("gemini")["active"].truthy)
        XCTAssertFalse(Connections.isActive("gemini", home: home), "an agent of the studio is not yet an app that uses it")
    }

    /// What the page needs beside the words: the choices of models, the app's own icon, and whose rules apply.
    func testWhatThePageShows() throws {
        XCTAssertEqual(agent("claude")["model_list"].strings, Config.get("providers.claude.model_list").strings)
        try Accounts.use(key: key, for: "claude")
        XCTAssertTrue(agent("claude")["model_list"].strings.contains("claude-sonnet-5"), "what the key may use can be chosen")
        try Models.choose("claude", "deep", "claude-sonnet-5")
        XCTAssertEqual(Config.get("providers.claude.models.deep").s, "claude-sonnet-5")
        XCTAssertThrowsError(try Models.choose("claude", "deep", "claude-nobody-has-this"))
        let app = Files.join(home, "Applications", "Zed.app"), rules = Files.join(tmp, "requirements.toml"), before = Harness.rules
        defer { Harness.rules = before }
        try Files.mkdir(app); try Files.write(rules, "")
        Harness.rules = { $0 == "codex" ? [rules] : [] }
        XCTAssertTrue(Connections.addClient(preset: "zed", studio: "/x/studio", home: home).hasPrefix("OK"))
        let rows = Dictionary(uniqueKeysWithValues: Connections.links([], home: home, github: "off", studio: "/x/studio").map { ($0["id"].s, $0) })
        XCTAssertEqual(rows["zed"]?["app"].s, app)
        XCTAssertEqual(rows["codex"]?["rules"].s, rules)
        XCTAssertEqual(rows["zed"]?["rules"].s, "")
        XCTAssertEqual(try AppState.state()["connections"]["agents"].arr.count, Providers.allNames().count, "the window has the board in its state")
    }

    /// `agent:codex` is the agent, also for on and off: the app of that name keeps its entry.
    func testAnAgentIsSwitchedAndItsAppIsNot() throws {
        XCTAssertTrue(try Connections.act("off", "agent:codex").ok)
        XCTAssertFalse(Providers.names().contains("codex"))
        XCTAssertThrowsError(try Connections.act("off", "agent:claude"), "the last one stays")
        let auth = Providers.authChecker
        defer { Providers.authChecker = auth }
        Providers.authChecker = { _, _ in ["authenticated": true, "message": "Signed in."] }
        XCTAssertTrue(try Connections.act("on", "agent:codex").ok)
        XCTAssertTrue(Providers.names().contains("codex"))
        XCTAssertThrowsError(try Connections.act("repair", "agent:codex"))
        XCTAssertThrowsError(try Connections.act("off", "agent:docs"))
        XCTAssertFalse(Connections.isActive("codex"), "nothing was written into the app's file")
    }

    /// Signing out changes who the agent works for. What the apps may do is another connection.
    func testSigningOutLeavesTheAppsAlone() throws {
        let logout = Providers.logoutRunner
        defer { Providers.logoutRunner = logout }
        Providers.logoutRunner = { _ in ShResult(code: 0, out: "", err: "") }
        XCTAssertTrue(Connections.setActive("claude-code", true, studio: "/x/studio").hasPrefix("OK"))
        try Models.signOutProvider("claude")
        XCTAssertFalse(Providers.names().contains("claude"))
        XCTAssertTrue(Connections.isActive("claude-code"))
    }

    func testANewKeyKeepsTheLimitAndTheGateway() throws {
        func run(_ words: [String], url: String? = nil, limit: String? = nil, key: String = "") throws { _ = try Connections.command(words, url: url, limit: limit) { key } }
        var asked: [String] = []
        Accounts.http = { url, _ in asked.append(url); return (200, Data(#"{"data": [{"id": "m"}]}"#.utf8)) }
        try run(["key", "claude"], url: "https://llm.example.com", limit: "25", key: "company-token-1234")
        try run(["key", "claude"], key: "company-token-5678")
        XCTAssertEqual(asked.last, "https://llm.example.com/v1/models?limit=1000", "a gateway's token is not for anybody else")
        XCTAssertEqual([Accounts.info("claude")["url"].s, Accounts.info("claude")["hint"].s], ["https://llm.example.com", "…5678"])
        XCTAssertEqual(Accounts.info("claude")["limit"].dbl, 25)
        try run(["plan", "claude"])
        try run(["key", "claude"], limit: "10")
        XCTAssertEqual(Accounts.info("claude")["limit"].dbl, 10, "a limit counts for the kept key too")
        XCTAssertThrowsError(try run(["key", "claude"], url: "https://other.example"), "the kept key is not for another address")
        try run(["key", "claude"], url: "none", key: key)
        XCTAssertEqual(asked.last, "https://api.anthropic.com/v1/models?limit=1000")
    }

    func testAKeyByTheCommand() throws {
        func run(_ words: [String], url: String? = nil, limit: String? = nil, key: String = "") throws -> (ok: Bool, head: String, rows: [String]) {
            try Connections.command(words, url: url, limit: limit) { key }
        }
        let set = try run(["key", "claude"], limit: "25", key: key)
        XCTAssertTrue(set.head.contains("…WXYZ") && set.rows.contains { $0.contains("$25") }, "\(set)")
        XCTAssertFalse("\(set)".contains("abcdefghij"))
        XCTAssertEqual(Accounts.mode("claude"), .key)
        XCTAssertTrue(try run(["plan", "claude"]).head.contains("plan"))
        XCTAssertEqual(Accounts.mode("claude"), .plan)
        XCTAssertTrue(try run(["key", "claude"]).head.contains("…WXYZ"), "the key that is kept, without typing it again")
        XCTAssertTrue(try run(["limit", "claude", "40"]).rows.contains { $0.contains("$40") })
        XCTAssertTrue(try run(["limit", "claude", "0"]).rows.contains { $0.contains("no monthly limit") })
        for bad in [["key", "nobody"], ["key"], ["limit", "claude", "much"], ["limit", "claude", "-1"], ["limit", "claude", "nan"]] { XCTAssertThrowsError(try run(bad), "\(bad)") }
        _ = try run(["forget", "claude"])
        XCTAssertEqual(Secrets.memory, [:])
    }
}
