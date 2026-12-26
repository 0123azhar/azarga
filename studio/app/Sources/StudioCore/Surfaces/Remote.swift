// Remote access: the owner MCP tools (OwnerMCP) over HTTPS for ChatGPT and other remote chat apps.
//   studio remote start [--port 8765] [--tunnel NAME --hostname HOST]   (runs until stopped; the Mac app starts it for you)
// A local HTTP server on 127.0.0.1 is published by a Cloudflare tunnel (`cloudflared`): a quick tunnel with a random
// *.trycloudflare.com address by default, or a named tunnel on your own hostname (fixed address).
// Login is OAuth 2.1 as ChatGPT expects (metadata discovery, dynamic client registration, authorization code + PKCE S256,
// refresh tokens). The sign-in page asks for a one-time 6-digit code that only the Studio Mac app (and a Mac notification)
// shows; 5 tries per sign-in, 10 minutes, and at most 20 failed tries an hour overall. Tokens are stored hashed and can be
// revoked in the app. Approval decisions use the same digest-bound service as the Mac UI and are audited as remote actions.
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
import CryptoKit
import Foundation

public enum Remote {
    public static let defaultPort: UInt16 = 8797            // 8765 was the former Python page; kept distinct
    static let key = "remote"                                     // kv: {base, pid, pid_started, clients, pending, codes, tokens, fails}
    static let accessTTL = 3600.0, refreshTTL = 30 * 86400.0, loginTTL = 600.0

    // ---------------------------------------------------------------- stored state

    /// {} before the first start. Throws when the database does not answer: that says nothing about whether remote access is on.
    static func load() throws -> JSON { let s = try DB.kvGet(key); return s.isNull ? [:] : s }

    /// Change the stored state. Requests never write back a copy they read before: that would undo a revocation made in the meantime.
    @discardableResult
    static func change<T>(_ edit: (inout JSON) throws -> T) throws -> T { try DB.kvChange(key, edit) }

    /// `change` for a request. When the database does not answer nothing was changed, and the client is told so.
    static func answer(_ edit: (inout JSON) -> Response) -> Response { (try? change(edit)) ?? noDatabase() }

    static func noDatabase() -> Response { .oauthError("server_error", "the studio database did not answer; try again", 503) }

    /// Drop expired sign-ins, codes and tokens.
    static func prune(_ s: inout JSON) {
        let t = now()
        for k in ["pending", "codes", "tokens"] { s[k] = .object(s[k].obj.filter { $0.value["exp"].dbl > t }) }
        // Forget apps that registered but hold no sign-in for a day, so strangers cannot use up the registration limit.
        let live = Set(["pending", "codes", "tokens"].flatMap { k in s[k].obj.values.map { $0["client"].s } })
        s["clients"] = .object(s["clients"].obj.filter { live.contains($0.key) || $0.value["created"].dbl > t - 86400 })
        s["fails"] = J(s["fails"].arr.filter { $0.dbl > t - 3600 })
    }

    /// What the app and `studio remote status` show.
    public static func status() throws -> JSON {
        var s = try load()
        prune(&s)
        let running = server(s) != nil
        let clients: [JSON] = s["clients"].obj.map { id, c in
            let live = s["tokens"].obj.values.contains { $0["client"].s == id && $0["kind"].s != "used" }
            return ["id": J(id), "name": c["name"], "created": c["created"], "last_used": c["last_used"], "signed_in": .bool(live)]
        }.sorted { $0["created"].dbl < $1["created"].dbl }
        return ["running": .bool(running), "url": J(running ? s["base"].s : ""), "mcp_url": J(running && !s["base"].s.isEmpty ? s["base"].s + "/mcp" : ""),
                "agent_card_url": J(running && !s["base"].s.isEmpty ? s["base"].s + "/.well-known/agent-card.json" : ""),
                "pending": .array(s["pending"].obj.values.map { ["code": $0["code"], "client": J(s["clients"][$0["client"].s]["name"].str ?? "a chat app"),
                                                                 "expires": $0["exp"]] }),
                "clients": .array(clients), "tunnel": J(s["tunnel"].str ?? "quick"), "ended": J(running ? "" : s["ended"].s),
                "cloudflared": J(cloudflared() ?? "")]
    }

    /// The process that serves remote access now, if one does.
    static func server(_ s: JSON) -> pid_t? { StoredProcess.running(s) }

    /// Ask the running server to stop. False when none runs.
    public static func stop() throws -> Bool {
        guard let pid = server(try load()) else { return false }
        return kill(pid, SIGTERM) == 0
    }

    /// Revoke one client's tokens (and forget it), or every client. Throws when that client is unknown or the change could not be stored:
    /// access is then unchanged.
    public static func revoke(_ client: String?) throws {
        try change { s in
            if let client, s["clients"].obj[client] == nil { throw StudioError.value("no remote client \(client) (`studio remote status` lists them)") }
            let drop: (JSON) -> Bool = { client == nil || $0["client"].s == client }
            for k in ["tokens", "codes", "pending"] { s[k] = .object(s[k].obj.filter { !drop($0.value) }) }
            s["clients"] = .object(s["clients"].obj.filter { client != nil && $0.key != client })
        }
        _ = try? DB.audit("remote.revoke", ["client": J(client ?? "all")])
    }

    // ---------------------------------------------------------------- HTTP handling (pure: testable without a socket)

    public typealias Request = HTTPRequest
    public typealias Response = HTTPResponse

    static func form(_ d: Data) -> [String: String] { HTTPServer.form(d) }
    static func query(_ s: String) -> [String: String] { HTTPServer.query(s) }
    static func esc(_ s: String) -> String { HTTPServer.esc(s) }
    static func b64url(_ d: Data) -> String { HTTPServer.b64url(d) }
    static func pairCode() -> String { String(format: "%06d", Int.random(in: 0...999_999)) }
    static func addParams(_ url: String, _ p: [(String, String)]) -> String {
        var c = URLComponents(string: url)!
        c.queryItems = (c.queryItems ?? []) + p.map { URLQueryItem(name: $0.0, value: $0.1) }
        return c.string!
    }

    /// Show a sign-in code to the owner: a Mac notification (the app also shows it).
    static var announce: (String, String) -> Void = { code, client in
        _ = Sh.run(["osascript", "-e", "display notification \"Code \(code) — enter it to let \(client.replacingOccurrences(of: "\"", with: "")) control the studio\" with title \"Azarga sign-in\""], timeout: 10)
    }

    /// Headers every answer carries: no sniffing, no framing (clickjacking), no referrer leaks, HTTPS only.
    static let secureHeaders = HTTPServer.secureHeaders

    /// Only the published address and this Mac may be named in Host (stops DNS-rebinding from a web page). Before the tunnel has an
    /// address, only this Mac.
    static func hostAllowed(_ r: Request, base: String) -> Bool {
        guard let h = r.headers["host"]?.lowercased(), !h.isEmpty else { return true }
        let name = h.hasPrefix("[") ? h : String(h.split(separator: ":").first ?? "")
        return ["127.0.0.1", "localhost", URLComponents(string: base)?.host?.lowercased()].contains(name)
    }

    /// Answer a request as the running server does. The published address decides which Host is allowed and where an app signs in, so
    /// nothing is served while the database cannot say what it is.
    static func serve(_ r: Request, mcp: OwnerMCP) -> Response {
        if let why = barred() { return Response(status: 403, headers: ["Content-Type": "application/json"], body: Data((["error": J(why)] as JSON).dump().utf8)) }      // a profile can arrive while this runs
        return handle(r, base: (try? load())?["base"].s, mcp: mcp)
    }

    /// Store the address the tunnel got. Remote apps are refused until it is stored, so a failure is reported.
    static func publish(_ url: String, log: (String) -> Void) {
        do {
            let new = try change { s in
                defer { s["base"] = J(url) }
                return s["base"].s != url
            }
            if new { log("OK: studio reachable at \(url)/mcp") }
        } catch { log("FAIL: the address \(url) could not be stored, so remote apps are refused; start remote access again (\(error))") }
    }

    /// `base`: the published address, "" before the tunnel has one, nil when it cannot be read.
    public static func handle(_ r: Request, base: String?, mcp: OwnerMCP) -> Response {
        var res = base.map { hostAllowed(r, base: $0) ? route(r, base: $0, mcp: mcp) : .json(["error": "unknown host"], 421) } ?? noDatabase()
        res.headers.merge(secureHeaders) { own, _ in own }
        if let later = res.later {
            res.later = { done in later { var x = $0; x.headers.merge(secureHeaders) { own, _ in own }; done(x) } }
        }
        return res
    }

    static func route(_ r: Request, base: String, mcp: OwnerMCP) -> Response {
        let issuer = base.isEmpty ? "http://127.0.0.1:\(defaultPort)" : base
        if r.path == "/api/v1/state" { return apiCall(r, issuer: issuer, mcp: mcp, action: nil) }
        if r.path == "/api/v1/actions" { return apiCall(r, issuer: issuer, mcp: mcp, action: "") }
        if r.path.hasPrefix("/api/v1/actions/") {
            return apiCall(r, issuer: issuer, mcp: mcp, action: String(r.path.dropFirst("/api/v1/actions/".count)))
        }
        if !Components.isOn("a2a"), r.path == "/a2a" || r.path.hasSuffix("/a2a") || r.path.hasPrefix("/.well-known/agent") {
            return Response(status: 404, headers: [:], body: Data())       // the A2A component is switched off (Components page)
        }
        switch (r.method, r.path) {
        case ("GET", "/.well-known/oauth-protected-resource"), ("GET", "/.well-known/oauth-protected-resource/mcp"):
            return .json(["resource": J(issuer + "/mcp"), "authorization_servers": [J(issuer)], "bearer_methods_supported": ["header"],
                          "resource_name": "Azarga"])
        case ("GET", "/.well-known/oauth-protected-resource/a2a"):
            return .json(["resource": J(issuer + "/a2a"), "authorization_servers": [J(issuer)], "bearer_methods_supported": ["header"],
                          "resource_name": "Azarga (A2A)"])
        case ("GET", "/.well-known/agent-card.json"), ("GET", "/.well-known/agent.json"): return A2A.cardResponse(r, issuer: issuer)
        case ("POST", "/a2a"): return signedIn(r, issuer, "/a2a") { A2A.rpc(r, client: $0, mcp: mcp) }
        case ("GET", "/a2a"): return Response(status: 405, headers: ["Allow": "POST"], body: Data())
        case ("GET", "/.well-known/oauth-authorization-server"), ("GET", "/.well-known/openid-configuration"):
            return .json(["issuer": J(issuer), "authorization_endpoint": J(issuer + "/authorize"), "token_endpoint": J(issuer + "/token"),
                          "registration_endpoint": J(issuer + "/register"), "response_types_supported": ["code"],
                          "grant_types_supported": ["authorization_code", "refresh_token"], "code_challenge_methods_supported": ["S256"],
                          "token_endpoint_auth_methods_supported": ["none"], "scopes_supported": ["studio"]])
        case ("POST", "/register"): return register(r)
        case ("GET", "/authorize"): return authorizePage(r.query)
        case ("POST", "/authorize"): return authorizeSubmit(form(r.body))
        case ("POST", "/token"): return token(form(r.body))
        case ("POST", "/mcp"): return mcpCall(r, issuer: issuer, mcp: mcp)
        case ("GET", "/mcp"), ("DELETE", "/mcp"): return Response(status: 405, headers: ["Allow": "POST"], body: Data())
        case ("GET", "/"): return .html(page("Azarga", "<p>This is the remote endpoint for Azarga. Add <code>\(esc(issuer))/mcp</code> as a connector in ChatGPT; A2A agents start from <code>\(esc(issuer))/.well-known/agent-card.json</code>.</p>"))
        default: return .json(["error": "not found"], 404)
        }
    }

    static func register(_ r: Request) -> Response {
        guard let j = JSON.parse(String(decoding: r.body, as: UTF8.self)) else { return .oauthError("invalid_client_metadata", "body must be JSON") }
        let uris = j["redirect_uris"].strings
        guard (1...10).contains(uris.count), uris.allSatisfy({ u in
            guard u.utf8.count <= 2_000, let c = URLComponents(string: u), let h = c.host else { return false }
            return c.scheme == "https" || (c.scheme == "http" && ["localhost", "127.0.0.1"].contains(h))
        }) else { return .oauthError("invalid_redirect_uri", "redirect_uris must be 1 to 10 https addresses") }
        let id = "c_" + randomHex(12), name = (j["client_name"].str ?? "chat app").cut(60)
        return answer { s in
            prune(&s)
            if s["clients"].obj.count >= 20 { return .oauthError("invalid_client_metadata", "too many registered clients; revoke some in the Studio app") }
            s["clients"][id] = ["name": J(name), "redirect_uris": J(uris), "created": .double(now())]
            _ = try? DB.audit("remote.register", ["client": J(id), "name": J(name)])
            return .json(["client_id": J(id), "client_name": J(name), "redirect_uris": J(uris), "token_endpoint_auth_method": "none",
                          "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"], "client_id_issued_at": .int(Int(now()))], 201)
        }
    }

    static func authorizePage(_ q: [String: String]) -> Response {
        var shown: (code: String, client: String)?
        let page = answer { s in
            prune(&s)
            let cid = q["client_id"] ?? "", uri = q["redirect_uri"] ?? ""
            guard let c = s["clients"].obj[cid] else { return .html(page("Sign-in failed", "<p>Unknown app. Remove the connector and add it again.</p>"), 400) }
            guard c["redirect_uris"].strings.contains(uri) else { return .html(page("Sign-in failed", "<p>The return address is not registered for this app.</p>"), 400) }
            guard q["response_type"] == "code", let ch = q["code_challenge"], !ch.isEmpty, (q["code_challenge_method"] ?? "S256") == "S256" else {
                return .redirect(addParams(uri, [("error", "invalid_request"), ("error_description", "PKCE S256 required"), ("state", q["state"] ?? "")]))
            }
            if s["pending"].obj.count >= 10 { return .html(page("Too many sign-ins", "<p>Several sign-ins are already waiting. Try again in a few minutes.</p>"), 429) }
            let login = "l_" + randomHex(16), code = pairCode()
            s["pending"][login] = ["client": J(cid), "redirect_uri": J(uri), "challenge": J(ch), "state": J(q["state"] ?? ""), "code": J(code),
                                   "tries": 0, "exp": .double(now() + loginTTL)]
            shown = (code, c["name"].s)
            return codePage(login, c["name"].s)
        }
        if let shown, page.status == 200 { announce(shown.code, shown.client) }     // slow, so outside the transaction
        return page
    }

    /// The page with the code form. Browsers hold the redirect that answers a form, and the ones after it, to the page's `form-action`:
    /// with 'self' alone Chrome and Safari stayed on this page after the right code. So it lets through what `register` accepts.
    static func codePage(_ login: String, _ client: String, _ err: String = "") -> Response {
        var r = Response.html(codeForm(login, client, err), err.isEmpty ? 200 : 403)
        r.headers["Content-Security-Policy"] = r.headers["Content-Security-Policy"]?
            .replacingOccurrences(of: "form-action 'self'", with: "form-action 'self' https: http://localhost:* http://127.0.0.1:*")
        return r
    }

    static func codeForm(_ login: String, _ client: String, _ err: String) -> String {
        page("Sign in to Azarga", """
        <p><b>\(esc(client))</b> wants to control your studio, including digest-bound release, signing and upload approvals.</p>
        <p>Enter the 6-digit code shown in the <b>Azarga</b> app on your Mac (Remote access) or in its notification.</p>
        \(err.isEmpty ? "" : "<p class=err>\(esc(err))</p>")
        <form method=post action="/authorize"><input type=hidden name=login value="\(esc(login))">
        <input name=code inputmode=numeric autocomplete=one-time-code pattern="[0-9]{6}" maxlength=6 required autofocus placeholder="000000">
        <button name=decision value=allow>Allow</button> <button name=decision value=deny class=sec formnovalidate>Deny</button></form>
        """)
    }

    static func page(_ title: String, _ body: String) -> String {
        """
        <!doctype html><html><head><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><title>\(esc(title))</title>
        <style>body{background:#131314;color:#e3e3e3;font:16px -apple-system,system-ui,sans-serif;max-width:440px;margin:12vh auto;padding:0 16px}
        h1{font-weight:500;background:linear-gradient(90deg,#8ab4f8,#c58af9);-webkit-background-clip:text;color:transparent}
        input{font-size:28px;letter-spacing:8px;width:100%;box-sizing:border-box;padding:12px;border-radius:14px;border:1px solid #3c4043;background:#1e1f20;color:#e3e3e3;margin:8px 0 16px}
        button{font-size:15px;padding:10px 22px;border-radius:999px;border:0;background:#8ab4f8;color:#062e6f;font-weight:600}
        .sec{background:#282a2c;color:#e3e3e3}.err{color:#f28b82}code{color:#8ab4f8}</style></head>
        <body><h1>\(esc(title))</h1>\(body)</body></html>
        """
    }

    static func authorizeSubmit(_ f: [String: String]) -> Response {
        answer { s in
            prune(&s)
            let login = f["login"] ?? ""
            guard var p = s["pending"].obj[login] else { return .html(page("Sign-in expired", "<p>Start the connection again from ChatGPT.</p>"), 400) }
            let uri = p["redirect_uri"].s, state = p["state"].s, client = s["clients"][p["client"].s]["name"].s
            if f["decision"] == "deny" {
                s["pending"] = .object(s["pending"].obj.filter { $0.key != login })
                return .redirect(addParams(uri, [("error", "access_denied"), ("state", state)]))
            }
            if s["fails"].arr.count >= 20 { return .html(page("Too many attempts", "<p>Sign-in is locked for an hour. Try again later.</p>"), 429) }
            guard let code = f["code"], sameDigest(code, p["code"].s) else {
                p["tries"] = .int(p["tries"].int + 1)
                s["fails"] = J(s["fails"].arr + [.double(now())])
                if p["tries"].int >= 5 { s["pending"] = .object(s["pending"].obj.filter { $0.key != login }) } else { s["pending"][login] = p }
                _ = try? DB.audit("remote.signin_failed", ["client": p["client"]])
                return p["tries"].int >= 5 ? .html(page("Sign-in failed", "<p>Too many wrong codes. Start the connection again from ChatGPT.</p>"), 403)
                    : codePage(login, client, "That code is not right. \(5 - p["tries"].int) tries left.")
            }
            s["pending"] = .object(s["pending"].obj.filter { $0.key != login })
            let auth = randomHex(24)
            s["codes"][sha256Hex(auth)] = ["client": p["client"], "redirect_uri": J(uri), "challenge": p["challenge"], "exp": .double(now() + 120)]
            _ = try? DB.audit("remote.signin", ["client": p["client"]])
            return .redirect(addParams(uri, [("code", auth), ("state", state)]))
        }
    }

    static func token(_ f: [String: String]) -> Response {
        answer { s in
            prune(&s)
            let cid = f["client_id"] ?? ""
            var client = ""
            switch f["grant_type"] ?? "" {
            case "authorization_code":
                let h = sha256Hex(f["code"] ?? "")
                guard let c = s["codes"].obj[h] else { return .oauthError("invalid_grant", "unknown or expired code") }
                s["codes"] = .object(s["codes"].obj.filter { $0.key != h })                     // single use
                guard c["client"].s == cid, c["redirect_uri"].s == (f["redirect_uri"] ?? c["redirect_uri"].s) else {
                    return .oauthError("invalid_grant", "client or redirect_uri mismatch")
                }
                let verifier = f["code_verifier"] ?? ""
                guard b64url(Data(SHA256.hash(data: Data(verifier.utf8)))) == c["challenge"].s else { return .oauthError("invalid_grant", "PKCE verification failed") }
                client = cid
            case "refresh_token":
                let h = sha256Hex(f["refresh_token"] ?? "")
                if let used = s["tokens"].obj[h], used["kind"].s == "used" {                      // a rotated token came back: assume theft, sign the app out
                    s["tokens"] = .object(s["tokens"].obj.filter { $0.value["client"].s != used["client"].s })
                    _ = try? DB.audit("remote.refresh_reuse", ["client": used["client"]])
                    return .oauthError("invalid_grant", "refresh token was already used; sign in again")
                }
                guard let t = s["tokens"].obj[h], t["kind"].s == "refresh", cid.isEmpty || t["client"].s == cid else { return .oauthError("invalid_grant", "unknown or expired refresh token") }
                s["tokens"][h]["kind"] = "used"                                                  // rotate; kept until expiry to detect reuse
                client = t["client"].s
            default: return .oauthError("unsupported_grant_type", "use authorization_code or refresh_token")
            }
            guard s["clients"].obj[client] != nil else { return .oauthError("invalid_client", "client was revoked") }
            let access = randomHex(32), refresh = randomHex(32)
            s["tokens"][sha256Hex(access)] = ["client": J(client), "kind": "access", "exp": .double(now() + accessTTL)]
            s["tokens"][sha256Hex(refresh)] = ["client": J(client), "kind": "refresh", "exp": .double(now() + refreshTTL)]
            return .json(["access_token": J(access), "token_type": "Bearer", "expires_in": .int(Int(accessTTL)), "refresh_token": J(refresh), "scope": "studio"])
        }
    }

    static func mcpCall(_ r: Request, issuer: String, mcp: OwnerMCP) -> Response { signedIn(r, issuer) { _ in mcp.rpc.http(r) } }

    static func unauthorized(_ issuer: String, _ resource: String = "") -> Response {
        .json(["error": "invalid_token"], 401, ["WWW-Authenticate": "Bearer resource_metadata=\"\(issuer)/.well-known/oauth-protected-resource\(resource)\""])
    }

    /// Let `serve` answer the client that sent the request. An app that gets 401 drops its sign-in, so a database that does not
    /// answer is a 503: it says nothing about the token.
    static func signedIn(_ r: Request, _ issuer: String, _ resource: String = "", _ serve: (String) -> Response) -> Response {
        do { return try client(r).map(serve) ?? unauthorized(issuer, resource) } catch { return noDatabase() }
    }

    /// The signed-in client a bearer token belongs to (nil: missing, expired or revoked). Throws when the database cannot be read.
    static func client(_ r: Request) throws -> String? {
        let auth = r.headers["authorization"] ?? ""
        let tok = auth.lowercased().hasPrefix("bearer ") ? String(auth.dropFirst(7)).trimmed : ""
        let h = sha256Hex(tok)
        func holder(_ s: JSON) -> String? {
            guard !tok.isEmpty, let t = s["tokens"].obj[h], t["kind"].s == "access", t["exp"].dbl > now(), s["clients"].obj[t["client"].s] != nil else { return nil }
            return t["client"].s
        }
        guard try holder(DB.kvGet(key)) != nil else { return nil }           // a stranger never takes the write lock
        let used = try? change { s -> String? in
            guard let c = holder(s) else { return nil }                      // revoked since the line above
            s["clients"][c]["last_used"] = .double(now())
            return c
        }
        return try used ?? holder(DB.kvGet(key))                             // the time of use could not be stored: the token still counts
    }

    /// OAuth-authenticated JSON API for the app's owner actions.
    static func apiCall(_ r: Request, issuer: String, mcp: OwnerMCP, action: String?) -> Response {
        signedIn(r, issuer) { _ in api(r, mcp: mcp, action: action) }
    }

    static func api(_ r: Request, mcp: OwnerMCP, action: String?) -> Response {
        if action == nil {
            guard r.method == "GET" else { return Response(status: 405, headers: ["Allow": "GET"], body: Data()) }
            do { return .json(withoutCodes(try AppState.state())) } catch { return .json(["error": "state unavailable"], 500) }
        }
        if action == "" {
            guard r.method == "GET" else { return Response(status: 405, headers: ["Allow": "GET"], body: Data()) }
            return .json(["actions": mcp.catalogue(), "approval_note": "Approvals are digest-bound and audited to the authenticated remote caller."])
        }
        guard r.method == "POST" else { return Response(status: 405, headers: ["Allow": "POST"], body: Data()) }
        let args = r.body.isEmpty ? JSON.object([:]) : (JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? .null)
        guard !args.isNull else { return .json(["error": "body must be JSON"], 400) }
        let output = mcp.call(action!, args)
        return .json(["ok": .bool(output.hasPrefix("OK")), "output": J(output)], output.hasPrefix("OK") ? 200 : 400)
    }

    /// The app's state without the codes that let another app or a phone in: only the Mac shows those.
    static func withoutCodes(_ state: JSON) -> JSON {
        var s = state
        s["remote"]["pending"] = .array(s["remote"]["pending"].arr.map { var p = $0; p["code"] = ""; return p })
        s["chat"]["pair_code"] = ""
        return s
    }

    // ---------------------------------------------------------------- server + tunnel

    public static func cloudflared() -> String? {
        ["/opt/homebrew/bin/cloudflared", "/usr/local/bin/cloudflared"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Serve on 127.0.0.1:port and open the tunnel; blocks until SIGTERM/SIGINT. Prints the public URL when known. Why it could not start, or
    /// ended by itself, stays in `status()`: the window starts it in the background, where nobody sees what it prints.
    public static func run(port: UInt16 = defaultPort, tunnel: String? = nil, hostname: String? = nil, log: @escaping (String) -> Void = { print($0) }) throws {
        if let why = barred() { throw StudioError.value(why) }
        let st = try status()
        if st["running"].truthy { throw StudioError.value("remote access is already running (\(st["url"].s))") }
        do { try start(port: port, tunnel: tunnel, hostname: hostname, log: log) } catch { ended("\(error)"); throw error }
    }

    /// Why this Mac may not be reached from outside, by `security.remote.allowed`, which an organisation can fix (Managed).
    static func barred() -> String? {
        Config.get("security.remote.allowed") == false ? "remote access is not allowed on this Mac (security.remote.allowed)" : nil
    }

    /// This process does not serve remote access any more: because of `why`, or "" when the owner stopped it.
    private static func ended(_ why: String) {
        _ = try? change { s in
            if s["pid"].int == Int(getpid()) { s["pid"] = 0; s["base"] = "" }
            s["ended"] = J(why)
        }
    }

    private static func start(port: UInt16, tunnel: String?, hostname: String?, log: @escaping (String) -> Void) throws {
        guard let cf = cloudflared() else { throw StudioError.value("cloudflared is not installed: run `brew install cloudflared`") }
        if (tunnel == nil) != (hostname == nil) { throw StudioError.value("a named tunnel needs both --tunnel and --hostname") }
        try change { s in
            StoredProcess.remember(getpid(), in: &s)
            s["base"] = J(hostname.map { "https://\($0)" } ?? "")
            s["tunnel"] = J(tunnel ?? "quick")
            s["ended"] = ""
        }

        let q = DispatchQueue(label: "studio-remote")
        A2A.recover()
        let mcp = OwnerMCP(actor: "remote")
        let listener: HTTPListener
        do {
            listener = try HTTPServer.listen(port: port, queue: q) { req in serve(req, mcp: mcp) }
        } catch {
            throw StudioError.value("cannot listen on 127.0.0.1:\(port): \(error); try `studio remote start --port N`")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cf)
        proc.arguments = tunnel.map { ["tunnel", "--no-autoupdate", "run", "--url", "http://127.0.0.1:\(port)", $0] }
            ?? ["tunnel", "--no-autoupdate", "--url", "http://127.0.0.1:\(port)"]
        let pipe = Pipe(), said = LastLine()
        proc.standardError = pipe
        proc.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { fh in
            let data = fh.availableData
            if data.isEmpty { fh.readabilityHandler = nil; try? fh.close(); return }  // EOF: stop spinning, release the fd
            let text = String(decoding: data, as: UTF8.self)
            said.read(text)
            if hostname == nil, let r = text.range(of: #"https://[a-z0-9-]+\.trycloudflare\.com"#, options: .regularExpression) {
                let url = String(text[r])
                q.async { publish(url, log: log) }
            }
        }
        try proc.run()
        if let h = hostname { log("OK: studio reachable at https://\(h)/mcp") }
        _ = try? DB.audit("remote.start", ["tunnel": J(tunnel ?? "quick"), "port": .int(Int(port))])

        func stop(_ why: String) {
            proc.terminate()
            listener.cancel()
            ended(why)
            _ = try? DB.audit("remote.stop", why.isEmpty ? [:] : ["why": J(why)])
            exit(why.isEmpty ? 0 : 1)
        }
        var sources: [DispatchSourceSignal] = []
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: q)
            src.setEventHandler { stop("") }
            src.resume()
            sources.append(src)
        }
        let watch = DispatchSource.makeTimerSource(queue: q)
        watch.schedule(deadline: .now() + 30, repeating: 30)
        watch.setEventHandler { if let why = barred() { stop(why) } }
        watch.resume()
        proc.terminationHandler = { p in
            q.asyncAfter(deadline: .now() + 0.3) {               // what it said last may still be on its way
                let why = "cloudflared stopped (exit \(p.terminationStatus))" + (said.text.isEmpty ? "" : ": \(said.text)")
                log("FAIL: \(why)")
                stop(why)
            }
        }
        withExtendedLifetime(sources) { dispatchMain() }
    }
}

/// The last thing a program said that was not just information: usually why it ended.
final class LastLine {
    private let lock = NSLock()
    private var line = ""
    var text: String { lock.lock(); defer { lock.unlock() }; return line }

    func read(_ chunk: String) {
        guard let l = chunk.components(separatedBy: "\n").map(\.trimmed).last(where: { !$0.isEmpty && !$0.contains(" INF ") }) else { return }
        lock.lock(); defer { lock.unlock() }
        line = l.replacingOccurrences(of: #"^\S+Z (ERR|WRN|FTL) "#, with: "", options: .regularExpression).cut(300)
    }
}

extension HTTPResponse {
    static func oauthError(_ e: String, _ d: String, _ status: Int = 400) -> HTTPResponse { json(["error": J(e), "error_description": J(d)], status) }
}
