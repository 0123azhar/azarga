// Characterization (FRAMEWORK.md step 00) of the MCP tool layer before it moves to SwilChainCore (Tool, bounds, schema, fmt,
// audited) and SwilChainMCP (handle/serve): golden JSON-RPC transcripts for a role server and the owner server, including the
// audit rows each call leaves, plus the schema, sentinel and bounds rules the transcripts rely on.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainStore

final class GuardMCPTests: Base {
    typealias Param = MCPServer.Param

    override func setUpWithError() throws {
        try super.setUpWithError()
        let p = try Projects.new("Demo", parent: tmp, scaffold: false)
        try Files.write(Files.join(p["workdir"].s, "App", "a.swift"), "let a = 1\nlet b = 2\n")
    }

    func rpc(_ id: JSON, _ method: String, _ params: JSON? = nil) -> JSON {
        var m: JSON = ["jsonrpc": "2.0", "id": id, "method": J(method)]
        if let p = params { m["params"] = p }
        return m
    }
    func call(_ id: Int, _ tool: String, _ args: JSON?) -> JSON {
        rpc(.int(id), "tools/call", args.map { ["name": J(tool), "arguments": $0] } ?? ["name": J(tool)])
    }
    /// Every `mcp.call` audit row, without its time and hash chain.
    func auditRows() throws -> JSON {
        .array(try DB.q("SELECT actor, event, project, work_id, ref, data FROM audit WHERE event='mcp.call' ORDER BY seq").map {
            var r = $0; r["data"] = JSON.parse(r["data"].s) ?? r["data"]; return r
        })
    }

    func testRoleServerTranscriptAndAudit() throws {
        let srv = try MCPServer(role: "engineer", project: "demo", actor: "agent:engineer@claude")
        let huge = String(repeating: "x", count: MCPServer.maxText + 1)
        let msgs: [JSON] = [
            rpc(1, "initialize", ["protocolVersion": "2025-03-26", "clientInfo": ["name": "golden"]]),
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            rpc("p", "ping"),
            call(3, "file_read", ["path": "App/a.swift"]),
            call(4, "file_read", ["path": "App/a.swift", "offset": .int(Int.min), "limit": .int(Int.max)]),   // clamped, not refused
            call(5, "file_read", [:]),
            call(6, "file_read", nil),
            call(7, "rag_search", ["query": J(huge)]),
            call(8, "nope", [:]),
            rpc(9, "resources/list"),
        ]
        let replies = msgs.map { srv.handle($0) ?? .null }
        XCTAssertEqual(replies[1], .null)                                          // notifications get no answer
        XCTAssertEqual(replies[3]["result"]["isError"], false)
        XCTAssertEqual(replies[5]["result"]["content"][0]["text"].s, "FAIL: file_read: missing argument 'path'")
        XCTAssertEqual(replies[5]["result"]["isError"], true)
        XCTAssertEqual(replies[8]["error"], ["code": -32602, "message": "unknown tool nope"])
        XCTAssertEqual(replies[9]["error"], ["code": -32601, "message": "method not found: resources/list"])
        let audit = try auditRows()
        XCTAssertEqual(audit.arr.count, 5)                                         // unknown tools never reach `call`
        XCTAssertTrue(audit[4]["data"]["args"]["query"].s.hasSuffix("…[truncated: \(MCPServer.maxText + 1) bytes]"))
        assertGolden("mcp.wire.engineer", Golden.scrub(["replies": .array(replies), "audit": audit], tmp: tmp))
    }

    func testOwnerServerTranscriptAndAudit() throws {
        let owner = OwnerMCP(actor: "chat")
        let msgs: [JSON] = [
            rpc(1, "initialize", [:]),
            rpc(2, "ping"),
            call(3, "studio_guide", ["topic": J(String(repeating: "y", count: MCPServer.maxText + 1))]),
            call(4, "set_quota_reserve", [:]),
            call(5, "nope", nil),
            rpc(6, "tools/unknown"),
            ["jsonrpc": "2.0", "method": "notifications/cancelled"],
        ]
        let replies = msgs.map { owner.handle($0) ?? .null }
        XCTAssertEqual(replies[0]["result"]["protocolVersion"].s, "2025-06-18")      // default when the client sends none
        XCTAssertEqual(replies[4]["error"]["code"].int, -32602)
        XCTAssertEqual(replies[5]["error"]["code"].int, -32601)
        XCTAssertEqual(replies[6], .null)
        assertGolden("mcp.wire.owner", Golden.scrub(["replies": .array(replies), "audit": try auditRows()], tmp: tmp))
    }

    func testSchemaCarriesTypesOnlyAndRawSchemasPassThrough() {
        let t = MCPServer.Tool(name: "t", desc: "d", params: [Param(name: "s", type: "string", maxLength: 10), Param(name: "n", type: "integer", required: false, range: 0...5),
                                                              Param(name: "x", type: "number", required: false), Param(name: "b", type: "boolean", required: false),
                                                              Param(name: "a", type: "array")]) { _ in "OK: t" }
        XCTAssertEqual(MCPServer.schema(t), ["type": "object", "required": ["s", "a"],
                                             "properties": ["s": ["type": "string"], "n": ["type": "integer"], "x": ["type": "number"], "b": ["type": "boolean"],
                                                            "a": ["type": "array", "items": ["type": "string"]]]])
        let raw: JSON = ["type": "object", "properties": ["q": ["type": "string", "minLength": 1]], "required": ["q"]]
        XCTAssertEqual(MCPServer.schema(MCPServer.Tool(name: "r", desc: "", params: [], schema: raw) { _ in "" }), raw)
        XCTAssertEqual(MCPServer.annotations("rag_search"), ["readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false])
        XCTAssertEqual(MCPServer.annotations("repo_delete"), ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false, "openWorldHint": false])
        XCTAssertEqual(MCPServer.annotations("web_fetch"), ["readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": true])
    }

    func testBoundsClampRefuseAndLeaveTheRestAlone() throws {
        let t = MCPServer.Tool(name: "t", desc: "", params: [Param(name: "s", type: "string", maxLength: 3), Param(name: "n", type: "integer", range: 0...5),
                                                             Param(name: "x", type: "number"), Param(name: "free", type: "integer")]) { _ in "" }
        XCTAssertEqual(try MCPServer.bounded(t, ["s": "abc", "n": -9, "x": 1.5, "free": .int(Int.min), "other": 99]),
                       ["s": "abc", "n": 0, "x": 1.5, "free": .int(Int.min), "other": 99])              // no range: as given; unknown keys kept
        XCTAssertEqual(try MCPServer.bounded(t, ["n": 99])["n"], 5)
        XCTAssertEqual(try MCPServer.bounded(t, ["n": "7"])["n"], "7")                                // not a number: left for the tool
        XCTAssertThrowsError(try MCPServer.bounded(t, ["s": "abcd"])) { XCTAssertEqual("\($0)", "s is 4 characters; at most 3") }
        XCTAssertThrowsError(try MCPServer.bounded(t, ["x": .double(.nan)])) { XCTAssertEqual("\($0)", "x must be a finite number") }
        XCTAssertEqual(MCPServer.anyInt, Int.min...Int.max)
        XCTAssertEqual(MCPServer.offset, 0...1_000_000_000)
        XCTAssertEqual(MCPServer.coord, -1_000_000...1_000_000)
        XCTAssertEqual(MCPServer.maxText, 1_000_000)
    }

    func testSentinelOutputIsCappedAndAuditArgsAreRedactedAndCut() {
        XCTAssertEqual(MCPServer.fmt(true, "done"), "OK: done")
        XCTAssertEqual(MCPServer.fmt(false, "bad", "why"), "FAIL: bad\nwhy")
        XCTAssertEqual(MCPServer.fmt(true, "obj", ["a": 1]), "OK: obj\n{\n \"a\": 1\n}")
        let many = MCPServer.fmt(true, "many", J((1...30).map(String.init).joined(separator: "\n"))).lines
        XCTAssertEqual(many.count, 1 + CLI.maxLines + 1)
        XCTAssertEqual(many.last, "... 10 more lines")
        let cut = MCPServer.audited(["big": J(String(repeating: "é", count: 3000)), "n": 5, "token": "sk-abcdefghijklmnopqrstuvwx"])
        XCTAssertEqual(cut["n"], 5)
        XCTAssertTrue(cut["big"].s.hasSuffix("…[truncated: 6000 bytes]"))
        XCTAssertLessThanOrEqual(cut["big"].s.utf8.count, MCPServer.auditCap + 30)
        XCTAssertFalse(cut["token"].s.contains("abcdefghij"))
    }
}

final class MCPWireContractTests: ContractBase {
    func testMCPInitializeAndToolsListPerRoleAndOwner() throws {
        _ = try Projects.new("Demo", parent: tmp, scaffold: false)
        let initialize: JSON = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]]
        let list: JSON = ["jsonrpc": "2.0", "id": 2, "method": "tools/list"]
        for role in MCPServer.roles.keys.sorted() {
            let srv = try MCPServer(role: role, project: "demo")
            assertGolden("mcp.\(role)", Golden.scrub([srv.handle(initialize) ?? .null, srv.handle(list) ?? .null], tmp: tmp))
        }
        let owner = OwnerMCP()
        assertGolden("mcp.owner", Golden.scrub([owner.handle(initialize) ?? .null, owner.handle(list) ?? .null], tmp: tmp))
    }
}
