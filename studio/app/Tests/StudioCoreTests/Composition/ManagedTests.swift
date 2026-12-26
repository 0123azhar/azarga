// Settings that an organisation fixes with a configuration profile, and the audit log as a file for its log collector.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class ManagedTests: Base {
    private func profile(_ settings: Any?) { Managed.read = { settings } }

    func testAProfileStandsOverTheOwnersSettingsAndGoesWithoutATrace() throws {
        try Config.set("tick_s", 7)
        try Config.set("security.remote.approvals", true)
        profile(["tick_s": 9, "security.remote.approvals": false, "notify": ["ntfy": ["server": "https://ntfy.example.com"]]] as [String: Any])
        XCTAssertEqual(Config.get("tick_s"), 9)
        XCTAssertEqual(Config.get("security.remote.approvals"), false)
        XCTAssertEqual(Config.get("notify.ntfy.server"), "https://ntfy.example.com", "a group in a group is the same as the dotted name")
        XCTAssertEqual(Config.get("notify.ntfy.topic"), Config.defaults().at("notify.ntfy.topic"), "what the profile leaves out stays")
        XCTAssertEqual(Config.load()["tick_s"], 9)
        profile(nil)
        XCTAssertEqual(Config.get("tick_s"), 7)
        XCTAssertEqual(Config.get("security.remote.approvals"), true)
    }

    func testWhatAProfileFixesCannotBeChangedHere() throws {
        profile(["security.remote.approvals": false, "notify": ["ntfy": ["server": "https://ntfy.example.com"]]] as [String: Any])
        let before = Files.read(Files.join(Config.home(), "config.json"))
        for path in ["security.remote.approvals", "security.remote", "security", "notify.ntfy.server", "notify.ntfy", "security.remote.approvals.x"] {
            XCTAssertThrowsError(try Config.set(path, true), path) { XCTAssertTrue("\($0)".contains("your organisation manages the setting \(path)"), "\($0)") }
            XCTAssertThrowsError(try Config.unset(path), path)
        }
        XCTAssertEqual(Files.read(Files.join(Config.home(), "config.json")), before, "nothing was stored either")
        let said = AppState.change("Remote approvals allowed") { try Config.set("security.remote.approvals", true) }
        XCTAssertTrue(!said["ok"].truthy && said["message"].s.contains("your organisation manages"), said.dump())
        try Config.set("security.remote.diagnostics", true)                 // beside a fixed one
        try Config.set("notify.ntfy.topic", "mine")
        XCTAssertEqual(Config.get("security.remote.diagnostics"), true)
    }

    /// Emptying or breaking the own settings file must not be a way out of the organisation's.
    func testAProfileHoldsWhenTheOwnersFileIsDamagedOrGone() throws {
        profile(["terminal.sandbox": true, "security.remote.allowed": false] as [String: Any])
        let f = Files.join(Config.home(), "config.json")
        try Files.write(f, "{\"terminal\": {\"sandbox\": false}")
        XCTAssertEqual(Config.get("security.remote.allowed"), false)
        try Files.write(f, "{\"terminal\": {\"sandbox\": false}, \"security\": {\"remote\": {\"allowed\": true}}}")
        XCTAssertEqual(Config.get("terminal.sandbox"), true)
        XCTAssertEqual(Config.get("security.remote.allowed"), false)
        try FileManager.default.removeItem(atPath: f)
        XCTAssertEqual(Config.get("security.remote.allowed"), false)
    }

    /// Not to follow a rule in silence would be the worst: no work starts, and the checkup says why.
    func testAProfileThatCannotBeReadStopsTheWork() throws {
        for wrong in ["a text", ["one", "two"], ["since": Date()], ["key": Data([1, 2])]] as [Any] {
            profile(wrong)
            XCTAssertTrue(Config.damage()?.contains("your organisation") == true, "\(wrong)")
            XCTAssertThrowsError(try Config.set("tick_s", 3), "\(wrong)")
            let row = try XCTUnwrap(Security.checkup().first { $0["id"].s == "managed" })
            XCTAssertEqual(row["state"].s, "bad")
        }
        profile(nil)
        XCTAssertNil(Config.damage())
        XCTAssertNil(Security.checkup().first { $0["id"].s == "managed" })
    }

    func testTheCheckupAndTheCommandShowWhatIsFixedAndASlipOfThePen() throws {
        profile(["security.remote.aproved": false, "updates": false, "providers.work.enabled": false] as [String: Any])
        XCTAssertEqual(Managed.unknown(), ["security.remote.aproved"])
        let row = try XCTUnwrap(Security.checkup().first { $0["id"].s == "managed" })
        XCTAssertTrue(row["state"].s == "warn" && row["detail"].s.contains("security.remote.aproved") && row["detail"].s.contains("updates: false"), row.dump())
        let out = CLI.main(["managed"])
        XCTAssertTrue(out.code != 0 && out.out.hasPrefix("FAIL: your organisation manages 3 settings") && out.out.contains("does not know this name"), out.out)
        profile(["updates": false] as [String: Any])
        XCTAssertTrue(CLI.main(["managed"]).out.hasPrefix("OK: your organisation manages 1 setting\nupdates: false"))
        XCTAssertFalse(Components.isOn("updates"))
        XCTAssertThrowsError(try Components.set("updates", on: true))
        profile(nil)
        XCTAssertEqual(CLI.main(["managed"]).out, "OK: no organisation manages the settings on this Mac\n")
    }

    func testOnlyTheAgentsAndThePaymentThatAreAllowedRun() throws {
        for p in ["claude", "codex"] { try Config.set("providers.\(p).sim", .null); try Config.set("providers.\(p).enabled", true) }
        XCTAssertEqual(Providers.names(), ["claude", "codex"])
        profile(["security.providers": ["claude"]] as [String: Any])
        XCTAssertEqual(Providers.names(), ["claude"])
        XCTAssertThrowsError(try Models.onboard("codex")) { XCTAssertTrue("\($0)".contains("only these agents on this Mac: claude"), "\($0)") }
        XCTAssertThrowsError(try Models.addProvider("mine", adapter: "claude", bin: "/bin/ls", models: ["a", "b", "c"]), "another name for it is no way around")
        let codex = try XCTUnwrap(Connections.agents().first { $0["id"].s == "codex" })
        XCTAssertTrue(codex["trouble"]["say"].s.contains("Your organisation allows only these agents"), codex.dump())
        profile(["security.sign_in": "key"] as [String: Any])
        XCTAssertEqual(Providers.names(), [], "both run on a plan")
        XCTAssertThrowsError(try Accounts.usePlan("claude")) { XCTAssertTrue("\($0)".contains("only on an API key"), "\($0)") }
        profile(["security.sign_in": "plan"] as [String: Any])
        XCTAssertEqual(Providers.names(), ["claude", "codex"])
        XCTAssertThrowsError(try Accounts.use(key: "sk-ant-0123456789", for: "claude")) { XCTAssertTrue("\($0)".contains("only on a subscription"), "\($0)") }
        try Config.set("providers.claude.sim", ["data": [:]])
        profile(["security.sign_in": "key", "security.providers": ["codex"]] as [String: Any])
        XCTAssertEqual(Providers.names(), ["claude"], "a simulated agent uses nobody's service")
    }

    func testRemoteAccessAndPhoneChatStayOffWhereTheyAreNotAllowed() throws {
        profile(["security.remote.allowed": false, "security.phone.allowed": false] as [String: Any])
        XCTAssertThrowsError(try Remote.run()) { XCTAssertTrue("\($0)".contains("remote access is not allowed"), "\($0)") }
        let r = Remote.serve(Remote.Request(method: "GET", path: "/.well-known/oauth-protected-resource"), mcp: OwnerMCP(actor: "remote"))
        XCTAssertEqual(r.status, 403, "one that runs already when the profile arrives")
        XCTAssertThrowsError(try ChatBot.start()) { XCTAssertTrue("\($0)".contains("phone chat is not allowed"), "\($0)") }
        XCTAssertEqual(try ChatBot.handle(["message": ["text": "/status", "chat": ["id": 1], "from": ["id": 1]]]), [])
        XCTAssertEqual(Security.checkup().first { $0["id"].s == "remote" }?["title"].s, "Remote access is not allowed")
    }

    /// An administrator starts from this file, so each name in it has to be one that the studio reads.
    func testTheExampleIsAProfileWithNamesThatExist() throws {
        let f = Files.join(tmp, "Azarga.mobileconfig")
        XCTAssertEqual(CLI.main(["managed", "--example", f]).code, 0)
        XCTAssertNotEqual(CLI.main(["managed", "--example", f]).code, 0, "a file that is there is not replaced")
        let all = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: f)), format: nil) as? [String: Any])
        let payload = try XCTUnwrap((all["PayloadContent"] as? [[String: Any]])?.first)
        XCTAssertEqual(payload["PayloadType"] as? String, Managed.domain)
        XCTAssertNotEqual(payload["PayloadUUID"] as? String, all["PayloadUUID"] as? String)
        profile(payload[Managed.key])
        XCTAssertEqual(Managed.rows().map(\.name), Managed.strict.map(\.name).sorted())
        XCTAssertEqual(Managed.unknown(), [])
        XCTAssertEqual(Config.get("security.providers"), ["claude", "codex"])
        XCTAssertEqual(Config.get("terminal.sandbox"), true)
        XCTAssertNil(Config.damage())
    }

    /// `defaults write` is open to everyone, so only what a profile forces counts.
    func testWhatSomebodyWroteThemselvesIsNoProfile() {
        let domain = "io.github.0123azhar.azarga.test-\(randomHex(6))" as CFString
        CFPreferencesSetAppValue("Settings" as CFString, ["updates": false] as CFDictionary, domain)
        defer { CFPreferencesSetAppValue("Settings" as CFString, nil, domain); CFPreferencesAppSynchronize(domain) }
        XCTAssertNotNil(CFPreferencesCopyAppValue("Settings" as CFString, domain))
        XCTAssertNil(Managed.forced("Settings", domain as String))
    }
}

final class AuditLogTests: Base {
    private var file: String { Files.join(tmp, "logs", "audit.jsonl") }
    private func seqs() -> [Int] { (Files.read(file) ?? "").split(separator: "\n").map { JSON.parse(String($0))?["seq"].int ?? -1 } }

    func testTheFileHasEveryEntryOnceAndItsChainCanBeCheckedAgain() throws {
        for i in 1 ... 1203 { try DB.audit("test.entry", actor: "owner", ref: "r\(i)", ["n": .int(i), "text": "a\nb ü"]) }
        let all = try DB.one("SELECT COUNT(*) n FROM audit")!["n"].int
        XCTAssertEqual(try AuditLog.export(to: file), all)
        XCTAssertEqual(try AuditLog.export(to: file), 0)
        try DB.audit("test.last")
        XCTAssertEqual(try AuditLog.export(to: file), 1)
        XCTAssertEqual(seqs(), Array(1 ... all + 1))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
        var prev = String(repeating: "0", count: 64)
        for l in Files.read(file)!.split(separator: "\n") {
            let r = try XCTUnwrap(JSON.parse(String(l)))
            XCTAssertEqual(r["prev_hash"].s, prev)
            XCTAssertEqual(r["hash"].s, sha256Hex(prev + DB.auditBody(r["ts"], r["actor"], r["event"], r["project"], r["work_id"], r["ref"], r["data"])))
            XCTAssertTrue(r["time"].s.hasSuffix("Z"), r["time"].s)
            prev = r["hash"].s
        }
    }

    func testAnExportGoesOnAfterACutLineAndAfterTheCollectorMovedTheFile() throws {
        for i in 1 ... 5 { try DB.audit("test.entry", ["n": .int(i)]) }
        let n = try AuditLog.export(to: file)
        let h = try XCTUnwrap(FileHandle(forWritingAtPath: file))
        try h.truncate(atOffset: h.seekToEnd() - 20)                             // the disk was full, or the Mac lost its power
        try h.close()
        XCTAssertEqual(try AuditLog.export(to: file), 1)
        XCTAssertEqual(seqs(), Array(1 ... n))
        try FileManager.default.moveItem(atPath: file, toPath: file + ".1")      // rotated
        XCTAssertEqual(try AuditLog.export(to: file), 0)
        try DB.audit("test.new")
        XCTAssertEqual(try AuditLog.export(to: file), 1)
        XCTAssertEqual(seqs(), [n + 1])
        try FileManager.default.removeItem(atPath: file)
        XCTAssertEqual(try AuditLog.export(to: file, all: true), n + 1)
    }

    func testAnotherFileIsLeftAsItIs() throws {
        try DB.audit("test.entry")
        for text in ["my notes\n", "no line end", "{\"settings\": 1}", "{", "{\"a\": 1}\n", "{\"seq\": 1, \"hash\": \"of another studio\"}\n"] {
            try Files.write(file, text)
            XCTAssertThrowsError(try AuditLog.export(to: file), text)
            XCTAssertEqual(Files.read(file), text)
        }
    }

    func testTheStudioKeepsTheFileItIsToldAndSaysWhenItCannot() throws {
        AuditLog.keepUp()
        XCTAssertNil(AuditLog.check())
        try Config.set("security.audit_file", J(file))
        XCTAssertEqual(AuditLog.check()?.state, "warn")
        try Scheduler.housekeeping()
        XCTAssertEqual(AuditLog.check()?.state, "ok", AuditLog.check()?.detail ?? "")
        let n = seqs().count
        try DB.audit("test.entry")
        AuditLog.keepUp()
        XCTAssertEqual(seqs().count, n, "once a minute")
        try DB.kvChange(AuditLog.key) { s in for p in s.obj.keys { s[p] = ["seq": s[p]["seq"], "at": 1] } }
        AuditLog.keepUp()
        XCTAssertEqual(seqs().count, n + 1)
        let blocked = Files.join(tmp, "a-file")
        try Files.write(blocked, "x")
        try Config.set("security.audit_file", J(Files.join(blocked, "audit.jsonl")))
        AuditLog.keepUp()
        XCTAssertEqual(AuditLog.check()?.state, "bad")
        XCTAssertTrue(Security.checkup().contains { $0["id"].s == "audit_file" && $0["state"].s == "bad" })
    }
}
