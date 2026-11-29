// The Components catalogue (origins, dependencies, off switches) and that each switch is honoured where its component is used.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class ComponentsTests: Base {
    func testCatalogueIsConsistentAndAcyclic() {
        let ids = Components.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate component ids")
        for c in Components.all {
            for d in c.uses { XCTAssertNotNil(Components.get(d), "\(c.id) uses unknown \(d)") }
            for p in c.pages { XCTAssertTrue(Components.pages.contains(p), "\(c.id) names unknown page \(p)") }
            XCTAssertFalse(Components.dependencies(of: c.id).contains(c.id), "\(c.id) depends on itself")
            if c.origin == .swilchain { XCTAssertTrue(c.module.hasPrefix("SwilChain"), "\(c.id) module \(c.module)") }
            if case .setting(let key)? = c.toggle { XCTAssertFalse(Config.defaults().at(key).isNull, "\(c.id) switch \(key) has no default") }
            if c.toggle != nil { XCTAssertFalse(c.offEffect.isEmpty, "\(c.id) needs an off effect") }
        }
        for p in Components.pages where p != "settings" { XCTAssertFalse(Components.on(page: p).isEmpty, "page \(p) shows no origin") }
        XCTAssertTrue(Components.dependencies(of: "lessons").isSuperset(of: ["rag", "embedder", "store", "core"]))
        XCTAssertTrue(Components.dependents(of: "embedder").isSuperset(of: ["rag", "lessons", "knowledge"]))
    }

    func testCLIAndOwnerToolFlipSwitchesButNeverUnsandboxRemotely() {
        let list = CLI.main(["components"]).out
        XCTAssertTrue(list.hasPrefix("OK"), list); XCTAssertTrue(list.contains("sandbox: on"), list)
        XCTAssertTrue(CLI.main(["components", "board", "--off"]).out.hasPrefix("OK")); XCTAssertFalse(Components.isOn("board"))
        XCTAssertTrue(CLI.main(["components", "board", "--off"]).out.contains("already off"))
        XCTAssertNotEqual(CLI.main(["components", "board"]).code, 0)                          // needs --on or --off
        XCTAssertNotEqual(CLI.main(["components", "sandbox", "--off"]).code, 0)               // risky: needs --yes
        XCTAssertTrue(Components.isOn("sandbox"))
        XCTAssertTrue(CLI.main(["components", "sandbox", "--off", "--yes"]).out.hasPrefix("OK")); XCTAssertFalse(Components.isOn("sandbox"))
        XCTAssertNotEqual(CLI.main(["components", "store", "--off"]).code, 0)

        let mcp = OwnerMCP(actor: "remote")
        let l = mcp.call("set_component", [:]); XCTAssertTrue(l.contains("board: off"), l)
        let r = mcp.call("set_component", ["component": "sandbox", "on": true]); XCTAssertTrue(r.hasPrefix("OK"), r); XCTAssertTrue(Components.isOn("sandbox"))
        XCTAssertTrue(mcp.call("set_component", ["component": "sandbox", "on": false]).hasPrefix("FAIL")); XCTAssertTrue(Components.isOn("sandbox"))
        XCTAssertTrue(mcp.call("set_component", ["component": "board", "on": true]).hasPrefix("OK")); XCTAssertTrue(Components.isOn("board"))
        XCTAssertTrue(mcp.call("set_component", ["component": "a2a"]).hasPrefix("FAIL"))       // on is required
    }

    func testSwitchesRoundTripAreAuditedAndFixedPartsRefuse() throws {
        for c in Components.all where c.toggle != nil {
            XCTAssertTrue(Components.isOn(c.id), c.id)
            try Components.set(c.id, on: false)
            XCTAssertFalse(Components.isOn(c.id), c.id)
            try Components.set(c.id, on: true)
            XCTAssertTrue(Components.isOn(c.id), c.id)
        }
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n FROM audit WHERE event='component.toggle'")?["n"].int,
                       Components.all.filter { $0.toggle != nil }.count * 2)
        XCTAssertThrowsError(try Components.set("store", on: false))
        XCTAssertThrowsError(try Components.set("nope", on: false))
        try Components.set("embedder", on: false)
        XCTAssertEqual(Config.get("rag.semantic"), .bool(false))                  // the existing setting, not a second copy
        XCTAssertEqual(Components.missing("lessons"), ["embedder"])
    }

    func testWebOffWithdrawsWebToolsFromEveryRole() throws {
        XCTAssertTrue(MCPServer.allowedTools(for: "research").isSuperset(of: MCPServer.web))
        try Components.set("web", on: false)
        for role in MCPServer.roles.keys { XCTAssertTrue(MCPServer.allowedTools(for: role).isDisjoint(with: MCPServer.web), role) }
        try Components.set("web", on: true)
        XCTAssertTrue(MCPServer.allowedTools(for: "research").isSuperset(of: MCPServer.web))
    }

    func testBoardAndLessonsOffGiveNothing() throws {
        let repo = try gitRepo()
        try Files.write(Files.join(repo, "A.swift"), "let a = 1\n")
        Git.run(repo, "add", "-A"); Git.run(repo, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "a")
        let w = try project("demo", workdir: repo)
        let note: JSON = [["kind": "map", "file": "A.swift", "lines": "1-1", "text": "defines the constant a"]]
        try Components.set("board", on: false)
        XCTAssertEqual(Board.record(w, project: "demo", node: "build", provider: "claude", cwd: repo, note), 0)
        try Components.set("board", on: true)
        XCTAssertEqual(Board.record(w, project: "demo", node: "build", provider: "claude", cwd: repo, note), 1)
        try Components.set("board", on: false)
        XCTAssertEqual(Board.forPrompt(w, project: "demo", node: "build", cwd: repo, query: "constant"), "")
        try Components.set("lessons", on: false)
        XCTAssertEqual(Lessons.forPrompt("demo", "constant"), "")
    }

    func testA2AOffAnswers404AndMCPStays() throws {
        let mcp = OwnerMCP(actor: "remote")
        func call(_ m: String, _ path: String) -> Remote.Response {
            Remote.handle(.init(method: m, path: path, query: [:], headers: [:], body: Data()), base: "https://x.example", mcp: mcp)
        }
        XCTAssertEqual(call("GET", "/.well-known/agent-card.json").status, 200)
        try Components.set("a2a", on: false)
        for (m, p) in [("GET", "/.well-known/agent-card.json"), ("GET", "/.well-known/agent.json"), ("POST", "/a2a"),
                       ("GET", "/.well-known/oauth-protected-resource/a2a")] { XCTAssertEqual(call(m, p).status, 404, p) }
        XCTAssertEqual(call("GET", "/.well-known/oauth-protected-resource/mcp").status, 200)
    }
}
