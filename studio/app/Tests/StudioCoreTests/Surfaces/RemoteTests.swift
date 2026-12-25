// Remote access OAuth flow, end to end without a socket: register, sign in with the Mac code, PKCE, tokens, MCP, revoke.
@_spi(Internal) import SwilChainCore
import CryptoKit
import Foundation
@testable import StudioCore
import XCTest

final class RemoteTests: Base {
    let base = "https://demo.trycloudflare.com", redirect = "https://chatgpt.com/connector_platform_oauth_redirect"
    var shown: [String] = []
    lazy var mcp = OwnerMCP(actor: "remote")

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = try project()
        shown = []
        addTeardownBlock { [announce = Remote.announce, runner = StudioAgent.runner] in
            Remote.announce = announce
            StudioAgent.runner = runner
        }
        Remote.announce = { [unowned self] code, _ in shown.append(code) }
    }

    func call(_ m: String, _ path: String, query: [String: String] = [:], form: [String: String]? = nil, json: JSON? = nil,
              headers: [String: String] = [:]) -> Remote.Response {
        let body = form.map { Data($0.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }.joined(separator: "&").utf8) }
            ?? json.map { Data($0.dump().utf8) } ?? Data()
        return Remote.handle(.init(method: m, path: path, query: query, headers: headers, body: body), base: base, mcp: mcp)
    }
    func j(_ r: Remote.Response) -> JSON { JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? .null }
    func loc(_ r: Remote.Response) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(string: r.headers["Location"] ?? "")?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    /// Register an app and open its sign-in page: the app's id, the page and the sign-in's id.
    func openSignIn(_ name: String = "ChatGPT", verifier: String = "v-0123456789-abcdefghij-0123456789-abcdefghij") -> (String, Remote.Response, String) {
        let cid = j(call("POST", "/register", json: ["client_name": J(name), "redirect_uris": [J(redirect)]]))["client_id"].s
        let challenge = Remote.b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let page = call("GET", "/authorize", query: ["response_type": "code", "client_id": cid, "redirect_uri": redirect,
                                                     "code_challenge": challenge, "code_challenge_method": "S256", "state": "xyz"])
        return (cid, page, String(String(decoding: page.body, as: UTF8.self).components(separatedBy: "name=login value=\"")[1].prefix { $0 != "\"" }))
    }

    /// Register, open the sign-in page, enter `code` (nil = the right one). Returns the redirect.
    func signIn(_ code: String? = nil, verifier: String = "v-0123456789-abcdefghij-0123456789-abcdefghij") -> (String, Remote.Response, String) {
        let (cid, _, login) = openSignIn(verifier: verifier)
        return (cid, call("POST", "/authorize", form: ["login": login, "code": code ?? shown.last!, "decision": "allow"]), login)
    }

    func testDiscoveryAndUnauthenticatedMCPPointsToMetadata() {
        XCTAssertEqual(j(call("GET", "/.well-known/oauth-authorization-server"))["token_endpoint"].s, base + "/token")
        XCTAssertEqual(j(call("GET", "/.well-known/oauth-protected-resource"))["resource"].s, base + "/mcp")
        let r = call("POST", "/mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        XCTAssertEqual(r.status, 401)
        XCTAssertTrue(r.headers["WWW-Authenticate"]!.contains(base + "/.well-known/oauth-protected-resource"))
        XCTAssertEqual(call("POST", "/register", json: ["redirect_uris": ["http://evil.example/cb"]]).status, 400)
    }

    // Anyone who finds the address can register. Twenty did, and from then on the owner could connect no app, with none shown to revoke.
    func testStrangersCannotUseUpTheRegistrations() throws {
        func register(_ uris: [String]) -> Int { call("POST", "/register", json: ["client_name": "x", "redirect_uris": J(uris)]).status }
        for uris in [[], Array(repeating: redirect, count: 11), [redirect + "?" + String(repeating: "a", count: 2_000)]] { XCTAssertEqual(register(uris), 400) }
        for _ in 0..<20 { XCTAssertEqual(register([redirect]), 201) }
        XCTAssertEqual(register([redirect]), 400)
        try Remote.change { s in for id in s["clients"].obj.keys { s["clients"][id]["created"] = .double(now() - 90_000) } }
        XCTAssertEqual(register([redirect]), 201)
        XCTAssertEqual(try Remote.load()["clients"].obj.count, 1)
    }

    func testFullSignInTokensMCPAndRevoke() throws {
        let verifier = "v-0123456789-abcdefghij-0123456789-abcdefghij"
        let (cid, r, _) = signIn(verifier: verifier)
        XCTAssertEqual(r.status, 302)
        XCTAssertTrue(r.headers["Location"]!.hasPrefix(redirect))
        let q = loc(r)
        XCTAssertEqual(q["state"], "xyz")
        XCTAssertEqual(call("POST", "/token", form: ["grant_type": "authorization_code", "code": q["code"]!, "client_id": cid,
                                                    "redirect_uri": redirect, "code_verifier": "wrong"]).status, 400)        // PKCE fails, code burned
        let (cid2, r2, _) = signIn(verifier: verifier)
        let tok = j(call("POST", "/token", form: ["grant_type": "authorization_code", "code": loc(r2)["code"]!, "client_id": cid2,
                                                  "redirect_uri": redirect, "code_verifier": verifier]))
        XCTAssertFalse(tok["access_token"].s.isEmpty)
        let auth = ["authorization": "Bearer \(tok["access_token"].s)"]
        let list = j(call("POST", "/mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"], headers: auth))
        XCTAssertTrue(list["result"]["tools"].arr.contains { $0["name"].s == "studio_overview" })
        XCTAssertTrue(list["result"]["tools"].arr.contains { $0["name"].s == "decide" })
        XCTAssertEqual(call("POST", "/mcp", json: ["jsonrpc": "2.0", "method": "notifications/initialized"], headers: auth).status, 202)
        // refresh rotates: the old refresh token stops working
        let t2 = j(call("POST", "/token", form: ["grant_type": "refresh_token", "refresh_token": tok["refresh_token"].s]))
        XCTAssertFalse(t2["access_token"].s.isEmpty)
        XCTAssertEqual(call("POST", "/token", form: ["grant_type": "refresh_token", "refresh_token": tok["refresh_token"].s]).status, 400)
        XCTAssertFalse(try Remote.load().dump().contains(t2["access_token"].s))                                  // stored hashed only
        try Remote.revoke(cid2)
        XCTAssertEqual(call("POST", "/mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"],
                            headers: ["authorization": "Bearer \(t2["access_token"].s)"]).status, 401)
    }

    /// The app revokes in its own process while the server answers requests: a request that read the sign-ins before the
    /// revocation must not write them back.
    func testARequestInFlightCannotUndoARevocation() throws {
        for round in 0..<40 {
            let auth = bearer(), r = Remote.Request(method: "GET", path: "/api/v1/state", query: [:], headers: auth, body: Data())
            let client = try XCTUnwrap(try Remote.client(r)), stop = Locked(false), served = Locked(0), done = DispatchSemaphore(value: 0)
            Thread.detachNewThread {                                       // its own connection, like the server's process
                while !stop.v { if (try? Remote.client(r)) != nil { served.v += 1 } }
                done.signal()
            }
            while served.v < 3 { usleep(200) }
            try Remote.revoke(client)
            usleep(3000)                                                   // let a request that was in flight finish
            stop.v = true
            done.wait()
            XCTAssertNil(try Remote.client(r), "round \(round): the revoked app is signed in again")
            guard try Remote.client(r) == nil else { return }
        }
    }

    /// Before the tunnel has an address, and while that address cannot be stored, a request for any other host used to be served.
    func testOnlyThisMacIsAnsweredWithoutAPublishedAddress() throws {
        func status(_ host: String) -> Int { Remote.serve(.init(method: "GET", path: "/", query: [:], headers: ["host": host], body: Data()), mcp: mcp).status }
        var log: [String] = []
        XCTAssertEqual([status("127.0.0.1:8797"), status("evil.example"), status("demo.trycloudflare.com")], [200, 421, 421])
        try refuseWrites(to: Remote.key)
        Remote.publish(base) { log.append($0) }
        XCTAssertEqual(status("demo.trycloudflare.com"), 421)
        try allowWrites()
        for _ in 0..<2 { Remote.publish(base) { log.append($0) } }                    // cloudflared can repeat its address
        XCTAssertEqual([status("demo.trycloudflare.com"), status("evil.example")], [200, 421])
        XCTAssertEqual(log.count, 2, "\(log)")
        XCTAssertTrue(log[0].hasPrefix("FAIL: the address \(base) could not be stored"), log[0])
        XCTAssertEqual(log.last, "OK: studio reachable at \(base)/mcp")
    }

    /// `studio remote stop` said "not running" and the security checkup "off" when the database could not tell.
    func testRemoteAccessIsNotReportedOffWhenTheDatabaseDoesNotAnswer() throws {
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/bin/sleep"); server.arguments = ["30"]
        try server.run()
        defer { server.terminate() }
        try Remote.change { $0["pid"] = .int(Int(server.processIdentifier)) }
        func checkup() -> String { Security.checkup().first { $0["id"].s == "remote" }?["state"].s ?? "" }
        XCTAssertEqual(checkup(), "warn")
        try DB.x("ALTER TABLE kv RENAME TO away")
        for command in ["stop", "status"] { XCTAssertTrue(CLI.main(["remote", command]).out.hasPrefix("FAIL"), command) }
        XCTAssertEqual(checkup(), "bad")
        XCTAssertTrue(server.isRunning)

        try DB.x("ALTER TABLE away RENAME TO kv")
        XCTAssertTrue(CLI.main(["remote", "stop"]).out.contains("remote access stopping"))
        server.waitUntilExit()
        XCTAssertEqual(server.terminationStatus, SIGTERM)
        XCTAssertTrue(CLI.main(["remote", "stop"]).out.contains("was not running"))
        XCTAssertEqual(checkup(), "ok")
    }

    /// After a crash or a restart of the Mac the stored number can belong to another program, which `studio remote stop` then ended.
    /// The window starts remote access in the background. It said "Off", and why was only printed there.
    func testWhyRemoteAccessStoppedIsKept() throws {
        XCTAssertEqual(try Remote.status()["ended"].s, "")
        XCTAssertThrowsError(try Remote.run(tunnel: "mine", log: { _ in }))        // refused before anything starts, with or without cloudflared
        let why = try Remote.status()["ended"].s
        XCTAssertTrue(["a named tunnel needs both --tunnel and --hostname", "cloudflared is not installed: run `brew install cloudflared`"].contains(why), why)
        XCTAssertTrue(CLI.main(["remote", "status"]).out.contains("it stopped: \(why)"))
        let said = LastLine()
        said.read("2026-12-23T03:00:00Z INF Starting tunnel\n")
        XCTAssertEqual(said.text, "")
        said.read("2026-12-23T03:00:01Z ERR Couldn't start tunnel error=\"no route to host\"\n2026-12-23T03:00:02Z INF Shutting down\n")
        XCTAssertEqual(said.text, "Couldn't start tunnel error=\"no route to host\"")
    }

    func testRemoteStopLeavesAnotherProgramWithTheSameNumberAlone() throws {
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sleep"); other.arguments = ["30"]
        try other.run()
        defer { other.terminate() }
        try Remote.change { StoredProcess.remember(other.processIdentifier, in: &$0) }
        XCTAssertEqual(Remote.server(try Remote.load()), other.processIdentifier)
        try Remote.change { $0["pid_started"] = .int($0["pid_started"].int - 1_000_000) }                      // the server had started earlier
        XCTAssertFalse(try Remote.status()["running"].truthy)
        XCTAssertTrue(CLI.main(["remote", "stop"]).out.contains("was not running"))
        XCTAssertTrue(other.isRunning)
        try Remote.change { $0["pid"] = .int(Int.max) }                                                         // no process number at all
        XCTAssertFalse(try Remote.status()["running"].truthy)
    }

    /// An app that gets 401 drops its sign-in, and the owner has to connect it again with a code from the Mac.
    func testAFailingDatabaseDoesNotSignAnAppOut() throws {
        let auth = bearer(), list: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]
        try refuseWrites(to: Remote.key)                                          // a full disk: the time of use cannot be stored
        XCTAssertEqual(call("POST", "/mcp", json: list, headers: auth).status, 200)
        XCTAssertEqual(call("GET", "/api/v1/actions", headers: auth).status, 200)
        XCTAssertEqual(call("GET", "/api/v1/actions", headers: ["authorization": "Bearer unknown"]).status, 401)
        let discovery = Remote.Request(method: "GET", path: "/.well-known/oauth-authorization-server", query: [:], headers: ["host": "demo.trycloudflare.com"], body: Data())
        try allowWrites()
        try Remote.change { $0["base"] = J(base) }
        XCTAssertEqual(j(Remote.serve(discovery, mcp: mcp))["token_endpoint"].s, base + "/token")
        try DB.x("ALTER TABLE kv RENAME TO away")                                 // nobody can tell whose token this is
        let unknown = Remote.serve(discovery, mcp: mcp)                           // or where to sign in: never at 127.0.0.1
        XCTAssertEqual(unknown.status, 503)
        XCTAssertEqual(unknown.headers["X-Frame-Options"], "DENY")
        for r in [call("POST", "/mcp", json: list, headers: auth), call("GET", "/api/v1/actions", headers: auth), call("POST", "/a2a", json: list, headers: auth)] {
            XCTAssertEqual(r.status, 503)
            XCTAssertNil(r.headers["WWW-Authenticate"])
        }
    }

    func testAuthenticatedJSONAPI() {
        let verifier = "v-0123456789-abcdefghij-0123456789-abcdefghij"
        let (cid, redirect, _) = signIn(verifier: verifier)
        let tok = j(call("POST", "/token", form: ["grant_type": "authorization_code", "code": loc(redirect)["code"]!, "client_id": cid,
                                                   "redirect_uri": self.redirect, "code_verifier": verifier]))
        let auth = ["authorization": "Bearer \(tok["access_token"].s)"]
        XCTAssertEqual(call("GET", "/api/v1/state", headers: auth).status, 200)
        let actions = j(call("GET", "/api/v1/actions", headers: auth))
        XCTAssertTrue(actions["actions"].arr.contains { $0["name"].s == "queue_work" })
        XCTAssertTrue(actions["actions"].arr.contains { $0["name"].s == "decide" })
        let out = j(call("POST", "/api/v1/actions/set_reliability", json: ["key": "research_parallel", "value": 3], headers: auth))
        XCTAssertTrue(out["ok"].truthy)
        XCTAssertEqual(Config.get("research_parallel").int, 3)
        XCTAssertEqual(call("GET", "/api/v1/state").status, 401)
    }

    func testWrongCodesLockTheSignInAndDenyRedirects() {
        let (_, bad, login) = signIn("000000" == shown.last ? "111111" : "000000")
        XCTAssertEqual(bad.status, 403)
        for _ in 0..<4 { _ = call("POST", "/authorize", form: ["login": login, "code": "999999x", "decision": "allow"]) }
        XCTAssertEqual(call("POST", "/authorize", form: ["login": login, "code": shown.last!, "decision": "allow"]).status, 400)  // sign-in gone after 5
        let (_, _, l2) = signIn("999999x")
        let d = call("POST", "/authorize", form: ["login": l2, "decision": "deny"])
        XCTAssertEqual(loc(d)["error"], "access_denied")
        XCTAssertEqual(try Remote.status()["pending"].arr.count, 0)
    }

    /// The right code was accepted and the browser stayed on the page: it holds the redirect that answers a form to the page's form-action.
    func testTheSignInPageLetsTheBrowserReturnToTheApp() {
        func formAction(_ r: Remote.Response) -> String? { r.headers["Content-Security-Policy"]?.components(separatedBy: "; ").first { $0.hasPrefix("form-action") } }
        let (_, page, login) = openSignIn(), wrong = call("POST", "/authorize", form: ["login": login, "code": "999999x", "decision": "allow"])
        for r in [page, wrong] { XCTAssertEqual(formAction(r), "form-action 'self' https: http://localhost:* http://127.0.0.1:*") }
        XCTAssertEqual([page.status, wrong.status], [200, 403])
        XCTAssertEqual(formAction(call("GET", "/")), "form-action 'self'")
    }

    /// A signed-in app read the code of the next sign-in from the state, and signed that app in with it.
    func testACodeThatLetsAnAppInIsShownOnTheMacOnly() throws {
        let auth = bearer()
        _ = openSignIn("Second app")
        let codes = [shown.last!, try ChatBot.newPairing()]
        XCTAssertEqual([try Remote.status()["pending"][0]["code"].s, ChatBot.status()["pair_code"].s], codes)        // the Mac shows both
        let state = call("GET", "/api/v1/state", headers: auth)
        XCTAssertEqual(j(state)["remote"]["pending"][0]["client"].s, "Second app")
        try Config.set("security.remote.diagnostics", true)
        func sql(_ value: String) -> String { mcp.call("studio_diagnostics", ["action": "sql", "query": J("SELECT \(value) FROM kv WHERE key IN ('remote','chat.telegram')")]) }
        let answers = [String(decoding: state.body, as: UTF8.self), sql("value"), sql("json_extract(value,'$.pending')"), sql("json_extract(value,'$.pair')"),
                       sql("substr(value, instr(value,'code')+6, 20)")]
        for a in answers { for c in codes { XCTAssertFalse(a.contains("\"\(c)\""), a.cut(2_000)) } }
        XCTAssertTrue(answers.dropFirst().allSatisfy { $0.hasPrefix("OK") }, "\(answers.dropFirst())")
    }

    // ---------------------------------------------------------------- A2A

    /// A message in plain words ran as the studio's own agent: it read the database and the logs that the owner keeps on the Mac, and with
    /// "Work directly" on it wrote into the app's repository.
    func testAnA2AAgentHasTheLimitsOfARemoteApp() throws {
        try StudioAgent.setDirect(true)
        let a2a = StudioAgent.spec("x", session: nil, effort: nil, channel: "a2a"), app = StudioAgent.spec("x", session: nil, effort: nil, channel: "app")
        XCTAssertEqual([a2a.role, app.role], ["a2a", "chat"])
        XCTAssertEqual([a2a, app].map { $0.system.contains("Direct mode is on") }, [false, true])
        func look(_ actor: String, _ action: String) -> String { OwnerMCP(actor: actor).call("studio_diagnostics", ["action": J(action), "query": "SELECT id FROM work"]) }
        for actor in ["remote", "agent:\(a2a.role)@claude"] {
            XCTAssertFalse(OwnerMCP(actor: actor).toolNames.contains("app_do"), actor)
            for action in ["sql", "logs"] { XCTAssertTrue(look(actor, action).hasPrefix("FAIL: database queries, logs and briefs stay on the Mac"), look(actor, action)) }
        }
        XCTAssertTrue(look("agent:\(app.role)@claude", "sql").hasPrefix("OK"))
        try Config.set("security.remote.diagnostics", true)
        XCTAssertTrue(look("agent:a2a@claude", "sql").hasPrefix("OK"))
    }

    func bearer() -> [String: String] {
        let verifier = "v-0123456789-abcdefghij-0123456789-abcdefghij"
        let (cid, r, _) = signIn(verifier: verifier)
        let tok = j(call("POST", "/token", form: ["grant_type": "authorization_code", "code": loc(r)["code"]!, "client_id": cid,
                                                   "redirect_uri": redirect, "code_verifier": verifier]))
        return ["authorization": "Bearer \(tok["access_token"].s)"]
    }
    func rpc(_ method: String, _ params: JSON, _ auth: [String: String]) -> JSON {
        j(call("POST", "/a2a", json: ["jsonrpc": "2.0", "id": 7, "method": J(method), "params": params], headers: auth))
    }
    /// Resolve a SendMessage that waits for its turn.
    func finish(_ r: Remote.Response) -> JSON {
        guard let later = r.later else { return j(r) }
        let e = expectation(description: "turn")
        let out = Locked(Remote.Response(status: 0, headers: [:], body: Data()))
        later { out.v = $0; e.fulfill() }
        wait(for: [e], timeout: 10)
        XCTAssertEqual(out.v.headers["X-Frame-Options"], "DENY")
        return j(out.v)
    }

    func testA2ACardAndAuth() {
        let card = j(call("GET", "/.well-known/agent-card.json"))
        XCTAssertEqual(card["supportedInterfaces"][0]["url"].s, base + "/a2a")
        XCTAssertEqual(card["supportedInterfaces"][0]["protocolVersion"].s, "1.0")
        XCTAssertEqual(card["securitySchemes"]["studio"]["oauth2SecurityScheme"]["flows"]["authorizationCode"]["tokenUrl"].s, base + "/token")
        XCTAssertEqual(card["skills"].arr.map { $0["id"].s }, ["studio-agent", "owner-tool"])
        let old = j(call("GET", "/.well-known/agent-card.json", headers: ["a2a-version": "0.3"]))
        XCTAssertEqual(old["url"].s, base + "/a2a")
        XCTAssertEqual(old["securitySchemes"]["studio"]["type"].s, "oauth2")
        let r = call("POST", "/a2a", json: ["jsonrpc": "2.0", "id": 1, "method": "GetTask", "params": ["id": "x"]])
        XCTAssertEqual(r.status, 401)
        XCTAssertTrue(r.headers["WWW-Authenticate"]!.contains("/.well-known/oauth-protected-resource/a2a"))
        XCTAssertEqual(j(call("GET", "/.well-known/oauth-protected-resource/a2a"))["resource"].s, base + "/a2a")
    }

    func testA2AToolCallTasksAndErrors() {
        let auth = bearer(), other = bearer()
        let msg: JSON = ["messageId": "m1", "role": "ROLE_USER",
                         "parts": [["data": ["tool": "set_reliability", "args": ["key": "research_parallel", "value": 2]]]]]
        let t = rpc("SendMessage", ["message": msg], auth)["result"]["task"]
        XCTAssertEqual(t["status"]["state"].s, "TASK_STATE_COMPLETED")
        XCTAssertTrue(t["artifacts"][0]["parts"][0]["text"].s.hasPrefix("OK"))
        XCTAssertEqual(Config.get("research_parallel").int, 2)
        XCTAssertEqual(rpc("GetTask", ["id": t["id"], "historyLength": 1], auth)["result"]["history"].arr.count, 1)
        XCTAssertEqual(rpc("GetTask", ["id": t["id"]], other)["error"]["code"].int, -32001)          // tasks are per client
        XCTAssertEqual(rpc("CancelTask", ["id": t["id"]], auth)["error"]["code"].int, -32002)
        XCTAssertEqual(rpc("ListTasks", [:], auth)["result"]["totalSize"].int, 1)
        XCTAssertNil(rpc("ListTasks", [:], auth)["result"]["tasks"][0]["artifacts"].str)
        XCTAssertEqual(rpc("ListTasks", [:], other)["result"]["totalSize"].int, 0)
        XCTAssertEqual(rpc("SendStreamingMessage", ["message": msg], auth)["error"]["code"].int, -32004)
        XCTAssertEqual(rpc("CreateTaskPushNotificationConfig", [:], auth)["error"]["code"].int, -32003)
        XCTAssertEqual(rpc("SendMessage", ["message": ["messageId": "m2", "role": "ROLE_USER", "parts": [["url": "https://x/y.png"]]]], auth)["error"]["code"].int, -32005)
        XCTAssertEqual(rpc("SendMessage", ["message": ["messageId": "m3", "taskId": t["id"], "parts": [["text": "more"]]]], auth)["error"]["code"].int, -32004)
        let bad = j(call("POST", "/a2a", json: ["jsonrpc": "2.0", "id": 1, "method": "GetTask", "params": ["id": t["id"]]],
                         headers: auth.merging(["a2a-version": "2.0"]) { $1 }))
        XCTAssertEqual(bad["error"]["code"].int, -32009)
        XCTAssertEqual(bad["error"]["data"][0]["reason"].s, "VERSION_NOT_SUPPORTED")
    }

    func testA2AStudioAgentTurns() {
        let tasks = observeTaskCompletion()
        var seen: [String] = []
        StudioAgent.runner = { text, session, provider, _, channel in seen.append(channel); return ("answer: \(text)", "s1", provider) }
        let auth = bearer()
        // v1.0, waits for the turn by default
        let r = call("POST", "/a2a", json: ["jsonrpc": "2.0", "id": 1, "method": "SendMessage",
                                           "params": ["message": ["messageId": "m1", "role": "ROLE_USER", "contextId": "c1", "parts": [["text": "status?"]]]]],
                     headers: auth)
        let t = finish(r)["result"]["task"]
        XCTAssertEqual(t["status"]["state"].s, "TASK_STATE_COMPLETED")
        XCTAssertEqual(t["contextId"].s, "c1")
        XCTAssertEqual(t["artifacts"][0]["parts"][0]["text"].s, "answer: status?")
        XCTAssertEqual(t["history"].arr.map { $0["role"].s }, ["ROLE_USER", "ROLE_AGENT"])
        XCTAssertEqual(seen, ["a2a"])
        // v0.3, not blocking: returns at once, then tasks/get with lowercase states and kind
        let q = j(call("POST", "/a2a", json: ["jsonrpc": "2.0", "id": 2, "method": "message/send",
                                             "params": ["message": ["kind": "message", "messageId": "m2", "role": "user", "parts": [["kind": "text", "text": "and?"]]]]],
                       headers: auth))["result"]
        XCTAssertEqual(q["kind"].s, "task")
        XCTAssertTrue(["submitted", "working", "completed"].contains(q["status"]["state"].s))
        XCTAssertTrue(tasks.wait(for: q["id"].s))
        let got = rpc("tasks/get", ["id": q["id"]], auth)["result"]
        XCTAssertEqual(got["status"]["state"].s, "completed")
        XCTAssertEqual(got["artifacts"][0]["parts"][0]["kind"].s, "text")
        XCTAssertEqual(got["history"][1]["role"].s, "agent")
        // a restart fails turns left running
        A2A.mutate { $0["tasks"]["zz"] = ["id": "zz", "state": "working", "client": "c", "at": .double(now())] }
        A2A.recover()
        XCTAssertEqual(A2A.load()["tasks"]["zz"]["state"].s, "failed")
    }
}
