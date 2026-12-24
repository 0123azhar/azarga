// Security hardening: response headers, Host check, refresh-token reuse, remote approval switch, private data files, checkup.
@_spi(Internal) import SwilChainCore
import CryptoKit
import Foundation
@testable import StudioCore
import XCTest

final class SecurityTests: Base {
    let base = "https://demo.trycloudflare.com", redirect = "https://chatgpt.com/cb", verifier = "v-0123456789-abcdefghij-0123456789-abcdefghij"
    lazy var mcp = OwnerMCP(actor: "remote")
    var shown: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = try project()
        Remote.announce = { [unowned self] code, _ in shown.append(code) }
    }

    func call(_ m: String, _ path: String, query: [String: String] = [:], form: [String: String] = [:], json: JSON? = nil,
              headers: [String: String] = [:]) -> Remote.Response {
        let body = json.map { Data($0.dump().utf8) }
            ?? Data(form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }.joined(separator: "&").utf8)
        return Remote.handle(.init(method: m, path: path, query: query, headers: headers, body: body), base: base, mcp: mcp)
    }
    func j(_ r: Remote.Response) -> JSON { JSON.parse(String(decoding: r.body, as: UTF8.self)) ?? .null }

    func tokens() -> JSON {
        let cid = j(call("POST", "/register", json: ["client_name": "ChatGPT", "redirect_uris": [J(redirect)]]))["client_id"].s
        let challenge = Remote.b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let page = String(decoding: call("GET", "/authorize", query: ["response_type": "code", "client_id": cid, "redirect_uri": redirect,
                                                                      "code_challenge": challenge, "state": "s"]).body, as: UTF8.self)
        let login = String(page.components(separatedBy: "name=login value=\"")[1].prefix { $0 != "\"" })
        let r = call("POST", "/authorize", form: ["login": login, "code": shown.last!, "decision": "allow"])
        let code = URLComponents(string: r.headers["Location"]!)!.queryItems!.first { $0.name == "code" }!.value!
        return j(call("POST", "/token", form: ["grant_type": "authorization_code", "code": code, "client_id": cid, "code_verifier": verifier]))
    }

    func testEveryAnswerCarriesSecurityHeadersAndForeignHostsAreRefused() {
        let r = call("GET", "/", headers: ["host": "demo.trycloudflare.com"])
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.headers["X-Frame-Options"], "DENY")
        XCTAssertEqual(r.headers["X-Content-Type-Options"], "nosniff")
        XCTAssertTrue(r.headers["Content-Security-Policy"]!.contains("frame-ancestors 'none'"))
        XCTAssertEqual(call("GET", "/", headers: ["host": "127.0.0.1:8797"]).status, 200)
        let evil = call("GET", "/", headers: ["host": "evil.example"])
        XCTAssertEqual(evil.status, 421)
        XCTAssertEqual(evil.headers["X-Frame-Options"], "DENY")
    }

    func testReusedRefreshTokenSignsTheAppOut() throws {
        let first = tokens()
        let second = j(call("POST", "/token", form: ["grant_type": "refresh_token", "refresh_token": first["refresh_token"].s]))
        XCTAssertFalse(second["access_token"].s.isEmpty)
        XCTAssertEqual(call("GET", "/api/v1/actions", headers: ["authorization": "Bearer \(second["access_token"].s)"]).status, 200)
        XCTAssertEqual(call("POST", "/token", form: ["grant_type": "refresh_token", "refresh_token": first["refresh_token"].s]).status, 400)   // replay
        XCTAssertEqual(call("GET", "/api/v1/actions", headers: ["authorization": "Bearer \(second["access_token"].s)"]).status, 401)
        XCTAssertEqual(call("POST", "/token", form: ["grant_type": "refresh_token", "refresh_token": second["refresh_token"].s]).status, 400)
        XCTAssertFalse(try Remote.status()["clients"].arr.contains { $0["signed_in"].truthy })
    }

    func testPendingSignInsAreCappedAndIdleRegistrationsExpire() throws {
        let cid = j(call("POST", "/register", json: ["redirect_uris": [J(redirect)]]))["client_id"].s
        let q = ["response_type": "code", "client_id": cid, "redirect_uri": redirect, "code_challenge": "c"]
        for _ in 0..<10 { XCTAssertEqual(call("GET", "/authorize", query: q).status, 200) }
        XCTAssertEqual(call("GET", "/authorize", query: q).status, 429)
        var s = try Remote.load()
        s["pending"] = [:]
        s["clients"][cid]["created"] = .double(now() - 2 * 86400)
        Remote.prune(&s)
        XCTAssertNil(s["clients"].obj[cid])
    }

    func testRemoteApprovalsCanBeTurnedOff() throws {
        try Config.set("security.remote.approvals", false)
        let out = mcp.call("decide", ["work": 1, "choice": J(Decide.approve)])
        XCTAssertTrue(out.hasPrefix("FAIL"), out)
    }

    func testDataIsOwnerOnlyAndCheckupReportsState() throws {
        _ = try DB.q("SELECT 1")
        try Config.set("security.desktop_control.enabled", true)
        XCTAssertEqual(Security.mode(Config.home()) & 0o077, 0)
        XCTAssertEqual(Security.mode(Config.dbPath()) & 0o077, 0)
        XCTAssertEqual(Security.mode(Files.join(Config.home(), "config.json")) & 0o077, 0)
        let rows = Security.checkup(verifyAudit: true)
        func state(_ id: String) -> String { rows.first { $0["id"].s == id }?["state"].s ?? "" }
        XCTAssertEqual(state("files"), "ok")
        XCTAssertEqual(state("audit"), "ok")
        XCTAssertEqual(state("desktop"), "warn")
        XCTAssertEqual(state("remote"), "ok")
        XCTAssertTrue(Security.events().contains { $0["event"].s == "security.change" && $0["detail"].s.contains("desktop_control") })
        chmod(Config.dbPath(), 0o644)
        XCTAssertEqual(Security.checkup().first?["state"].s, "bad")
        Security.hardenHome()
        XCTAssertEqual(Security.checkup().first?["state"].s, "ok")
    }
}

final class PrivacyTests: Base {
    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = try project()
        Privacy.showIndicator = false
        Privacy.onScreenApps = { [] }
    }

    func testDesktopAccessIsTimeBoxed() throws {
        try Config.set("security.desktop_control.enabled", true)
        XCTAssertTrue(Privacy.desktopEnabled())
        XCTAssertNotNil(Privacy.desktopExpires())
        try Config.set("security.desktop_control.enabled_at", .double(now() - 3601))
        XCTAssertFalse(Privacy.desktopEnabled())                                   // expired after the default hour: switched off, audited
        XCTAssertFalse(Config.get("security.desktop_control.enabled").truthy)
        XCTAssertTrue(Security.events().contains { $0["event"].s == "privacy.desktop_expired" })
        try Privacy.setSessionMinutes(0)
        try Config.set("security.desktop_control.enabled", true)
        XCTAssertNil(Privacy.desktopExpires())
        XCTAssertThrowsError(try Privacy.setSessionMinutes(7))
    }

    func testSessionStopAndProtectedApps() throws {
        try Config.set("security.desktop_control.enabled", true)
        XCTAssertNil(Privacy.session())
        try Privacy.use("app", "demo")
        try Privacy.use("desktop", "demo")
        try Privacy.use("app", "demo")
        XCTAssertEqual(Privacy.session()?["mode"].s, "desktop")                    // the wider mode sticks for the session
        XCTAssertEqual(try DB.q("SELECT 1 FROM audit WHERE event='privacy.screen_session'").count, 1)
        try Privacy.stop()
        XCTAssertNil(Privacy.session())
        XCTAssertFalse(Privacy.desktopEnabled())
        XCTAssertThrowsError(try Privacy.use("app", "demo"))
        XCTAssertTrue(CLI.main(["privacy"]).out.contains("paused until"))
        XCTAssertTrue(CLI.main(["privacy", "--resume"]).out.hasPrefix("OK"))
        Privacy.onScreenApps = { [("com.1password.1password", "1Password")] }
        XCTAssertThrowsError(try Privacy.use("app", "demo")) { XCTAssertTrue("\($0)".contains("1Password")) }
        try Privacy.protect("com.1password.1password", false)
        XCTAssertNoThrow(try Privacy.use("app", "demo"))
        XCTAssertThrowsError(try Privacy.protect("not a bundle", true))
    }

    func testDesktopScreenshotRetention() throws {
        let dir = Config.artifacts("demo", 1)
        let old = Files.join(dir, "desktop-old.png"), new = Files.join(dir, "desktop-new.png"), ui = Files.join(dir, "ui-old.png")
        for f in [old, new, ui] { try Files.write(f, "x") }
        for f in [old, ui] { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -2 * 86400)], ofItemAtPath: f) }
        XCTAssertEqual(Privacy.purgeScreenshots(), 1)
        XCTAssertTrue(Files.exists(new) && Files.exists(ui) && !Files.exists(old))  // app screenshots stay as test evidence
        Privacy.used(new)
        XCTAssertTrue(Files.exists(new))
        try Privacy.setKeepDays(0)
        XCTAssertFalse(Files.exists(new))
        try Files.write(new, "x")
        XCTAssertEqual(Privacy.purgeScreenshots(spare: 600), 0)                    // housekeeping leaves one that an agent is just getting
        _ = MCPServer.content("OK", new)
        XCTAssertFalse(Files.exists(new))                                          // delete after use
        XCTAssertEqual(Security.checkup().first { $0["id"].s == "screen" }?["state"].s, "ok")
    }
}
