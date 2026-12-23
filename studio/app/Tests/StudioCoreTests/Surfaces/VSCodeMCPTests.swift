// VS Code MCP tools inside studio servers, against a fake window: role subsets, window choice, path pinning.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class VSCodeMCPTests: Base {
    var calls: [JSON] = []
    var dir = ""

    override func setUpWithError() throws {
        try super.setUpWithError()
        let p = try Projects.new("Demo", parent: tmp, scaffold: false)
        dir = Files.resolve(p["workdir"].s)
        try Files.mkdir(VSCodeBridge.dir())
        try (["pid": 1, "socket": "/nonexistent.sock", "folders": [J(dir)]] as JSON).dump()
            .write(toFile: Files.join(VSCodeBridge.dir(), "1.json"), atomically: true, encoding: .utf8)
        let names = ["get_diagnostics", "hover", "open_editors", "open_file"]
        VSCodeBridge.transport = { [unowned self] m in
            calls.append(m)
            if m["method"].s == "tools/list" {
                return ["result": ["tools": .array(names.map { ["name": J($0), "description": "d",
                                                                "inputSchema": ["type": "object", "properties": ["path": ["type": "string"]]]] })]]
            }
            return ["result": ["content": [["type": "text", "text": J("ran \(m["params"]["name"].s)")]]]]
        }
    }

    func testRolesAndPaths() throws {
        let research = try MCPServer(role: "research", project: "demo").toolNames.filter { $0.hasPrefix("vscode_") }
        XCTAssertEqual(research, ["vscode_hover"])
        let eng = try MCPServer(role: "engineer", project: "demo")
        XCTAssertFalse(eng.toolNames.contains("vscode_open_file"))
        XCTAssertTrue(eng.call("vscode_get_diagnostics", ["path": "Sources/A.swift"]).hasPrefix("OK"))
        XCTAssertEqual(calls.last!["params"]["arguments"]["path"].s, dir + "/Sources/A.swift")
        XCTAssertTrue(eng.call("vscode_hover", ["path": "/etc/passwd"]).hasPrefix("FAIL"))
        XCTAssertTrue(eng.call("vscode_hover", ["path": "../x"]).hasPrefix("FAIL"))
        try FileManager.default.createSymbolicLink(atPath: Files.join(dir, "out"), withDestinationPath: "/etc")
        XCTAssertTrue(eng.call("vscode_hover", ["path": "out/hosts"]).hasPrefix("FAIL"))                  // a link in the app's folder leads out of it
        let owner = OwnerMCP()
        XCTAssertTrue(owner.toolNames.contains("vscode_open_file"))
        XCTAssertTrue(owner.call("vscode_open_file", ["app": "demo", "path": "README.md"]).hasPrefix("OK"))
    }

    /// The studio reports, monitors and manages its own extension: versions, windows to reload, one update per shipped version.
    func testReportMonitorManage() throws {
        let home = Files.join(tmp, "home"), exts = Files.join(home, ".vscode/extensions")
        var ran: [[String]] = []
        let bundled = VSCodeBridge.bundledOverride, runner = VSCodeBridge.codeRunner, previousHome = VSCodeBridge.home
        VSCodeBridge.bundledOverride = "0.2.0"
        VSCodeBridge.codeRunner = { args in
            ran.append(args)
            if args[0] == "--install-extension" { try? Files.mkdir(Files.join(exts, "game-studio.studio-mcp-0.2.0")) }
            return ShResult(code: 0, out: "", err: "")
        }
        VSCodeBridge.home = home
        defer { VSCodeBridge.bundledOverride = bundled; VSCodeBridge.codeRunner = runner; VSCodeBridge.home = previousHome }
        XCTAssertEqual(VSCodeBridge.report(home: home)["state"].s, "missing")
        XCTAssertTrue(VSCodeBridge.monitor(force: true, home: home)["installed"].s.isEmpty)       // never installs by itself
        XCTAssertTrue(ran.isEmpty)
        try Files.mkdir(Files.join(exts, "game-studio.studio-mcp-0.1.0"))
        XCTAssertEqual(VSCodeBridge.report(home: home)["state"].s, "outdated")
        XCTAssertTrue(VSCodeBridge.older("0.9.0", "0.10.0") && !VSCodeBridge.older("1.0", "1.0.0"))
        // outdated: the monitor updates it once and tells the owner which windows still run the old one
        let r = VSCodeBridge.monitor(force: true, home: home)
        XCTAssertEqual(r["state"].s, "ok")
        XCTAssertEqual(r["installed"].s, "0.2.0")
        XCTAssertEqual(r["windows"][0]["version"].s, "0.1.0")
        XCTAssertTrue(r["windows"][0]["reload"].truthy && r["windows"][0]["responding"].truthy)
        let note = try XCTUnwrap(try DB.one("SELECT body FROM notifications WHERE subject='VS Code extension'"))["body"].s
        XCTAssertTrue(note.contains("updated from 0.1.0 to 0.2.0") && note.contains("reload"), note)
        VSCodeBridge.monitor(force: true, home: home)                                               // same state: no second notice
        XCTAssertEqual(try DB.q("SELECT id FROM notifications WHERE subject='VS Code extension'").count, 1)
        XCTAssertEqual(ran.count, 1)
        // owner side: status, reload the old window, remove; folders VS Code marked for removal do not count as installed
        let owner = OwnerMCP()
        let status = owner.call("vscode_extension", [:])
        XCTAssertTrue(status.hasPrefix("OK: extension 0.2.0, up to date · 1 window serving, 1 to reload") && status.contains("window 1 v0.1.0 (needs reload)"), status)
        XCTAssertTrue(owner.call("vscode_extension", ["action": "reload"]).contains("window 1: reloading"))
        XCTAssertEqual(calls.last!["params"]["name"].s, "reload_window")
        XCTAssertFalse(owner.toolNames.contains("vscode_reload_window"))
        XCTAssertTrue(owner.call("vscode_extension", ["action": "bogus"]).hasPrefix("FAIL"))
        XCTAssertTrue(try VSCodeBridge.manage("remove", home: home).0.hasPrefix("uninstalled"))
        try #"{"game-studio.studio-mcp-0.1.0":true,"game-studio.studio-mcp-0.2.0":true}"#.write(toFile: Files.join(exts, ".obsolete"), atomically: true, encoding: .utf8)
        XCTAssertNil(VSCodeBridge.installedVersion(home: home))
    }

    func testNoWindow() throws {
        try FileManager.default.removeItem(atPath: Files.join(VSCodeBridge.dir(), "1.json"))
        XCTAssertFalse(try MCPServer(role: "qa", project: "demo").toolNames.contains { $0.hasPrefix("vscode_") })
    }
}
