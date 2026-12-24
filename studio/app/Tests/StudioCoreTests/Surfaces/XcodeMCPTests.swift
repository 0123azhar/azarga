// Xcode MCP tools inside studio servers, against a fake bridge: per-role subsets, workspace injection, path and bundle pinning.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class XcodeMCPTests: Base {
    var calls: [JSON] = []
    var approved = true
    var root = ""

    override func setUpWithError() throws {
        try super.setUpWithError()
        let p = try Projects.new("Demo", parent: tmp, scaffold: false)
        root = p["workdir"].s
        try Files.mkdir(Files.join(root, "Demo.xcodeproj"))
        try DB.x("UPDATE projects SET bundle_id='com.example.demo' WHERE slug='demo'")
        let names = ["DocumentationSearch", "BuildProject", "XcodeWrite", "RenderPreview", "GetTopCrashIssues", "AddEntitlement", "XcodeOpenWorkspace"]
        XcodeBridge.transport = { [unowned self] m in
            calls.append(m)
            switch m["method"].s {
            case "tools/list":
                return ["result": ["tools": .array(names.map { n in
                    ["name": J(n), "description": J("does \(n)"),
                     "inputSchema": ["type": "object", "properties": ["workspaceIdentifier": ["type": "string"], "sourceFilePath": ["type": "string"],
                                                                      "bundle_id": ["type": "string"], "query": ["type": "string"]],
                                     "required": n == "DocumentationSearch" ? ["query"] : ["workspaceIdentifier"]]]
                })]]
            default:
                let name = m["params"]["name"].s
                if name == "XcodeOpenWorkspace" {
                    return approved ? ["result": ["content": [["type": "text", "text": #"{"workspaceIdentifier":"ws-42"}"#]]]]
                        : ["result": ["content": [["type": "text", "text": "Xcode is waiting for the user to approve this request"]], "isError": true]]
                }
                return ["result": ["content": [["type": "text", "text": J("ran \(name)")]]]]
            }
        }
        XcodeBridge.shared.reset()
    }

    func testRolesGetCuratedSubsetsAndNoEditTools() throws {
        let eng = try MCPServer(role: "engineer", project: "demo").toolNames
        XCTAssertTrue(eng.contains("xcode_BuildProject") && eng.contains("xcode_RenderPreview") && eng.contains("xcode_DocumentationSearch"))
        XCTAssertFalse(eng.contains { ["xcode_XcodeWrite", "xcode_AddEntitlement", "xcode_XcodeOpenWorkspace"].contains($0) })
        XCTAssertEqual(try MCPServer(role: "research", project: "demo").toolNames.filter { $0.hasPrefix("xcode_") }, ["xcode_DocumentationSearch"])
        XCTAssertTrue(try MCPServer(role: "release", project: "demo").toolNames.contains("xcode_GetTopCrashIssues"))
        let owner = OwnerMCP().toolNames.filter { $0.hasPrefix("xcode_") }
        XCTAssertEqual(Set(owner), ["xcode_DocumentationSearch", "xcode_GetTopCrashIssues"])
    }

    func testWorkspaceInjectedPathsCheckedBundlePinned() throws {
        let m = try MCPServer(role: "qa", project: "demo")
        let listed = m.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])!["result"]["tools"].arr
        let build = try XCTUnwrap(listed.first { $0["name"].s == "xcode_BuildProject" })
        XCTAssertNil(build["inputSchema"]["properties"].obj["workspaceIdentifier"])                  // the studio supplies it
        XCTAssertTrue(m.call("xcode_BuildProject").hasPrefix("OK: xcode BuildProject"))
        XCTAssertEqual(calls.last?["params"]["arguments"]["workspaceIdentifier"].s, "ws-42")
        XCTAssertTrue(calls.contains { $0["params"]["arguments"]["path"].s == Files.join(root, "Demo.xcodeproj") })
        _ = m.call("xcode_BuildProject")
        XCTAssertEqual(calls.filter { $0["params"]["name"].s == "XcodeOpenWorkspace" }.count, 1)    // cached
        XCTAssertTrue(m.call("xcode_RenderPreview", ["sourceFilePath": "/etc/passwd"]).contains("inside the app's folder"))
        XCTAssertTrue(m.call("xcode_RenderPreview", ["sourceFilePath": "App/../../x.swift"]).contains("'..'"))
        XCTAssertTrue(m.call("xcode_RenderPreview", ["sourceFilePath": J(Files.join(root, "App/V.swift"))]).hasPrefix("OK"))
        _ = m.call("xcode_GetTopCrashIssues", ["bundle_id": "com.other.app"])
        XCTAssertEqual(calls.last?["params"]["arguments"]["bundle_id"].s, "com.example.demo")
        XCTAssertTrue(m.call("xcode_DocumentationSearch").contains("missing argument 'query'"))
    }

    func testOwnerPicksAppAndApprovalIsExplained() throws {
        approved = false
        let o = OwnerMCP()
        XCTAssertTrue(o.call("xcode_GetTopCrashIssues", [:]).contains("missing argument 'app'"))
        let out = o.call("xcode_GetTopCrashIssues", ["app": "demo"])
        XCTAssertTrue(out.hasPrefix("FAIL") && out.contains("menu bar"), out)
        XCTAssertTrue(o.call("xcode_DocumentationSearch", ["query": "SwiftData"]).hasPrefix("OK"))
        XCTAssertEqual(XcodeBridge.workspaceId("Opened workspace. Workspace identifier: ABC-123"), "ABC-123")
    }

    /// Each agent that tried waited a minute for the same no, and was told to retry.
    func testAgentsAskAnUnapprovedXcodeOnce() throws {
        approved = false
        func opened() -> Int { calls.filter { $0["params"]["name"].s == "XcodeOpenWorkspace" }.count }
        let first = try MCPServer(role: "qa", project: "demo").call("xcode_BuildProject")
        XCTAssertTrue(first.hasPrefix("FAIL") && first.contains("apple_test") && !first.contains("retry"), first)
        XCTAssertTrue(try MCPServer(role: "engineer", project: "demo").call("xcode_BuildProject").contains("apple_test"))
        XCTAssertEqual(opened(), 1)
        approved = true                                          // the owner approves, and the owner's next call finds that out for all
        XCTAssertTrue(OwnerMCP().call("xcode_GetTopCrashIssues", ["app": "demo"]).hasPrefix("OK"))
        XcodeBridge.shared.reset()
        XCTAssertTrue(try MCPServer(role: "qa", project: "demo").call("xcode_BuildProject").hasPrefix("OK"))
        XCTAssertEqual(opened(), 3)
        try DB.kvSet("xcode_refused", .double(now()))            // another agent was refused before that; this one has the project open
        XCTAssertTrue(OwnerMCP().call("xcode_GetTopCrashIssues", ["app": "demo"]).hasPrefix("OK"))
        XCTAssertEqual(try DB.kvGet("xcode_refused").dbl, 0)
    }

    func testStudioSelfQARejectsNonMacPlatforms() throws {
        _ = try project("game-producer", kind: "tool", workdir: tmp)
        let result = try Apple.xcode("game-producer", nil, "ios-build")
        XCTAssertEqual(result["result"].s, "fail")
        XCTAssertEqual(result["summary"].s, "studio self-QA supports macos only")
    }
}
