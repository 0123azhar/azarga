// Ports of tests/test_mcp_server.py, tests/test_cli.py and tests/test_soak.py, plus provider/model/effort choice.
@_spi(Internal) import SwilChainTools
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore

/// The `studio` binary built next to the test bundle.
func studioBinary() -> String { Bundle(for: Base.self).bundleURL.deletingLastPathComponent().appendingPathComponent("studio").path }

final class MCPTests: Base {
    var p: JSON = .null
    var root: String { p["workdir"].s }

    override func setUpWithError() throws {
        try super.setUpWithError()
        p = try Projects.new("Demo", parent: tmp, scaffold: false)
        try Files.write(Files.join(root, "App", "a.swift"), "let a = 1\n")
        try Files.write(Files.join(root, "README.md"), "readme\n")
    }

    func server(_ role: String, work: Int? = nil, actor: String = "agent") throws -> MCPServer {
        try MCPServer(role: role, project: "demo", workId: work, actor: actor)
    }

    func testUIToolsWithoutRunningApp() throws {
        let qa = try server("qa")
        XCTAssertTrue(Set(qa.toolNames).isSuperset(of: MCPServer.ui))
        XCTAssertFalse(try server("release").toolNames.contains("ui_tap"))
        XCTAssertTrue(qa.call("ui_view").contains("no app running"))
        XCTAssertTrue(qa.call("ui_tap", ["label": "Save"]).contains("ui_launch first"))
        XCTAssertTrue(qa.call("ui_launch", ["platform": "windows"]).hasPrefix("FAIL"))
        XCTAssertTrue(qa.call("ui_quit").contains("nothing was running"))
        for more in [[:], ["platform": "macos", "text": "x"]] as [JSON] {                         // app_ui has them for other actions
            var args = more
            args["app"] = "demo"; args["action"] = "view"
            XCTAssertTrue(OwnerMCP().call("app_ui", args).contains("no app running"), more.dump())
        }
        XCTAssertTrue(OwnerMCP().call("app_ui", ["app": "demo", "action": "view", "element": 3]).contains("unknown argument 'element'"))
        let r = qa.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "ui_view"]])!
        XCTAssertEqual(r["result"]["content"].arr.count, 1)                        // no screenshot without an app
    }

    func testWholeDesktopToolsAreOwnerEnabledRoleScopedAndRedacted() throws {
        XCTAssertTrue(MCPServer.computer.isDisjoint(with: try server("engineer").toolNames))
        try Config.set("security.desktop_control.enabled", true)
        XCTAssertTrue(Set(try server("engineer").toolNames).isSuperset(of: MCPServer.computer))
        XCTAssertTrue(Set(try server("qa").toolNames).isSuperset(of: MCPServer.computer))
        XCTAssertTrue(MCPServer.computer.isDisjoint(with: try server("research").toolNames))
        let engineer = try server("engineer")
        try Config.set("security.desktop_control.enabled", false) // keep this test from emitting real input
        _ = engineer.call("computer_type", ["text": "not-in-audit"])
        let row = try XCTUnwrap(DB.q("SELECT data FROM audit WHERE event='mcp.call' AND ref='computer_type'").last)
        let data = try XCTUnwrap(JSON.parse(row["data"].str))
        XCTAssertEqual(data["args"]["text"].s, "[redacted 12 characters]")
        XCTAssertFalse(row["data"].s.contains("not-in-audit"))
    }

    func testQuickFixGetsOnlyRepositoryAndTerminalTools() throws {
        let id = try Projects.enqueue("demo", "fix", "Correct a label")
        try DB.workSet(id, ["stage": "quick_fix"])
        let names = Set(try server("engineer", work: id).toolNames)
        XCTAssertTrue(names.contains("file_edit"))
        XCTAssertTrue(names.isDisjoint(with: ["apple_install_launch", "ui_launch", "project_check"]))
        try DB.workSet(id, ["stage": "build"])
        XCTAssertTrue(try server("engineer", work: id).toolNames.contains("apple_install_launch"))
    }

    func testRoleAllowlists() throws {
        // a project with command checks gets every allowed tool (without them project_check is left out)
        try DB.x("UPDATE projects SET policy=? WHERE slug='demo'", (["checks": [["name": "unit", "cmd": ["/bin/sh", "-c", "true"]]]] as JSON).dump())
        XCTAssertEqual(Set(try server("engineer").toolNames), MCPServer.roles["engineer"])
        XCTAssertEqual(Set(try server("assistant").toolNames), ["studio_status", "usage_status", "pending_approvals", "notifications"])
        for (role, names) in MCPServer.roles {
            XCTAssertTrue(names.isDisjoint(with: ["release_execute", "approval_respond", "repo_commit"]), role)
            XCTAssertEqual(Set(try server(role).toolNames), names, role)             // every allowed tool exists
        }
        XCTAssertFalse(try server("research").toolNames.contains("repo_delete"))
        XCTAssertThrowsError(try server("root"))
    }

    func testPathScopeAndAudit() throws {
        let srv = try server("engineer", actor: "agent:test")
        XCTAssertTrue(srv.call("repo_delete", ["path": "App/a.swift"]).hasPrefix("OK"))
        XCTAssertFalse(Files.exists(Files.join(root, "App/a.swift")))
        for bad in ["README.md", "../outside.txt", "/etc/hosts", ".git/config", "App/../../x"] {
            XCTAssertTrue(srv.call("repo_delete", ["path": J(bad)]).hasPrefix("FAIL"), bad)
        }
        XCTAssertTrue(Files.exists(Files.join(root, "README.md")))
        let a = try DB.q("SELECT actor, ref, data FROM audit WHERE event='mcp.call'")
        XCTAssertEqual(a.count, 6)
        XCTAssertEqual(a[0]["actor"].s, "agent:test")
        XCTAssertEqual(a.filter { JSON.parse($0["data"].str)?["ok"] == false }.count, 5)
    }

    func testSymlinkCannotEscapeTheRepository() throws {
        try FileManager.default.createSymbolicLink(atPath: Files.join(root, "App", "out"), withDestinationPath: tmp)
        XCTAssertTrue(try server("engineer").call("repo_delete", ["path": "App/out/gshome"]).hasPrefix("FAIL"))
        XCTAssertTrue(Files.exists(Files.join(tmp, "gshome")))
    }

    func testRagScopeFixedByBinding() throws {
        _ = try Rag.ingestText("project:demo", "docs/x.md", "# Saving\n\nwombat persistence plan", "requirements")
        _ = try Rag.ingestText("project:other", "docs/y.md", "# Secret\n\nwombat other project", "requirements")
        let out = try server("planning").call("rag_search", ["query": "wombat"])
        XCTAssertTrue(out.contains("docs/x.md"))
        XCTAssertFalse(out.contains("docs/y.md"))
    }

    func testOutputIsFiltered() throws {
        for i in 0..<40 { try Files.write(Files.join(root, "f\(i).txt"), "x") }
        let lines = try server("qa").call("repo_status").lines
        XCTAssertTrue(lines[0].hasPrefix("OK: head"))
        XCTAssertLessThanOrEqual(lines.count, MCPServer.maxLines + 2)
        XCTAssertTrue(lines.last!.contains("more lines"))
    }

    func testAssistantSeesRequestsButNoCodes() throws {
        let w = try Projects.enqueue("demo", "release", "Ship")
        let code = try XCTUnwrap(Approvals.request("demo", "upload", ["build": "1"], workId: w, summary: "Upload build 1").1)
        let srv = try server("assistant")
        let out = srv.call("pending_approvals") + srv.call("notifications") + srv.call("studio_status")
        XCTAssertTrue(out.contains("Upload build 1"))
        XCTAssertFalse(out.replacingOccurrences(of: "approval", with: "").contains(code.prefix(4)))
        XCTAssertFalse(out.contains("code_hash"))
    }

    func testJsonRpcProtocol() throws {
        let srv = try server("assistant")
        let initR = try XCTUnwrap(srv.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-03-26"]]))
        XCTAssertEqual(initR["result"]["protocolVersion"].s, "2025-03-26")
        XCTAssertFalse(initR["result"]["capabilities"]["tools"].isNull)
        XCTAssertNil(srv.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]))
        let list = try XCTUnwrap(srv.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        XCTAssertEqual(Set(list["result"]["tools"].arr.map { $0["name"].s }), MCPServer.roles["assistant"])
        XCTAssertEqual(list["result"]["tools"].arr.first { $0["name"].s == "notifications" }?["inputSchema"]["properties"]["since_id"]["type"].s, "integer")
        let call = try XCTUnwrap(srv.handle(["jsonrpc": "2.0", "id": "x", "method": "tools/call", "params": ["name": "studio_status", "arguments": [:]]]))
        XCTAssertEqual(call["id"].s, "x")
        XCTAssertTrue(call["result"]["content"][0]["text"].s.hasPrefix("OK: project demo"))
        XCTAssertEqual(call["result"]["isError"], false)
        XCTAssertEqual(srv.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "repo_delete"]])?["error"]["code"].int, -32602)
        XCTAssertEqual(srv.handle(["jsonrpc": "2.0", "id": 4, "method": "nope"])?["error"]["code"].int, -32601)
        XCTAssertEqual(srv.handle(["jsonrpc": "2.0", "id": 5, "method": "ping"])?["result"], [:])
    }

    func testStdioEntrypointListsTools() throws {
        let msgs: [JSON] = [["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]],
                            ["jsonrpc": "2.0", "method": "notifications/initialized"], ["jsonrpc": "2.0", "id": 2, "method": "tools/list"]]
        let r = Sh.run([studioBinary(), "mcp", "--role", "assistant", "--project", "demo"], input: msgs.map { $0.dump() }.joined(separator: "\n") + "\n", timeout: 30)
        XCTAssertTrue(r.ok, r.text)
        let replies = r.out.lines.compactMap { JSON.parse($0) }
        XCTAssertEqual(replies.map { $0["id"].int }, [1, 2])
        XCTAssertEqual(replies[1]["result"]["tools"].arr.map { $0["name"].s }.sorted(), MCPServer.roles["assistant"]!.sorted())
    }

    func testPlatformAliases() throws {
        var calls: [String] = []
        var simulatorCalls: [[String]] = []
        let orig = MCPServer.xcode, savedRunner = Simulator.runner
        MCPServer.xcode = { _, _, plat, action, _, _ in
            calls.append("\(plat):\(action)")
            return ["result": "pass", "summary": "ok"]
        }
        Simulator.runner = { args, _ in
            simulatorCalls.append(args)
            if args[2] == "list" {
                return ShResult(code: 0, out: #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[{"name":"iPhone 16","udid":"A0B1C2D3-E4F5-6789-ABCD-0123456789AB","state":"Shutdown","isAvailable":true}]}}"#, err: "")
            }
            return ShResult(code: 0, out: "", err: "")
        }
        defer { MCPServer.xcode = orig; Simulator.runner = savedRunner }
        let srv = try server("qa")
        for p in ["ios", "iphonesimulator", "macos-appstore"] { XCTAssertTrue(srv.call("apple_test", ["platform": J(p)]).hasPrefix("OK"), p) }
        XCTAssertEqual(calls, ["ios-build:build", "ios-sim:test", "macos:test"])
        XCTAssertEqual(simulatorCalls, [["xcrun", "simctl", "list", "devices", "available", "-j"],
                                        ["xcrun", "simctl", "boot", "A0B1C2D3-E4F5-6789-ABCD-0123456789AB"],
                                        ["xcrun", "simctl", "bootstatus", "A0B1C2D3-E4F5-6789-ABCD-0123456789AB", "-b"]])
    }

    /// Three tests failed only on the owner's tablet, and the agent that had to repair them could run them nowhere but in the simulator.
    func testATestRunsOnTheConnectedDevice() throws {
        var calls: [String] = []
        let saved = (MCPServer.devices, MCPServer.xcode)
        defer { (MCPServer.devices, MCPServer.xcode) = saved }
        let tablet: JSON = ["name": "Tablet", "udid": "U1", "type": "iPad", "paired": true, "available": true, "dev_mode": true]
        MCPServer.xcode = { _, _, plat, action, d, _ in
            calls.append("\(plat):\(action):\(d?["udid"].s ?? "")")
            return ["result": "pass", "summary": "ok"]
        }
        let srv = try server("engineer")
        MCPServer.devices = { [["name": "Phone", "udid": "U2", "type": "iPhone", "paired": true, "available": false, "dev_mode": true, "state": "unavailable"], tablet] }
        XCTAssertTrue(srv.call("apple_test", ["platform": "ios-device"]).hasPrefix("OK: test ios-device on Tablet: pass"))
        XCTAssertEqual(calls, ["ios-device:test:U1"])
        let phone = srv.call("apple_test", ["platform": "ios-device", "device": "Phone"])
        XCTAssertTrue(phone.contains("Unlock Phone"), "the one that was asked for, or none: \(phone)")
        let none = srv.call("apple_test", ["platform": "ios-device", "device": "Watch"])
        XCTAssertTrue(none.contains("no device matches 'Watch'"), none)
        XCTAssertEqual(calls.count, 1)
        try DB.x("UPDATE projects SET platforms='[\"ios\"]' WHERE slug='demo'")
        XCTAssertTrue(srv.call("apple_test", ["platform": "ios-device"]).hasPrefix("FAIL"), "an app for the iPhone is not tested on an iPad")
        try DB.x("UPDATE projects SET platforms='[\"ios\",\"ipados\"]' WHERE slug='demo'")
        XCTAssertTrue(srv.call("apple_build", ["platform": "ios-device"]).hasPrefix("FAIL"), "apple_install_launch builds for a device")
        MCPServer.devices = { [] }
        XCTAssertTrue(srv.call("apple_test", ["platform": "ios-device"]).contains("no iPhone or iPad connected"))
        XCTAssertEqual(calls.count, 1)
    }

    func testInstallLaunchResolvesDeviceOnce() throws {
        let dev: JSON = ["name": "iPad", "udid": "U1", "available": true, "state": "available (paired)", "type": "iPad", "model": "x", "os": "27"]
        var calls: [String] = []
        let saved = (MCPServer.devices, MCPServer.xcode, MCPServer.installLaunch)
        MCPServer.devices = { [dev, ["name": "iPhone", "udid": "U2", "available": false, "state": "unavailable"]] }
        MCPServer.xcode = { _, _, plat, _, d, _ in
            calls.append("\(plat):\(d?["udid"].s ?? "")")
            return ["result": "pass", "summary": "ok"]
        }
        MCPServer.installLaunch = { _, _, d in
            calls.append("install:\(d["udid"].s)")
            return ["result": "pass", "summary": "alive"]
        }
        defer { (MCPServer.devices, MCPServer.xcode, MCPServer.installLaunch) = saved }
        let srv = try server("qa", work: 1)
        XCTAssertTrue(srv.call("apple_install_launch", ["device": "iPad"]).hasPrefix("OK"))
        let again = srv.call("apple_install_launch", ["device": "U1"])           // a pass is done, not a failure to retry in a loop
        XCTAssertTrue(again.hasPrefix("OK: already installed and launched on iPad for this code"), again)
        XCTAssertTrue(srv.call("apple_install_launch", ["device": "iPhone"]).contains("waiting for the owner"))
        XCTAssertTrue(srv.call("apple_install_launch", ["device": "Nope"]).hasPrefix("FAIL"))
        XCTAssertEqual(calls, ["ios-device:U1", "install:U1"])
        try Files.write(Files.join(root, "App", "a.swift"), "let a = 22\n")     // the code changed (a debug round): a fresh device run
        XCTAssertTrue(srv.call("apple_install_launch", ["device": "iPad"]).hasPrefix("OK: install+launch on iPad"))
        XCTAssertEqual(calls, ["ios-device:U1", "install:U1", "ios-device:U1", "install:U1"])
    }

    /// Work 22: agents called apple_install_launch 11x after "already attempted". The answer says to stop and use the evidence,
    /// and the audit row keeps the failure's reason (Codex spans once recorded only "failed").
    func testRepeatedDeviceFailureSaysStopAndAuditKeepsReason() throws {
        let dev: JSON = ["name": "iPhone", "udid": "U5", "available": true, "state": "available (paired)", "type": "iPhone", "model": "x", "os": "27"]
        let saved = (MCPServer.devices, MCPServer.xcode, MCPServer.installLaunch)
        MCPServer.devices = { [dev] }
        MCPServer.xcode = { _, _, _, _, _, _ in ["result": "pass", "summary": "ok"] }
        MCPServer.installLaunch = { _, _, _ in ["result": "fail", "summary": "launched but the process exited within 8s", "evidence_id": 41] }
        defer { (MCPServer.devices, MCPServer.xcode, MCPServer.installLaunch) = saved }
        let srv = try server("qa", work: 6)
        XCTAssertTrue(srv.call("apple_install_launch", ["device": "iPhone"]).hasPrefix("FAIL"))
        let again = srv.call("apple_install_launch", ["device": "iPhone"])
        XCTAssertTrue(again.contains("already attempted") && again.contains("Stop:") && again.contains("(#41)"), again)
        let a = try XCTUnwrap(DB.one("SELECT data FROM audit WHERE event='mcp.call' AND ref='apple_install_launch' ORDER BY seq DESC LIMIT 1"))
        let d = try XCTUnwrap(JSON.parse(a["data"].s))
        XCTAssertEqual(d["ok"], .bool(false)); XCTAssertTrue(d["error"].s.hasPrefix("already attempted on iPhone"), d["error"].s)
    }

    func testRepoLogSearchesHistory() throws {
        try Files.write(Files.join(root, "App", "a.swift"), "let marker = 1\n")
        _ = Git.run(root, "add", "-A"); _ = Git.run(root, "commit", "-qm", "add marker")
        let srv = try server("qa")
        let hit = srv.call("repo_log", ["search": "marker"])
        XCTAssertTrue(hit.hasPrefix("OK") && hit.contains("add marker") && hit.contains("App/a.swift"), hit)
        XCTAssertTrue(srv.call("repo_log", ["regex": "nothing_like_this_\\d"]).contains("no matching commits"))
        XCTAssertTrue(srv.call("repo_log", ["search": "x", "path": "../out"]).hasPrefix("FAIL"))
    }

    func testToolsAnAgentWouldMisuse() throws {
        XCTAssertFalse(try server("qa").toolNames.contains("project_check"), "no command checks: every call would fail")
        let found = AgentFiles.search(root, "(?i)let A")                       // PCRE inline flag from an agent
        XCTAssertTrue(found.hasPrefix("OK: 1 matches"), found)
        XCTAssertTrue(Apple.blockerOf("error: Device \"iPad\" isn't registered in your developer account.").hasPrefix("Register this device"))
        let srv = try server("qa", work: 4)
        let a = srv.call("failure_record", ["check_name": "device proof", "symptoms": "no device", "next_action": "owner"])
        let b = srv.call("failure_record", ["check_name": "device proof", "symptoms": "still no device", "next_action": "owner"])
        XCTAssertEqual(a, b, "the same open check on the same item is one record")
        XCTAssertEqual(try DB.one("SELECT COUNT(*) n, MAX(symptoms) s FROM failures WHERE work_id=4")?["s"].s, "still no device")
    }

    func testInstallLaunchLockedPhoneCanBeRetried() throws {
        let dev: JSON = ["name": "iPhone", "udid": "U3", "available": true, "state": "available (paired)", "type": "iPhone", "model": "iPhone 13 Pro", "os": "27"]
        var launches = 0
        let saved = (MCPServer.devices, MCPServer.xcode, MCPServer.installLaunch)
        MCPServer.devices = { [dev] }
        MCPServer.xcode = { _, _, _, _, _, _ in ["result": "pass", "summary": "ok"] }
        MCPServer.installLaunch = { _, _, _ in
            launches += 1
            return launches == 1 ? ["result": "blocked", "summary": "device was not, or could not be, unlocked", "blocker": "Unlock the device"]
                : ["result": "pass", "summary": "alive"]
        }
        defer { (MCPServer.devices, MCPServer.xcode, MCPServer.installLaunch) = saved }
        let srv = try server("qa", work: 2)
        let first = srv.call("apple_install_launch", ["device": "iPhone 13 Pro"])  // model name resolves to the phone
        XCTAssertTrue(first.contains("owner fix: Unlock"), first)
        let soon = srv.call("apple_install_launch", ["device": "iPhone"])
        XCTAssertTrue(soon.contains("could not be, unlocked") && soon.contains("retry allowed in"), soon)
        let key = "device_attempt:demo:2:U3"
        var v = try DB.kvGet(key); v["ts"] = .double(now() - 120); try DB.kvSet(key, v)
        XCTAssertTrue(srv.call("apple_install_launch", ["device": ""]).hasPrefix("OK"))   // empty = the only available device
        XCTAssertEqual(launches, 2)
        XCTAssertTrue(Apple.blockerOf("BSErrorCodeDescription = Locked").hasPrefix("Unlock"))
        // a pre-fix record ("fail" for a locked phone) is reclassified from its evidence and no longer blocks a retry
        try DB.kvSet("device_attempt:demo:3:U3", J("fail"))
        _ = try Apple.record("demo", 3, "real-device", "install+launch", "iPhone", "fail", "install or launch failed | could not be, unlocked", logPath: "", sdk: "", os: "", device: "iPhone")
        try DB.x("UPDATE evidence SET ts=ts-120 WHERE work_id=3")
        let legacy = try server("qa", work: 3).call("apple_install_launch", ["device": "iPhone"])
        XCTAssertTrue(legacy.hasPrefix("OK"), legacy)
        // a pass recorded before code versions were kept is not tied to the current code and must not block a fresh run
        try DB.kvSet("device_attempt:demo:4:U3", ["result": "pass", "summary": "alive", "blocker": "", "ts": .double(now())])
        let before = launches
        let old = try server("qa", work: 4).call("apple_install_launch", ["device": "iPhone"])
        XCTAssertTrue(old.hasPrefix("OK") && launches == before + 1, old)
        XCTAssertTrue(try server("qa", work: 4).call("apple_install_launch", ["device": "iPhone"]).contains("already installed"))
    }

    /// Work 22: an iPad missing from the developer account was rebuilt in every round because each QA commit changed the code.
    /// An owner blocker survives code changes and each further blocked attempt doubles the wait.
    func testOwnerBlockedDeviceBacksOffAcrossCodeChanges() throws {
        let dev: JSON = ["name": "iPad", "udid": "U9", "available": true, "state": "available (paired)", "type": "iPad", "model": "iPad Air", "os": "26"]
        var builds = 0
        let saved = (MCPServer.devices, MCPServer.xcode, MCPServer.installLaunch)
        MCPServer.devices = { [dev] }
        MCPServer.xcode = { _, _, _, _, _, _ in
            builds += 1
            return ["result": "blocked", "summary": "Device isn't registered in your developer account", "blocker": "Register the iPad"]
        }
        defer { (MCPServer.devices, MCPServer.xcode, MCPServer.installLaunch) = saved }
        let srv = try server("qa", work: 5), key = "device_attempt:demo:5:U9"
        XCTAssertTrue(srv.call("apple_install_launch", ["device": "iPad"]).contains("Register the iPad"))
        try Files.write(Files.join(root, "App", "a.swift"), "let a = 2\n")             // new code does not clear the blocker
        XCTAssertTrue(srv.call("apple_install_launch", ["device": "iPad"]).contains("retry allowed in"))
        XCTAssertEqual(builds, 1)
        var v = try DB.kvGet(key); v["ts"] = .double(now() - 61); try DB.kvSet(key, v)
        _ = srv.call("apple_install_launch", ["device": "iPad"])                      // one retry after the wait: still blocked
        XCTAssertEqual(builds, 2)
        v = try DB.kvGet(key); XCTAssertEqual(v["blocked_n"].int, 1)
        v["ts"] = .double(now() - 61); try DB.kvSet(key, v)
        XCTAssertTrue(srv.call("apple_install_launch", ["device": "iPad"]).contains("retry allowed in"))   // now two minutes
        XCTAssertEqual(builds, 2)
    }

    func testProjectCheckAndPolicyWriteScope() throws {
        try DB.x("UPDATE projects SET policy=? WHERE slug='demo'", (["write": ["studio/**"], "checks": [["name": "good", "cmd": ["/bin/sh", "-c", "echo fine"]]]] as JSON).dump())
        let srv = try server("qa")
        XCTAssertEqual(srv.write, ["studio/**"])
        XCTAssertTrue(MCPServer.roles["engineer"]!.contains("project_check"))
        XCTAssertTrue(srv.call("project_check").hasPrefix("OK: good: pass"))
        XCTAssertTrue(srv.call("project_check", ["name": "nope"]).hasPrefix("FAIL"))
    }
}

final class CLITests: Base {
    func run(_ argv: String...) -> (code: Int32, out: String) { CLI.main(argv) }

    func testFlow() throws {
        var (code, o) = run("new", "Cli Demo", "--parent", tmp, "--no-scaffold")
        XCTAssertEqual(code, 0, o)
        XCTAssertTrue(o.hasPrefix("OK: created cli-demo"))
        (code, o) = run("enqueue", "cli-demo", "feature", "Add dark mode", "--payload", "{\"package\": false}")
        let wid = try XCTUnwrap(Int(o.components(separatedBy: "#")[1].trimmed))
        XCTAssertEqual(try DB.work(wid)?["payload"], ["package": false])
        XCTAssertTrue(run("status").out.contains("Add dark mode"))
        XCTAssertTrue(run("pause", "--work", String(wid)).out.contains("paused"))
        XCTAssertTrue(run("resume", "--work", String(wid)).out.contains("queued"))
        // It said "OK: work #1: failed" and did nothing, while the window offers both for the same item.
        try DB.workSet(wid, ["state": "failed", "attempts": 3, "last_result": "the build broke"])
        XCTAssertTrue(run("status").out.contains("#\(wid) feature failed") && run("status").out.contains("the build broke"), run("status").out)
        XCTAssertEqual(run("pause", "--work", String(wid)).code, 1)
        XCTAssertEqual(run("resume", "--work", String(wid)).out, "OK: work #\(wid): queued\n")
        XCTAssertEqual(try DB.work(wid)?["attempts"].int, 0)
        try DB.workSet(wid, ["state": "failed"])
        XCTAssertEqual(run("cancel", "--work", String(wid)).out, "OK: work #\(wid): cancelled\n")
        XCTAssertEqual(run("resume", "--work", String(wid)).out, "FAIL: #\(wid) is cancelled; there is nothing to resume\n")
        XCTAssertFalse(AppState.updateWork(wid, action: "resume")["ok"].truthy)
        try DB.workSet(wid, ["state": "queued"])
        _ = run("pause", "--all")
        XCTAssertTrue(run("status").out.contains("ALL PAUSED"))
        _ = run("resume", "--all")
        XCTAssertEqual(run("cancel", "--all").code, 1)
        XCTAssertEqual(run("pause").code, 1)
        XCTAssertEqual(run("enqueue", "cli-demo").code, 1)                          // missing arguments: usage, not a crash
        XCTAssertEqual(run("nonsense").code, 1)
        XCTAssertTrue(run("help").out.contains("audit-verify"))
        XCTAssertTrue(run("help", "folder").out.hasPrefix("OK: usage: studio folder "))
        XCTAssertEqual(run("help", "nonsense").code, 1)
        XCTAssertEqual(run("platforms", "cli-demo", "--set", "macos").out, "OK: cli-demo builds for: macos-appstore\n")
        XCTAssertTrue(run("policy", "cli-demo", "--set", "{\"providers\": [\"claude\"]}").out.contains("\"providers\""))
        XCTAssertEqual(try DB.project("cli-demo")?["policy"]["providers"].strings, ["claude"])
    }

    // An OS was taken away before the last one was refused, and a misspelled one was dropped without a word.
    func testPlatformsChangeTogetherOrNotAtAll() throws {
        _ = try Projects.new("Two", platforms: ["ios", "macos-appstore"], parent: tmp, scaffold: false)
        for (set, why) in [("windows", "unknown OS windows"), ("ios,macso", "unknown OS macso"), ("", "an app must build for at least one OS")] {
            XCTAssertTrue(run("platforms", "two", "--set", set).out.hasPrefix("FAIL: \(why)"), run("platforms", "two", "--set", set).out)
            XCTAssertEqual(try DB.project("two")?["platforms"].strings, ["ios", "macos-appstore"], set)
        }
        XCTAssertEqual(run("platforms", "two", "--set", "macos, ipados").out, "OK: two builds for: ipados, macos-appstore\n")
    }

    // `studio adopt … MyApp` made "myapp", and `studio enqueue MyApp …` then said "unknown project MyApp".
    func testAnAppIsFoundByItsNameAsTyped() throws {
        _ = try Projects.new("Café Timer", parent: tmp, scaffold: false)
        XCTAssertEqual(run("enqueue", "Café Timer", "feature", "Share a recipe").out, "OK: queued work #1\n")
        XCTAssertEqual(try DB.work(1)?["project"].s, "cafe-timer")
        XCTAssertTrue(run("status", "--project", "Cafe Timer").out.contains("cafe-timer [active]"), run("status", "--project", "Cafe Timer").out)
        XCTAssertEqual(run("platforms", "CAFE-TIMER").out, "OK: cafe-timer builds for: ios, ipados\n")
        XCTAssertTrue(run("bundle", "Café Timer").out.contains("cafe-timer: "), run("bundle", "Café Timer").out)
        XCTAssertEqual(run("pause", "--project", "Café Timer").code, 0)
        XCTAssertEqual(try DB.project("cafe-timer")?["state"].s, "paused")
        XCTAssertEqual(run("enqueue", "Tea Timer", "feature", "x").out, "FAIL: unknown project Tea Timer\n")      // as typed, not as looked up
        XCTAssertEqual(CLI.commands.filter(\.takesApp).map(\.name),
                       ["bundle", "policy", "suggest", "enqueue", "workspace", "chat", "platforms", "device-check", "folder", "sync", "factory", "handoff"])
    }

    // These answered OK for a name that does not exist, or crashed on the number.
    func testACommandForSomethingUnknownFails() throws {
        for (args, why) in [("remote revoke c_nosuch", "no remote client c_nosuch"), ("trace 99", "no work #99"), ("rag --scope project:nosuch --query x", "unknown project nosuch"),
                            ("quota-set claude_sub nosuchwin 10", "unknown window nosuchwin"), ("privacy --unprotect com.nosuch.app", "com.nosuch.app is not a protected app"),
                            ("remote start --port 70000", "--port must be 1 to 65535"), ("remote start --port -1", "--port must be 1 to 65535"),
                            ("notify-setup imessage", "imessage needs --to"), ("notify-setup pigeon --off", "channel must be ntfy or imessage"),
                            ("status --project nosuch", "unknown project nosuch"), ("runs --project nosuch", "unknown project nosuch"),
                            ("approvals --project nosuch", "unknown project nosuch"), ("diag trace 99", "no work #99"), ("diag cost 99", "no work #99"),
                            ("connect nosuch", "studio could not be attached to 1 of 1 chat app")] {
            let r = CLI.main(args.split(separator: " ").map(String.init))
            XCTAssertTrue(r.code == 1 && r.out.hasPrefix("FAIL: \(why)"), "\(args): \(r.out)")
        }
        XCTAssertNil(try DB.one("SELECT 1 FROM audit WHERE event='remote.revoke'"))
        XCTAssertTrue(run("notify-setup", "imessage", "--to", "+1555").out.hasPrefix("OK: imessage push on"))
        XCTAssertEqual(run("notify-setup", "imessage", "--off").out, "OK: imessage push off\n")                   // it asked for --to
        XCTAssertFalse(Notify.channels().contains("imessage"))
        XCTAssertTrue(run("notify-setup", "imessage").out.hasPrefix("OK: imessage push on"))                      // the address is still known
        XCTAssertEqual(run("notify-setup", "ntfy", "--off").out, "OK: ntfy push off\n")
        XCTAssertTrue(Config.get("notify.ntfy.topic").s.isEmpty)                                                  // switching off sets nothing up
    }

    // The usage line says what an option is. A second list in the parser missed five switches, which then asked for a value.
    func testTheUsageDecidesWhichOptionsTakeAValue() throws {
        try project()
        let repo = Files.join(tmp, "mine")
        checkedGit(tmp, "init", "-q", repo)
        try Files.write(Files.join(repo, "a.txt"), "a")
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "a")
        XCTAssertTrue(run("adopt", repo, "Mine", "--check").out.hasPrefix("OK: safe to adopt"), run("adopt", repo, "Mine", "--check").out)
        for mode in ["--shared", "--separate"] { XCTAssertTrue(run("folder", "nope", mode).out.hasPrefix("FAIL: unknown app nope"), mode) }
        for mode in ["--deliver", "--save", "--discard"] { XCTAssertTrue(run("sync", "nope", mode).out.hasPrefix("FAIL: unknown app nope"), mode) }
        XCTAssertTrue(run("agent", "ask", "--new").out.hasPrefix("FAIL: usage: studio agent ask"), run("agent", "ask", "--new").out)
        func options(_ command: String) -> [String: Bool]? { CLI.commands.first { $0.name == command }?.options }
        XCTAssertEqual(options("folder"), ["help": false, "shared": false, "separate": false, "moved": true])
        XCTAssertEqual(options("components"), ["help": false, "on": false, "off": false, "yes": false])
        XCTAssertEqual(options("waiting"), ["help": false, "popup": false, "auto": true])
        XCTAssertEqual(options("run"), ["help": false, "drain": false, "wait-quota": false, "ticks": true])
    }

    func testAMistypedOptionIsNamedAndNothingRuns() throws {
        try project()
        func queued() throws -> Int? { try DB.one("SELECT count(*) n FROM work")?["n"].int }
        let before = try queued()
        let typo = run("enqueue", "demo", "fix", "Title", "--priorty", "5")
        XCTAssertTrue(typo.code == 1 && typo.out.hasPrefix("FAIL: unknown option --priorty\nusage: studio enqueue <project> <kind> <title>"), typo.out)
        XCTAssertEqual(try queued(), before)
        XCTAssertTrue(run("pause", "--all=yes").out.hasPrefix("FAIL: --all takes no value"))
        XCTAssertTrue(run("pause", "--work").out.hasPrefix("FAIL: --work needs a value"))
        XCTAssertTrue(run("cancel", "--all").out.hasPrefix("FAIL: unknown option --all"))
    }

    /// `studio state | head -1`: the write to a reader that has gone raised an exception that Swift cannot catch (exit 134).
    func testAReaderThatHasGoneDoesNotCrashTheCommand() throws {
        let studio = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("studio").path
        let r = Sh.run(["/bin/bash", "-c", "trap '' PIPE; { sleep 0.2; exec \"$0\" help; } | true; echo \"exit ${PIPESTATUS[0]}\"", studio], timeout: 60)
        XCTAssertEqual(r.out.trimmed, "exit 0", r.text)
    }

    func testApprove() throws {
        try project()
        let code = try XCTUnwrap(Approvals.request("demo", "upload", ["b": 1], summary: "Upload").1)
        XCTAssertTrue(run("approvals").out.contains("1 pending"))
        XCTAssertEqual(run("approve", "XXXXXXXX").code, 1)
        let r = run("approve", dash(code))
        XCTAssertEqual(r.code, 0, r.out)
        XCTAssertTrue(r.out.contains("approved"))
        for (before, after) in [("waiting_approval", "queued"), ("paused", "paused")] {      // "requeued", said of an item that stays paused
            let w = try Projects.enqueue("demo", "release", "Ship it"), again = try XCTUnwrap(Approvals.request("demo", "upload", ["b": .int(w)], workId: w, summary: "Upload").1)
            try DB.workSet(w, ["state": before])
            let said = run("approve", dash(again)).out
            XCTAssertTrue(said.contains("(work #\(w) is \(after))"), said)
        }
    }

    func testUsageQuotaAuditDoctorRag() throws {
        XCTAssertEqual(run("quota-set", "codex_sub", "seven_day", "82").code, 0)
        let o = run("usage").out
        XCTAssertTrue(o.contains("manual"))
        XCTAssertTrue(o.contains("used    82%"), o)
        XCTAssertLessThanOrEqual(o.lines.count, CLI.maxLines + 3)
        XCTAssertTrue(run("audit-verify").out.contains("intact"))
        XCTAssertTrue(run("doctor").out.contains("no provider calls"))
        // one comma too many put every setting back to its default, and nothing said so
        let file = Files.join(Config.home(), "config.json"), good = Files.read(file) ?? "{}"
        try Files.write(file, "{\"max_parallel\": 1,}")
        let damaged = run("doctor"), line = "\(file) is not valid JSON, so every setting has its default value"
        XCTAssertTrue(damaged.out.hasPrefix("FAIL") && damaged.out.contains(line), damaged.out)
        XCTAssertTrue(try Diag.triage().contains { $0.level == 0 && $0.title.hasPrefix(line) })
        XCTAssertTrue(try AppState.state()["waits"].strings.contains { $0.hasPrefix("Settings: \(line)") })
        try Files.write(file, good)
        XCTAssertFalse(run("doctor").out.contains(line))
        XCTAssertEqual(run("rag", "--query", "x").code, 1)
        XCTAssertEqual(run("quota-set", "bogus", "five_hour", "1").code, 1)
        XCTAssertEqual(run("waiting").code, 0)
        XCTAssertEqual(run("notify-test").code, 1)                                  // no push channel configured
    }

    func testBinaryEntrypoint() throws {
        let r = Sh.run([studioBinary(), "audit-verify"], timeout: 30)
        XCTAssertTrue(r.ok, r.text)
        XCTAssertTrue(r.out.hasPrefix("OK: audit chain intact"))
        XCTAssertTrue(Config.home().hasPrefix(tmp))
        XCTAssertEqual(Sh.run([studioBinary(), "pause"], timeout: 30).code, 1)
    }
}

/// Owner choice of provider, model and effort: per work item, per specialist, per tier.
final class ModelsTests: Base {
    var w = 0, fs: FakeStream!
    private var oldStream = Providers.streamer

    override func setUpWithError() throws {
        try super.setUpWithError()
        w = try project()
        try fresh("claude_sub", 10)
        try fresh("codex_sub", 10)
    }

    func route(_ node: String = "build", _ kind: String = "build") throws -> JSON { try XCTUnwrap(Experts.route(w, node, kind).0) }

    func testWorkItemChoiceBeatsSpecialistAndPolicy() throws {
        try Config.set("routing.provider_nodes", ["codex": ["decide", "qa"]])
        XCTAssertEqual(try route()["provider"].s, "claude")
        try Models.setSpecialist("apple_engineering", provider: "claude", model: "opus", effort: "max")
        var r = try route()
        XCTAssertEqual([r["provider"].s, r["model"].s, r["effort"].s], ["claude", "opus", "max"])
        XCTAssertTrue(r["reason"].s.contains("specialist setting: claude, opus, effort max"), r["reason"].s)
        try Models.setWork(w, provider: "codex", model: nil, effort: nil)
        r = try route()
        XCTAssertEqual(r["provider"].s, "codex")                                   // the item's choice overrides the step policy
        XCTAssertEqual(r["model"].s, "gpt-5.6-terra")                              // opus is not a Codex model: the tier's model is used
        XCTAssertEqual(r["effort"].s, "xhigh")                                     // effort "max" comes from the specialist; Codex has no "max": lowered to its top level
        XCTAssertTrue(r["reason"].s.contains("this work item"))
        XCTAssertEqual(JSON.parse(try DB.one("SELECT inputs FROM routing WHERE id=?", r["id"])!["inputs"].str)?["chosen"]["provider"].s, "codex")
        try Models.setWork(w, provider: nil, model: nil, effort: nil)
        XCTAssertEqual(try route()["provider"].s, "claude")
    }

    func testSpecialistSettingsPerAppAndOSMostSpecificWins() throws {
        let app = try XCTUnwrap(DB.work(w))["project"].s
        let os = Set(try XCTUnwrap(DB.project(app))["platforms"].strings.map { String($0.split(separator: "-")[0]) }).intersection(Models.oses)
        try Models.setSpecialist("apple_engineering", provider: "claude", model: "opus", effort: "high")
        try Models.setSpecialist("apple_engineering", provider: nil, model: nil, effort: "low", os: "macos")
        try Models.setSpecialist("apple_engineering", provider: nil, model: "sonnet", effort: nil, app: app)
        var r = try route()
        XCTAssertEqual(r["model"].s, "sonnet")                                     // app beats everywhere
        XCTAssertEqual(r["effort"].s, os == ["macos"] ? "low" : "high")            // OS layer applies only when the run is for macOS
        var payload = try XCTUnwrap(DB.work(w))["payload"].obj
        payload["platform"] = "macos"
        try DB.workSet(w, ["payload": JSON.object(payload).dump()])
        r = try route()
        XCTAssertEqual([r["model"].s, r["effort"].s], ["sonnet", "low"])
        try Models.setSpecialist("apple_engineering", provider: nil, model: "haiku", effort: nil, app: app, os: "macos")
        XCTAssertEqual(try route()["model"].s, "haiku")                            // app on OS beats app
        XCTAssertTrue(try route()["reason"].s.contains("this app on macos"))
        try Models.setSpecialist("apple_engineering", provider: nil, model: nil, effort: nil, app: app, os: "macos")
        XCTAssertNil(Config.get("routing.scoped").obj["app:\(app)|os:macos"])           // clearing removes the empty scope
        XCTAssertThrowsError(try Models.setSpecialist("apple_engineering", provider: nil, model: nil, effort: "low", os: "android"))
        XCTAssertThrowsError(try Models.setSpecialist("apple_engineering", provider: nil, model: nil, effort: "low", app: "nope"))
    }

    func testModelAloneSelectsItsProviderAndUnknownValuesAreRefused() throws {
        try Models.setWork(w, provider: nil, model: "gpt-5.6-sol", effort: nil)
        let r = try route()
        XCTAssertEqual([r["provider"].s, r["model"].s], ["codex", "gpt-5.6-sol"])
        XCTAssertFalse(r["effort_chosen"].truthy)
        XCTAssertThrowsError(try Models.setWork(w, provider: "gemini", model: nil, effort: nil))
        XCTAssertThrowsError(try Models.setWork(w, provider: nil, model: "mystery-1", effort: nil))
        XCTAssertThrowsError(try Models.setWork(w, provider: "codex", model: nil, effort: "max"))
        XCTAssertThrowsError(try Models.setSpecialist("nobody", provider: "claude", model: nil, effort: nil))
        try Models.add("claude", "mystery-1")
        try Models.setWork(w, provider: nil, model: "mystery-1", effort: nil)
        XCTAssertEqual(try route()["model"].s, "mystery-1")
    }

    // "OK: cheap tier updated" for a model without its provider, for a tier that does not exist and for a model nobody has.
    func testATierTakesOnlyAModelThatItsProviderLists() throws {
        let m = OwnerMCP(), before = Config.get("providers.claude.models"), effort = Config.get("effort")
        let wrong: [JSON] = [["tier": "cheap", "model": "opus"], ["tier": "cheap", "provider": "claude"], ["tier": "cheap"], ["tier": "nosuch", "effort": "low"],
                             ["tier": "cheap", "provider": "claude", "model": "nosuch-model"], ["tier": "cheap", "provider": "claude", "model": "opus", "effort": "huge"]]
        for args in wrong { XCTAssertTrue(m.call("set_tier", args).hasPrefix("FAIL"), args.dump()) }
        XCTAssertTrue(CLI.main(["models", "tier", "claude", "cheap", "nosuch-model"]).out.hasPrefix("FAIL: claude does not list model nosuch-model"))
        XCTAssertEqual([Config.get("providers.claude.models"), Config.get("effort")], [before, effort])
        XCTAssertEqual(m.call("set_tier", ["tier": "cheap", "provider": "claude", "model": "opus", "effort": "high"]), "OK: cheap tier: claude uses opus, effort high")
        XCTAssertEqual([Config.get("providers.claude.models.cheap").s, Config.get("effort.cheap").s], ["opus", "high"])
    }

    func testProviderOnboardingAndRemovalAreLocalAndReversible() throws {
        try Models.removeProvider("claude")
        XCTAssertEqual(Providers.names(), ["codex"])
        XCTAssertThrowsError(try Models.removeProvider("codex"))                  // never leave the studio without a provider
        Config.binOverride = { $0 == "claude" ? "/Applications/Claude.app/Contents/MacOS/claude" : "" }
        let oldAuth = Providers.authChecker
        Providers.authChecker = { _, _ in ["authenticated": true, "message": "Signed in."] }
        defer { Config.binOverride = nil; Providers.authChecker = oldAuth }
        let status = try Models.onboard("claude")
        XCTAssertTrue(status["available"].truthy)
        XCTAssertEqual(status["auth"].s, "desktop-or-cli-session")
        XCTAssertEqual(Providers.names(), ["claude", "codex"])
        XCTAssertThrowsError(try Models.onboard("unknown"))
        XCTAssertNotNil(try DB.one("SELECT 1 FROM audit WHERE event='provider.onboarded'"))
    }

    func testProviderSignOutClearsTheOwnedCLISessionAndDisablesStudioUse() throws {
        Config.binOverride = { $0 == "claude" ? "/bin/claude" : "" }
        let oldLogout = Providers.logoutRunner
        defer { Config.binOverride = nil; Providers.logoutRunner = oldLogout }
        var command: [String] = []
        Providers.logoutRunner = { command = $0; return ShResult(code: 0, out: "", err: "") }

        try Models.signOutProvider("claude")

        XCTAssertEqual(command, ["/bin/claude", "auth", "logout"])
        XCTAssertFalse(Providers.names().contains("claude"))
        XCTAssertNotNil(try DB.one("SELECT 1 FROM audit WHERE event='provider.signed_out'"))
    }

    func testProviderDeletionForgetsBuiltinsAndCustomProviders() throws {
        try Models.deleteProviderAndDisconnect("claude", studio: "/bin/studio", home: tmp)
        XCTAssertFalse(Providers.allNames().contains("claude"))
        XCTAssertTrue(Config.get("providers.claude.deleted").truthy)
        let oldAuth = Providers.authChecker
        Providers.authChecker = { _, _ in ["authenticated": true, "message": "Signed in."] }
        Config.binOverride = { _ in "/bin/echo" }
        defer { Config.binOverride = nil; Providers.authChecker = oldAuth }
        _ = try Models.onboard("claude")
        XCTAssertTrue(Providers.allNames().contains("claude"))
        _ = try Models.addProvider("temporary", adapter: "codex", bin: "/bin/echo", models: ["a", "b", "c"])
        try Models.deleteProviderAndDisconnect("temporary", studio: "/bin/studio", home: tmp)
        XCTAssertFalse(Providers.allNames().contains("temporary"))
        XCTAssertTrue(Config.get("providers.temporary").isNull)
    }

    func testProviderOnboardingRefusesAnInstalledButLoggedOutCLI() throws {
        try Models.removeProvider("claude")
        Config.binOverride = { $0 == "claude" ? "/bin/claude" : "" }
        let oldAuth = Providers.authChecker
        Providers.authChecker = { _, _ in ["authenticated": false, "message": "Claude is not signed in."] }
        defer { Config.binOverride = nil; Providers.authChecker = oldAuth }

        let status = Providers.localStatus("claude")
        XCTAssertTrue(status["available"].truthy)
        XCTAssertFalse(Providers.authenticationStatus("claude")["authenticated"].truthy)
        XCTAssertThrowsError(try Models.onboardAndConnect("claude"))
        XCTAssertFalse(Providers.names().contains("claude"))
        XCTAssertNil(try DB.one("SELECT 1 FROM audit WHERE event='provider.onboarded' AND json_extract(data, '$.provider')='claude'"))
    }

    func testClaudeAuthCheckReportsLoggedOutCLIAsUnauthenticated() throws {
        let dir = Files.join(tmp, "fakeclaude")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let bin = dir + "/claude"
        try "#!/bin/sh\necho '{\"loggedIn\": false}'\n".write(toFile: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let r = Providers.authChecker("claude", bin)
        XCTAssertFalse(r["authenticated"].truthy)
        XCTAssertTrue(r["message"].s.contains("claude auth login"))
    }

    func testCustomProviderUsesCompatibleLocalAdapter() throws {
        let oldAuth = Providers.authChecker
        Providers.authChecker = { _, _ in ["authenticated": true, "message": "Signed in."] }
        defer { Providers.authChecker = oldAuth }
        let st = try Models.addProvider("work-codex", adapter: "codex", bin: "/bin/echo",
                                        models: ["small", "normal", "large"])
        XCTAssertTrue(st["available"].truthy)
        XCTAssertTrue(Providers.names().contains("work-codex"))
        XCTAssertEqual(Models.known("work-codex"), ["small", "normal", "large"])
        XCTAssertEqual(try Providers.get("work-codex").name, "work-codex")
        try Models.removeProvider("work-codex")
        XCTAssertFalse(Providers.names().contains("work-codex"))
        XCTAssertThrowsError(try Models.addProvider("Bad Name", adapter: "codex", bin: "/bin/echo", models: ["a", "b", "c"]))
        XCTAssertThrowsError(try Models.addProvider("other", adapter: "unknown", bin: "/bin/echo", models: ["a", "b", "c"]))
    }

    func testCustomProviderRefusesLoggedOutClaudeBeforeEnabling() throws {
        let oldAuth = Providers.authChecker
        Providers.authChecker = { adapter, _ in
            ["authenticated": J(adapter != "claude"), "message": "Claude is not signed in. Complete `claude auth login` first."]
        }
        defer { Providers.authChecker = oldAuth }

        XCTAssertThrowsError(try Models.addProvider("work-claude", adapter: "claude", bin: "/bin/echo",
                                                   models: ["small", "normal", "large"]))
        XCTAssertFalse(Providers.names().contains("work-claude"))
        XCTAssertTrue(Config.get("providers.work-claude").isNull)
    }

    func testLoggedOutClaudeIsRejectedByMCPAndCLIEntryPoints() throws {
        let oldAuth = Providers.authChecker
        Providers.authChecker = { _, _ in
            ["authenticated": false, "message": "Claude is not signed in. Complete `claude auth login` first."]
        }
        defer { Providers.authChecker = oldAuth }

        let mcp = OwnerMCP().call("add_provider", ["provider": "mcp-claude", "adapter": "claude",
                                                    "executable": "/bin/echo", "cheap_model": "a",
                                                    "standard_model": "b", "deep_model": "c"])
        XCTAssertTrue(mcp.hasPrefix("FAIL")); XCTAssertTrue(mcp.contains("claude auth login"))
        XCTAssertFalse(Providers.names().contains("mcp-claude"))

        let cli = CLI.main(["models", "add-provider", "cli-claude", "claude", "/bin/echo", "a", "b", "c"])
        XCTAssertEqual(cli.code, 1); XCTAssertTrue(cli.out.contains("claude auth login"))
        XCTAssertFalse(Providers.names().contains("cli-claude"))
    }

    func testGeminiOnboardingAndMCPArguments() throws {
        Config.binOverride = { $0 == "gemini" ? "/bin/gemini" : "/bin/\($0)" }
        defer { Config.binOverride = nil }
        _ = try Models.onboard("gemini")
        XCTAssertTrue(Providers.names().contains("gemini"))
        // Its command cannot say whether it is signed in. The window showed "Signed in and ready" for one that refused everything.
        XCTAssertEqual(Providers.authenticationStatus("gemini")["checked"], false)
        let old = Providers.streamer
        defer { Providers.streamer = old }
        var command: [String] = []
        Providers.streamer = { args, _, _, _, _, line in
            command = args
            try line("{\"type\":\"init\",\"session_id\":\"g1\"}")
            try line("{\"type\":\"message\",\"role\":\"assistant\",\"content\":\"hello\"}")
            try line("{\"type\":\"result\",\"stats\":{\"input_tokens\":3,\"output_tokens\":2}}")
            return (0, "", "")
        }
        var spec = RunSpec(prompt: "p", cwd: tmp)
        spec.mcpRole = "engineer"; spec.project = "demo"
        let result = try Gemini().run(spec, onSession: nil)
        XCTAssertTrue(result.ok); XCTAssertEqual(result.text, "hello")
        XCTAssertEqual(command.first, "/usr/bin/env")
        XCTAssertTrue(command.contains("--output-format")); XCTAssertTrue(command.contains("stream-json"))
        let settingsArg = command[1]
        XCTAssertTrue(settingsArg.hasPrefix("GEMINI_CLI_SYSTEM_SETTINGS_PATH="))
    }

    func testBuiltinsOnboardAndDisconnectTheirMCPClients() throws {
        Config.binOverride = { "/bin/\($0)" }
        let oldAuth = Providers.authChecker
        Providers.authChecker = { _, _ in ["authenticated": true, "message": "Signed in."] }
        defer { Config.binOverride = nil; Providers.authChecker = oldAuth }
        let home = Files.join(tmp, "client-home")
        try Files.mkdir(home)
        _ = try Models.onboardAndConnect("claude", studio: "/bin/studio", home: home)
        XCTAssertTrue(Connections.isActive("claude-desktop", home: home))
        XCTAssertTrue(Connections.isActive("claude-code", home: home))
        _ = try Models.onboardAndConnect("codex", studio: "/bin/studio", home: home)
        XCTAssertTrue(Connections.isActive("codex", home: home))
        _ = try Models.onboardAndConnect("gemini", studio: "/bin/studio", home: home)
        XCTAssertTrue(Connections.isActive("gemini", home: home))
        try Models.removeProviderAndDisconnect("gemini", studio: "/bin/studio", home: home)
        XCTAssertFalse(Connections.isActive("gemini", home: home))
        XCTAssertTrue(Providers.names().contains("claude"))
    }

    func testUnconfinedProviderNeverWorksOnStudioOwnCode() throws {
        try Config.set("providers.gemini", ["enabled": true, "sim": true, "adapter": "gemini", "pool": "gemini"])
        XCTAssertFalse(Providers.confined("gemini")); XCTAssertTrue(Providers.confined("claude")); XCTAssertTrue(Providers.confined("codex"))
        let repo = Files.join(tmp, "selfrepo")
        try Files.mkdir(Files.join(repo, "studio", "app"))
        try Files.write(Files.join(repo, "studio", "app", "Package.swift"), "")
        XCTAssertFalse(try Experts.route(w, "build", "build").1["skipped"].strings.contains { $0.contains("sandbox") })
        try DB.x("UPDATE projects SET repo=? WHERE slug=(SELECT project FROM work WHERE id=?)", repo, w)
        let (r, extra) = try Experts.route(w, "build", "build")
        XCTAssertNotEqual(r?["provider"].s, "gemini")
        XCTAssertTrue(extra["skipped"].strings.contains("gemini: runs without a sandbox, not allowed on the studio's own code"), extra["skipped"].dump())
    }

    func testChosenProviderThrottledWaitsWhenFailoverOff() throws {
        try Config.set("failover.enabled", false)
        try Models.setWork(w, provider: "claude", model: nil, effort: nil)
        try Quota.markThrottled("claude", now() + 600, "test")
        let (r, extra) = try Experts.route(w, "build", "build")
        XCTAssertNil(r)
        XCTAssertTrue(extra["skipped"].strings.contains("codex: claude chosen for this work item"), extra["skipped"].dump())
    }

    func testChosenProviderThrottledFailsOverAtSameTier() throws {
        try Models.setWork(w, provider: "claude", model: "opus", effort: nil)
        try Quota.markThrottled("claude", now() + 600, "test")
        let r = try XCTUnwrap(Experts.route(w, "build", "build", tier: "deep").0)
        XCTAssertEqual(r["provider"].s, "codex")
        XCTAssertEqual(r["model"].s, Config.get("providers.codex.models.deep").s)   // claude's model never crosses over
        XCTAssertTrue(r["reason"].s.contains("failover from claude"), r["reason"].s)
    }

    func testChoiceReachesBothCommandLines() throws {
        oldStream = Providers.streamer
        Config.binOverride = { "/bin/\($0)" }
        let oldRpc = Quota.rpc
        Quota.rpc = { calls, _ in calls.map { _ in nil } }
        defer {
            Providers.streamer = oldStream
            Quota.rpc = oldRpc
            Config.binOverride = nil
        }
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.tier = "cheap"
        spec.model = "fable"
        spec.effort = "max"
        fs = FakeStream([])
        fs.install()
        _ = try Claude().run(spec, onSession: nil)
        XCTAssertEqual(fs.after("--model"), "fable")
        XCTAssertEqual(fs.after("--effort"), "max")                                // sent even on the cheap tier when chosen
        spec.model = "gpt-5.6-sol"
        spec.effort = "xhigh"
        _ = try Codex().run(spec, onSession: nil)
        XCTAssertEqual(fs.after("-m"), "gpt-5.6-sol")
        XCTAssertTrue(fs.args.contains("model_reasoning_effort=\"xhigh\""))
    }

    func testAddedServersReachAgentsAndAddedClientsGetConfigs() throws {
        oldStream = Providers.streamer
        Config.binOverride = { "/bin/\($0)" }
        let oldRpc = Quota.rpc
        Quota.rpc = { calls, _ in calls.map { _ in nil } }
        defer { Providers.streamer = oldStream; Quota.rpc = oldRpc; Config.binOverride = nil }
        XCTAssertTrue(Connections.addServer(name: "My Docs", target: "npx -y docs-mcp --fast").hasPrefix("OK"))
        XCTAssertTrue(Connections.addServer(name: "web", target: "https://example.com/mcp").hasPrefix("OK"))
        XCTAssertTrue(Connections.addServer(name: "studio", target: "x").hasPrefix("FAIL"))
        var spec = RunSpec(prompt: "p", cwd: "/tmp")
        spec.mcpRole = "developer"
        fs = FakeStream([])
        fs.install()
        _ = try Claude().run(spec, onSession: nil)
        let cfg = JSON.parse(fs.after("--mcp-config") ?? "")?["mcpServers"] ?? [:]
        XCTAssertEqual(cfg["my-docs"]["args"].strings, ["-y", "docs-mcp", "--fast"])
        XCTAssertEqual(cfg["web"]["url"].s, "https://example.com/mcp")
        XCTAssertTrue(fs.after("--allowedTools")?.contains("mcp__my-docs") == true)
        _ = try Codex().run(spec, onSession: nil)
        XCTAssertTrue(fs.args.contains("mcp_servers.web.url=\"https://example.com/mcp\""), fs.args.joined(separator: " "))
        let home = Files.join(tmp, "conn")
        XCTAssertTrue(Connections.addClient(preset: "cursor", studio: "s", home: home).hasPrefix("OK"))
        XCTAssertEqual(JSON.parse(Files.read(home + "/.cursor/mcp.json")!)?["mcpServers"]["game-studio"]["command"].s, "s")
        let links = OwnerMCP.links(home: home, remote: ["running": false, "clients": []], github: "off").arr
        XCTAssertEqual(links.dropLast().suffix(3).map { $0["name"].s }, ["My Docs", "web", "Cursor"])
        XCTAssertTrue(Connections.setActive("web", false).hasPrefix("OK"))           // deactivated servers stay listed but agents skip them
        XCTAssertEqual(Connections.servers().map { $0["id"].s }, ["my-docs"])
        XCTAssertTrue(Connections.update("my-docs", ["target": "https://docs.example/mcp"]).hasPrefix("OK"))
        XCTAssertEqual(Connections.get("my-docs")?["url"].s, "https://docs.example/mcp")
        XCTAssertTrue(Connections.update("cursor", ["path": "~/.cursor2/mcp.json"], studio: "s", home: home).hasPrefix("OK"))   // entry moves
        XCTAssertNil(JSON.parse(Files.read(home + "/.cursor/mcp.json")!)?["mcpServers"].obj["game-studio"])
        XCTAssertNotNil(JSON.parse(Files.read(home + "/.cursor2/mcp.json")!)?["mcpServers"].obj["game-studio"])
        XCTAssertTrue(Connections.delete("cursor", studio: "s", home: home).hasPrefix("OK"))
        XCTAssertNil(JSON.parse(Files.read(home + "/.cursor2/mcp.json")!)?["mcpServers"].obj["game-studio"])
        XCTAssertNil(Connections.get("cursor"))
    }

    func testDispatchPassesChoiceAndCliSetsIt() throws {
        let repo = try gitRepo()
        try DB.x("UPDATE projects SET workdir=? WHERE slug='demo'", repo)
        XCTAssertEqual(CLI.main(["models", "work", String(w), "--provider", "codex", "--effort", "high"]).code, 0)
        XCTAssertEqual(try DB.work(w)?["payload"], ["provider": "codex", "effort": "high"])
        let (_, r) = try Experts.dispatch(w, "plan", "plan", "Plan", "do it", Base.R, write: ["docs/**"])
        XCTAssertEqual([r["provider"].s, r["effort"].s], ["codex", "high"])
        XCTAssertEqual(JSON.parse(try DB.one("SELECT data FROM audit WHERE event='agent.start'")!["data"].str)?["effort"].s, "high")
        XCTAssertEqual(CLI.main(["models", "tier", "claude", "deep", "fable"]).code, 0)
        XCTAssertEqual(Config.get("providers.claude.models.deep").s, "fable")
        XCTAssertEqual(CLI.main(["models", "effort", "deep", "max"]).code, 0)
        XCTAssertEqual(CLI.main(["models", "effort", "deep", "ludicrous"]).code, 1)
        XCTAssertEqual(CLI.main(["models", "specialist", "qa_debug", "--provider", "codex", "--model", "gpt-5.6-sol"]).code, 0)
        let out = CLI.main(["models"]).out
        XCTAssertTrue(out.contains("qa_debug: tier standard; chosen: provider=codex model=gpt-5.6-sol"), out)
        XCTAssertEqual(CLI.main(["models", "specialist", "qa_debug", "--clear"]).code, 0)
        XCTAssertTrue(Config.get("routing.specialists").obj.isEmpty)
        let e = CLI.main(["enqueue", "demo", "fix", "x", "--model", "opus", "--effort", "max"])
        XCTAssertEqual(e.code, 0, e.out)
        XCTAssertEqual(CLI.main(["enqueue", "demo", "fix", "x", "--provider", "codex", "--effort", "max"]).code, 1)
    }
}

final class SoakTests: GitEnvBase {
    func testShortSoakKeepsInvariants() throws {
        // 41 rounds of seed 7 reach every fault kind; a round bound (not a time box) keeps the run and its coverage the same under load.
        let r = try Soak.run(seconds: 600, projects: 3, seed: 7, maxRounds: 41)
        XCTAssertTrue(r["ok"].truthy, r.dump())
        XCTAssertGreaterThan(r["work"]["done"].int, 3, r.dump())
        XCTAssertGreaterThanOrEqual(r["restarts"].int, 1, r.dump())
    }

    func testRefusesRealHome() {
        Config.userStudioHome = Config.gsHome()                                  // as if GAME_STUDIO_HOME were the owner's own home
        XCTAssertThrowsError(try Soak.run(seconds: 0))
    }
}

final class CLICommandsContractTests: ContractBase {
    func testCLICommands() {
        let names = CLI.commands.map(\.name)
        XCTAssertEqual(names.count, Set(names).count, "of two commands with one name only the first can be reached")
        assertGolden("cli.commands", .array(CLI.commands.map {
            ["name": J($0.name), "usage": J($0.usage), "help": J($0.help), "pos": [.int($0.pos.lowerBound), .int($0.pos.upperBound)]]
        }))
    }
}
