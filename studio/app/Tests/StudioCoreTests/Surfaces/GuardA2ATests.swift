// Characterization (FRAMEWORK.md step 00) of the A2A JSON-RPC layer before it moves to SwilChainA2A: every error code and its v1/v0.3
// wire shape (golden), owner-tool tasks, the waiting cap, cancel, ListTasks paging and filters, store pruning, and agent turns with
// the contextId deciding whether the conversation continues. Requests go to `A2A.rpc` directly (RemoteTests covers the OAuth gate).
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainStore

final class GuardA2ATests: Base {
    var mcp: OwnerMCP!
    private var oldRunner = StudioAgent.runner

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = try project()
        mcp = OwnerMCP(actor: "remote")
        oldRunner = StudioAgent.runner
    }

    override func tearDownWithError() throws {
        StudioAgent.runner = oldRunner
        try super.tearDownWithError()
    }

    func post(_ body: Data, client: String = "c1", headers: [String: String] = [:]) -> JSON {
        let r = A2A.rpc(.init(method: "POST", path: "/a2a", query: [:], headers: headers, body: body), client: client, mcp: mcp)
        return ["status": .int(r.status), "body": JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? .null]
    }
    func rpc(_ method: String, _ params: JSON = [:], client: String = "c1", headers: [String: String] = [:]) -> JSON {
        post(Data((["jsonrpc": "2.0", "id": 7, "method": J(method), "params": params] as JSON).dump().utf8), client: client, headers: headers)["body"]
    }
    /// Task ids and timestamps are random or now: fixed markers for goldens.
    func scrub(_ v: JSON) -> JSON {
        JSON.parse(Golden.scrub(v, tmp: tmp).dump().replacingOccurrences(of: "\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z", with: "<ts>", options: .regularExpression)) ?? v
    }
    static func stored(_ id: String, _ state: String, ctx: String = "a", at: Double = now(), client: String = "c1", reply: String? = "done") -> JSON {
        var t: JSON = ["id": J(id), "context": J(ctx), "client": J(client), "state": J(state), "created": .double(at), "at": .double(at),
                       "user": ["id": J("m-\(id)"), "text": "hi", "data": .null]]
        if let r = reply { t["reply"] = J(r) }
        return t
    }
    func message(_ text: String, ctx: String? = nil, id: String = "m1") -> JSON {
        var m: JSON = ["messageId": J(id), "role": "ROLE_USER", "parts": [["text": J(text)]]]
        if let c = ctx { m["contextId"] = J(c) }
        return m
    }
    func testErrorCodesAndTheirWireShape() {
        let long = String(repeating: "z", count: A2A.maxText + 1)
        let errors: [JSON] = [
            post(Data("not json".utf8)), post(Data("[1]".utf8)),
            ["body": rpc("Nope")], ["body": rpc("GetExtendedAgentCard")], ["body": rpc("agent/getAuthenticatedExtendedCard")],
            ["body": rpc("SendStreamingMessage")], ["body": rpc("message/stream")], ["body": rpc("SubscribeToTask")], ["body": rpc("tasks/resubscribe")],
            ["body": rpc("CreateTaskPushNotificationConfig")], ["body": rpc("tasks/pushNotificationConfig/set")],
            ["body": rpc("GetTask", ["id": "missing"])], ["body": rpc("tasks/get", ["id": "missing"])], ["body": rpc("CancelTask", ["id": "missing"])],
            ["body": rpc("SendMessage", [:])], ["body": rpc("SendMessage", ["message": message(long)])],
            ["body": rpc("SendMessage", ["message": ["messageId": "m", "parts": [["url": "https://x/y.png"]]]])],
            ["body": rpc("message/send", ["message": ["messageId": "m", "parts": [["kind": "text", "text": "  "]]]])],
            ["body": rpc("SendMessage", ["message": ["messageId": "m", "taskId": "missing", "parts": [["text": "more"]]]])],
            ["body": rpc("GetTask", ["id": "missing"], headers: ["a2a-version": "2.0"])],
            ["body": rpc("tasks/get", ["id": "missing"], headers: ["a2a-version": "0.2"])],
            ["body": rpc("GetTask", ["id": "missing"], headers: ["a2a-version": "1.0.3"])],     // 1.0.x is 1.0
        ]
        XCTAssertEqual(errors[0]["status"].int, 400)
        XCTAssertEqual(errors[2]["body"]["error"], ["code": -32601, "message": "unknown method Nope"])
        XCTAssertEqual(errors[15]["body"]["error"]["message"].s, "message is longer than \(A2A.maxText) characters")
        XCTAssertEqual(errors.last?["body"]["error"]["code"].int, -32001)
        assertGolden("a2a.errors", .array(errors))
    }

    func testOwnerToolTaskWireInBothVersions() throws {
        let send = rpc("SendMessage", ["message": ["messageId": "m1", "role": "ROLE_USER", "contextId": "ctx-1",
                                                   "parts": [["data": ["tool": "set_reliability", "args": ["key": "research_parallel", "value": 2]]]]]])
        let t = send["result"]["task"]
        XCTAssertEqual(t["status"]["state"].s, "TASK_STATE_COMPLETED")
        XCTAssertEqual(Config.get("research_parallel").int, 2)
        let id = t["id"].s
        let failed = rpc("SendMessage", ["message": ["messageId": "m2", "contextId": "ctx-2", "parts": [["data": ["tool": "nope"]]]]])["result"]["task"]
        XCTAssertEqual(failed["status"]["state"].s, "TASK_STATE_FAILED")
        XCTAssertNil(failed["artifacts"].arr.first)
        let wire: JSON = ["send": send, "get_h1": rpc("GetTask", ["id": J(id), "historyLength": 1]), "get_h0": rpc("GetTask", ["id": J(id), "historyLength": 0]),
                          "get_v03": rpc("tasks/get", ["id": J(id)]), "failed": failed,
                          "send_v03": rpc("message/send", ["message": ["kind": "message", "messageId": "m3", "role": "user", "contextId": "ctx-3",
                                                                       "parts": [["kind": "data", "data": ["tool": "set_reliability", "args": ["key": "research_parallel", "value": 3]]]]]]),
                          "list": rpc("ListTasks", ["contextId": "ctx-1"]), "list_artifacts": rpc("ListTasks", ["contextId": "ctx-1", "includeArtifacts": true])]
        assertGolden("a2a.task.tool", scrub(wire))
        let audit = try XCTUnwrap(DB.one("SELECT actor, data FROM audit WHERE event='a2a.tool' ORDER BY seq LIMIT 1"))
        XCTAssertEqual(audit["actor"].s, "remote")
        XCTAssertEqual(JSON.parse(audit["data"].s), ["client": "c1", "tool": "set_reliability", "task": J(id)])
    }

    func testWaitingCapRejectsAndCancelRules() throws {
        A2A.mutate { s in for i in 0..<5 { s["tasks"]["w\(i)"] = Self.stored("w\(i)", "submitted", reply: nil) } }
        let r = rpc("SendMessage", ["message": message("hi"), "configuration": ["returnImmediately": true]])["result"]["task"]
        XCTAssertEqual(r["status"]["state"].s, "TASK_STATE_REJECTED")
        XCTAssertEqual(r["status"]["message"]["parts"][0]["text"].s, "The studio already has 5 messages waiting; send this again when they finish.")
        XCTAssertEqual(r["status"]["message"]["role"].s, "ROLE_AGENT")
        XCTAssertEqual(JSON.parse(try DB.one("SELECT data FROM audit WHERE event='a2a.message'")!["data"].s)?["queued"], false)
        let c = rpc("CancelTask", ["id": "w0"])["result"]
        XCTAssertEqual(c["status"]["state"].s, "TASK_STATE_CANCELED")
        XCTAssertEqual(c["history"].arr.count, 1)
        XCTAssertEqual(rpc("CancelTask", ["id": "w0"])["error"], ["code": -32002, "message": "task is already canceled",
                                                                 "data": [["@type": "type.googleapis.com/google.rpc.ErrorInfo", "reason": "TASK_NOT_CANCELABLE", "domain": "a2a-protocol.org"]]])
        A2A.mutate { $0["tasks"]["w1"]["state"] = "working" }
        XCTAssertEqual(rpc("tasks/cancel", ["id": "w1"])["error"], ["code": -32002, "message": "a running Studio agent turn cannot be stopped; poll GetTask"])
        XCTAssertEqual(rpc("CancelTask", ["id": "w2"], client: "c2")["error"]["code"].int, -32001)       // tasks belong to their client
        XCTAssertEqual(rpc("SendMessage", ["message": ["messageId": "m", "taskId": "w2", "parts": [["text": "more"]]]])["error"]["message"].s,
                       "that task is still running; poll GetTask")
        XCTAssertEqual(rpc("SendMessage", ["message": ["messageId": "m", "taskId": "w0", "parts": [["text": "more"]]]])["error"]["message"].s,
                       "that task is finished; send a new message (same contextId continues the conversation)")
    }

    func testListTasksPagesFiltersAndClamps() {
        let base = (now() - 1000).rounded(.down)
        let states = ["completed", "completed", "failed", "working", "completed"]
        A2A.mutate { s in
            for (i, st) in states.enumerated() { s["tasks"]["t\(i)"] = Self.stored("t\(i)", st, ctx: i == 3 ? "b" : "a", at: base + Double(i * 10), reply: st == "working" ? nil : "r\(i)") }
            s["tasks"]["x"] = Self.stored("x", "completed", client: "c2")
        }
        let all = rpc("ListTasks")["result"]
        XCTAssertEqual(all["tasks"].arr.map { $0["id"].s }, ["t4", "t3", "t2", "t1", "t0"])              // newest first
        XCTAssertEqual([all["nextPageToken"], all["pageSize"], all["totalSize"]], ["", 50, 5])
        XCTAssertNil(all["tasks"][0]["artifacts"].arr.first)                                             // only with includeArtifacts
        let p1 = rpc("ListTasks", ["pageSize": 2])["result"]
        XCTAssertEqual(p1["tasks"].arr.map { $0["id"].s }, ["t4", "t3"])
        XCTAssertEqual(p1["nextPageToken"].s, "2")
        let p3 = rpc("ListTasks", ["pageSize": 2, "pageToken": "4"])["result"]
        XCTAssertEqual(p3["tasks"].arr.map { $0["id"].s }, ["t0"])
        XCTAssertEqual(p3["nextPageToken"].s, "")
        XCTAssertEqual(rpc("ListTasks", ["status": "TASK_STATE_COMPLETED"])["result"]["totalSize"].int, 3)
        XCTAssertEqual(rpc("ListTasks", ["status": "TASK_STATE_UNSPECIFIED"])["result"]["totalSize"].int, 5)
        XCTAssertEqual(rpc("ListTasks", ["contextId": "b"])["result"]["tasks"].arr.map { $0["id"].s }, ["t3"])
        let after = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: base + 25))
        XCTAssertEqual(rpc("ListTasks", ["statusTimestampAfter": J(after)])["result"]["tasks"].arr.map { $0["id"].s }, ["t4", "t3"])
        XCTAssertEqual(rpc("ListTasks", ["pageSize": 0])["result"]["pageSize"].int, 1)
        XCTAssertEqual(rpc("ListTasks", ["pageSize": 500])["result"]["pageSize"].int, 100)
        XCTAssertEqual(rpc("ListTasks", ["historyLength": 0])["result"]["tasks"][0]["history"], .null)
        XCTAssertEqual(rpc("ListTasks", ["includeArtifacts": true])["result"]["tasks"][0]["artifacts"][0]["parts"][0]["text"].s, "r4")
        XCTAssertEqual(rpc("ListTasks", client: "c2")["result"]["totalSize"].int, 1)
    }

    func testStoreKeepsAtMost100TasksAndFinishedOnesForSevenDays() {
        let t = now()
        A2A.mutate { s in
            for i in 0..<105 { s["tasks"]["t\(i)"] = Self.stored("t\(i)", "completed", at: t - 1000 + Double(i)) }
            s["tasks"]["old-done"] = Self.stored("old-done", "failed", at: t - 8 * 86400)
            s["tasks"]["old-working"] = Self.stored("old-working", "working", at: t - 8 * 86400, reply: nil)
        }
        A2A.mutate { _ in }                                                         // every write prunes first
        let tasks = A2A.load()["tasks"].obj
        XCTAssertEqual(tasks.count, 100)
        XCTAssertNil(tasks["old-done"])
        XCTAssertNotNil(tasks["old-working"])                                       // unfinished tasks are never pruned
        XCTAssertEqual((0..<105).filter { tasks["t\($0)"] == nil }, [0, 1, 2, 3, 4, 5])  // then the oldest finished ones
        XCTAssertEqual([A2A.maxTasks, A2A.maxWaiting, A2A.maxText], [100, 5, 20_000])
        XCTAssertEqual(A2A.keepFor, 7 * 86400)
        XCTAssertEqual(A2A.waitCap, 90)
    }

    func testTurnsRunOnTheStudioAgentAndTheContextKeepsTheConversation() throws {
        let tasks = observeTaskCompletion()
        var seen: [JSON] = []
        let lock = NSLock()
        StudioAgent.runner = { text, session, engine, _, channel in
            lock.lock(); seen.append(["text": J(text), "session": session.map { J($0) } ?? .null, "channel": J(channel)]); lock.unlock()
            if text == "boom" { throw StudioError.runtime("engine down") }
            return ("answer: \(text)", "s-\(text)", engine)
        }
        func ask(_ text: String, _ ctx: String) -> JSON {
            let t = rpc("SendMessage", ["message": message(text, ctx: ctx, id: "m-\(text)"), "configuration": ["returnImmediately": true]])["result"]["task"]
            XCTAssertEqual(t["status"]["state"].s, "TASK_STATE_SUBMITTED")
            XCTAssertTrue(tasks.wait(for: t["id"].s))
            return rpc("GetTask", ["id": t["id"]])["result"]
        }
        let first = ask("one", "c1")
        XCTAssertEqual(first["artifacts"][0]["parts"][0]["text"].s, "answer: one")
        XCTAssertEqual(first["history"].arr.map { $0["role"].s }, ["ROLE_USER", "ROLE_AGENT"])
        XCTAssertEqual(first["contextId"].s, "c1")
        _ = ask("two", "c1")
        _ = ask("three", "c2")
        let failed = ask("boom", "c2")
        XCTAssertEqual(failed["status"]["state"].s, "TASK_STATE_FAILED")
        XCTAssertEqual(failed["status"]["message"]["parts"][0]["text"].s, "The Studio agent could not answer: engine down")
        XCTAssertNil(failed["artifacts"].arr.first)
        XCTAssertEqual(seen.map { $0["channel"].s }, ["a2a", "a2a", "a2a", "a2a"])
        XCTAssertEqual(seen.map { $0["session"] }, [.null, "s-one", .null, "s-three"])                 // same contextId continues; a new one starts fresh
        XCTAssertEqual(A2A.load()["context"].s, "c2")
    }
}

final class A2ACardContractTests: ContractBase {
    func testA2ACards() {
        assertGolden("a2a.card.v1", A2A.card("https://studio.example", v03: false))
        assertGolden("a2a.card.v03", A2A.card("https://studio.example", v03: true))
    }
}
