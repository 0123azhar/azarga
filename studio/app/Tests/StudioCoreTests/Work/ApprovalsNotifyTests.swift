// Port of tests/test_approvals_notify.py: approvals, notifications, phone push, pop-up and the decision dialogs.
@_spi(Internal) import SwilChainCore
import Foundation
import Network
import XCTest
@testable import StudioCore

let SCOPE: JSON = ["bundle_id": "com.example.demo", "version": "1.0", "build": "7", "commit": "abc123", "metadata_revision": 2]

func scope(_ key: String, _ value: JSON) -> JSON {
    var s = SCOPE
    s[key] = value
    return s
}

func dash(_ code: String) -> String { "\(code.prefix(4))-\(code.suffix(4))" }

extension XCTestCase {
    func assertApproval<T>(_ body: @autoclosure () throws -> T, contains: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { e in
            guard case StudioError.approval(let msg) = e else { return XCTFail("\(e)", file: file, line: line) }
            XCTAssertTrue(contains.isEmpty || msg.contains(contains), msg, file: file, line: line)
        }
    }

    func dumpRows(_ sql: String) throws -> String { JSON.array(try DB.q(sql)).dump() }
}

final class ApprovalsTests: Base {
    var w = 0
    let me = NSUserName()

    override func setUpWithError() throws {
        try super.setUpWithError()
        w = try project()
        try DB.workSet(w, ["state": "waiting_approval"])
    }

    func ask() throws -> (String, String?) { try Approvals.request("demo", "upload", SCOPE, workId: w, summary: "Upload build 7") }

    func testCodeNeverStoredAndOnlyInLocalOutbox() throws {
        try Config.set("notify.channels", ["local", "claude-rc"])
        let (_, c) = try ask()
        let code = try XCTUnwrap(c)
        XCTAssertEqual(code.count, 8)
        let dump = try dumpRows("SELECT * FROM approvals") + dumpRows("SELECT * FROM notifications") + dumpRows("SELECT * FROM audit")
        XCTAssertFalse(dump.contains(code))
        XCTAssertFalse(dump.contains(dash(code)))
        XCTAssertTrue(try XCTUnwrap(Files.read(Notify.outboxPath())).contains(dash(code)))
        let mode = try FileManager.default.attributesOfItem(atPath: Notify.outboxPath())[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        XCTAssertFalse(JSON.array(try Notify.forAssistant()).dump().contains(code.prefix(4)))
        XCTAssertFalse(try Approvals.pending()[0].dump().lowercased().replacingOccurrences(of: "defer_consequence", with: "").contains("code"))
    }

    func testDedupeSameRequest() throws {
        let (a1, _) = try ask()
        let (a2, c2) = try ask()
        XCTAssertEqual(a1, a2); XCTAssertNil(c2)
        XCTAssertNotEqual(a1, try Approvals.request("demo", "upload", scope("build", "8"), workId: w).0)
    }

    func testRespondIdentitySingleUseAndRequeue() throws {
        let (aid, c) = try ask()
        let code = try XCTUnwrap(c)
        assertApproval(try Approvals.respond(code, "approve", "mallory"))
        XCTAssertEqual(try Approvals.respond(code.lowercased(), "approve", me)["state"].s, "approved")
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued")
        let row = try XCTUnwrap(DB.one("SELECT * FROM approvals WHERE id=?", aid))
        XCTAssertEqual(row["decided_by"].s, me); XCTAssertEqual(row["decision_channel"].s, "local")
        assertApproval(try Approvals.respond(code, "approve", me))                    // single use
    }

    /// A late answer put a cancelled item back in the queue: it went on to the upload.
    func testCancellingWithdrawsTheRequest() throws {
        let (aid, c) = try ask(), code = try XCTUnwrap(c)
        try DB.workSet(w, ["state": "waiting_approval", "blocker": "approval \(aid)"])
        try Projects.setWorkState(w, "cancel")
        XCTAssertEqual(try Approvals.pending().count, 0)
        XCTAssertThrowsError(try Approvals.respond(code, "approve", me)) { XCTAssertTrue("\($0)".contains("approval is expired"), "\($0)") }
        XCTAssertEqual(try DB.work(w)?["state"].s, "cancelled")
        // an answer moves only the item that waits for it
        let (_, again) = try ask()
        for state in ["paused", "done"] { try DB.workSet(w, ["state": state]) }
        XCTAssertEqual(try Approvals.respond(try XCTUnwrap(again), "approve", me)["state"].s, "approved")
        XCTAssertEqual(try DB.work(w)?["state"].s, "done")
    }

    func testCheckBindsExactScopeAndConsume() throws {
        let (aid, c) = try ask()
        assertApproval(try Approvals.check(aid, "demo", "upload", SCOPE))             // still pending
        _ = try Approvals.respond(try XCTUnwrap(c), "approve", me)
        XCTAssertEqual(try Approvals.check(aid, "demo", "upload", SCOPE)["id"].s, aid)
        for (proj, act, sc) in [("demo", "upload", scope("commit", "def456")), ("demo", "submit_review", SCOPE), ("other", "upload", SCOPE)] {
            assertApproval(try Approvals.check(aid, proj, act, sc))
        }
        try Approvals.consume(aid)
        assertApproval(try Approvals.check(aid, "demo", "upload", SCOPE))
    }

    func testDenyExpiryAndRateLimit() throws {
        XCTAssertEqual(try Approvals.respond(try XCTUnwrap(ask().1), "deny", me)["state"].s, "denied")
        let (aid, code) = try Approvals.request("demo", "release", SCOPE, ttlS: 1)
        try DB.x("UPDATE approvals SET expires=? WHERE id=?", now() - 1, aid)
        assertApproval(try Approvals.respond(try XCTUnwrap(code), "approve", me))
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", aid)?["state"].s, "expired")
        for _ in 0..<Approvals.maxFailsPerHour { assertApproval(try Approvals.respond("WRONGCOD", "approve", me)) }
        let good = try XCTUnwrap(Approvals.request("demo", "release", scope("build", "9")).1)
        assertApproval(try Approvals.respond(good, "approve", me), contains: "too many")
    }

    /// The app, the CLI and the remote server can check codes at the same time; they share one hourly limit.
    func testWrongCodesSentAtOnceShareTheHourlyLimit() throws {
        let me = me, checked = Locked(0)
        DispatchQueue.concurrentPerform(iterations: Approvals.maxFailsPerHour * 4) { _ in
            do { _ = try Approvals.respond("WRONGCOD", "approve", me) }
            catch { if "\(error)".contains("unknown, used or expired code") { checked.withValue { $0 += 1 } } }
        }
        XCTAssertEqual(checked.v, Approvals.maxFailsPerHour)
        XCTAssertEqual(try DB.kvGet("approval_fails").arr.count, Approvals.maxFailsPerHour)
    }

    /// A second key would make the code that was hashed with the first one unknown.
    func testTheFirstRequestsMadeAtOnceShareOneKey() throws {
        for round in 0..<40 {
            try DB.kvSet("approval_hmac_key", .null)
            let keys = Locked(Set<String>())
            DispatchQueue.concurrentPerform(iterations: 4) { _ in
                guard let h = try? Approvals.hash("ABCD-EFGH") else { return XCTFail("round \(round): no key") }
                keys.withValue { _ = $0.insert(h) }
            }
            XCTAssertEqual(keys.v.count, 1, "round \(round)")
            guard keys.v.count == 1 else { return }
        }
    }

    func testPolicyAuthorizesActionClass() throws {
        try DB.x("UPDATE projects SET policy=? WHERE slug='demo'", "{\"authorize\": [\"upload\"]}")
        let (aid, code) = try ask()
        XCTAssertNil(code)
        XCTAssertEqual(try Approvals.check(aid, "demo", "upload", SCOPE)["decided_by"].s, "policy")
    }
}

final class NotifyTests: Base {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try Config.set("notify.channels", ["sim"])
    }

    func testBlockingNowOthersBatched() throws {
        try Notify.send("demo", "Device needed", Notify.body("Plug in the iPad", evidence: ["build 7 failed to install"], recommended: "Unlock it",
                                                             costOfWaiting: "release waits"), urgency: "blocking")
        try Notify.send("demo", "QA passed", "all green")
        try Notify.send("demo", "Research done", "report ready")
        let out = try DB.kvGet("sim_outbox").arr
        XCTAssertEqual(out.map { $0["subject"].s }, ["Device needed"])
        XCTAssertTrue(out[0]["body"].s.contains("If you wait: release waits"))
        XCTAssertEqual(try Notify.flush(), 2)                                     // first batch: interval passed since epoch
        XCTAssertEqual(try Notify.flush(), 0)
        try Notify.send("demo", "Later", "x")
        XCTAssertEqual(try Notify.flush(), 0)                                     // inside batch interval
        XCTAssertEqual(try Notify.flush(force: true), 1)
        XCTAssertEqual(try DB.kvGet("sim_outbox")[1]["subject"].s, "Studio digest (2 items)")
    }

    /// The app and a scheduler that has just started may both flush: what one has taken, the other must not send again.
    func testADigestIsSentByOneProcessOnly() throws {
        try Config.set("notify.channels", ["ntfy"])
        let push = Notify.pusher
        defer { Notify.pusher = push }
        var sent: [String] = [], other: Int?
        Notify.pusher = { _, row in
            sent.append(row["subject"].s)
            if other == nil { other = -1; other = try Notify.flush() }                // while the first still waits for the network
        }
        try Notify.send("demo", "one", "x")
        try Notify.send("demo", "two", "x")
        XCTAssertEqual(try Notify.flush(), 2)
        XCTAssertEqual(other, 0)
        XCTAssertEqual(sent, ["Studio digest (2 items)"])
    }

    func testSecretGoesToLocalOutboxEvenWithoutLocalChannel() throws {
        try Notify.send("demo", "x", "y", secret: "CODE-LINE-ZZZ")
        XCTAssertTrue(try XCTUnwrap(Files.read(Notify.outboxPath())).contains("CODE-LINE-ZZZ"))
        XCTAssertFalse((try DB.kvGet("sim_outbox").dump() + dumpRows("SELECT * FROM notifications")).contains("CODE-LINE-ZZZ"))
    }

    func testRedaction() throws {
        try Notify.send("demo", "leak", "token Bearer abcdefghijklmnopqrstuvwxyz", urgency: "blocking")
        XCTAssertFalse(try DB.kvGet("sim_outbox").dump().contains("abcdefghijklmnop"))
    }
}

/// Minimal local HTTP server: records each POSTed JSON body and its Authorization header; answers 503 while `fail` is set.
final class PushServer {
    private let listener: NWListener
    private let q = DispatchQueue(label: "push-server")
    private let lock = NSLock()
    private var _got: [(JSON, String?)] = []
    private var _fail = false
    private(set) var port: UInt16 = 0

    var got: [(JSON, String?)] { lock.lock(); defer { lock.unlock() }; return _got }
    var fail: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _fail }
        set { lock.lock(); _fail = newValue; lock.unlock() }
    }

    init() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [weak self] c in
            guard let self = self else { return }
            c.start(queue: self.q)
            self.read(c, Data())
        }
        listener.start(queue: q)
        _ = ready.wait(timeout: .now() + 5)
        port = listener.port?.rawValue ?? 0
    }

    func stop() { listener.cancel() }

    private func read(_ c: NWConnection, _ buf: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self = self else { return }
            var buf = buf
            if let d = data { buf.append(d) }
            if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<r.lowerBound], as: UTF8.self)
                var headers: [String: String] = [:]
                for l in head.components(separatedBy: "\r\n").dropFirst() {
                    let kv = l.split(separator: ":", maxSplits: 1)
                    if kv.count == 2 { headers[kv[0].lowercased()] = kv[1].trimmingCharacters(in: .whitespaces) }
                }
                let body = buf[r.upperBound...]
                if body.count >= Int(headers["content-length"] ?? "0") ?? 0 {
                    let failing = self.fail
                    if !failing {
                        self.lock.lock()
                        self._got.append((JSON.parse(String(decoding: body, as: UTF8.self)) ?? .null, headers["authorization"]))
                        self.lock.unlock()
                    }
                    let resp = "HTTP/1.1 \(failing ? "503 Service Unavailable" : "200 OK")\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    c.send(content: Data(resp.utf8), completion: .contentProcessed { _ in c.cancel() })
                    return
                }
            }
            if done || err != nil { c.cancel() } else { self.read(c, buf) }
        }
    }
}

/// Phone push (ntfy) against a local HTTP server: payload, no codes, retry after failure, bounded attempts.
final class PushTests: Base {
    var srv: PushServer!
    var w = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        srv = try PushServer()
        try Config.set("notify.ntfy", ["server": J("http://127.0.0.1:\(srv.port)"), "topic": "t-abc", "token": "tk"])
        try Config.set("notify.channels", ["local", "ntfy"])
        w = try project()
        try DB.workSet(w, ["state": "waiting_approval"])
    }

    override func tearDownWithError() throws {
        srv.stop()
        try super.tearDownWithError()
    }

    func testBlockingPushPayloadAndCodeNeverPushed() throws {
        let code = try XCTUnwrap(Approvals.request("demo", "upload", SCOPE, workId: w, summary: "Upload build 7").1)
        XCTAssertEqual(srv.got.count, 1)
        let (data, auth) = srv.got[0]
        XCTAssertEqual(data["topic"].s, "t-abc"); XCTAssertEqual(data["priority"].int, 5); XCTAssertEqual(auth, "Bearer tk")
        XCTAssertTrue(data["title"].s.contains("demo"))
        XCTAssertFalse(data.dump().contains(code.prefix(4)))
        XCTAssertTrue(try XCTUnwrap(Files.read(Notify.outboxPath())).contains(dash(code)))
    }

    func testFailedPushIsRetriedThenGivenUp() throws {
        srv.fail = true
        try Notify.send("demo", "Blocked", "needs you", urgency: "blocking")       // must not throw
        XCTAssertEqual(srv.got.count, 0)
        XCTAssertEqual(try DB.kvGet("notify_retry").arr.count, 1)
        XCTAssertTrue(try XCTUnwrap(DB.one("SELECT ref FROM notifications ORDER BY id DESC"))["ref"].s.contains("ntfy:retrying"))
        srv.fail = false
        try Notify.flush()
        XCTAssertEqual(srv.got[0].0["title"].s.components(separatedBy: ": ")[1], "Blocked")
        XCTAssertEqual(try DB.kvGet("notify_retry").arr, [])
        srv.fail = true
        try Notify.send("demo", "Again", "x", urgency: "blocking")
        for _ in 0..<(Notify.pushTries + 2) { try Notify.flush() }
        XCTAssertEqual(try DB.kvGet("notify_retry").arr, [])                      // bounded: gave up
        XCTAssertEqual(try DB.q("SELECT 1 FROM audit WHERE event='notify.push' AND ref=(SELECT 'notification:'||MAX(id) FROM notifications)").count,
                       Notify.pushTries)
    }

    func testPushesThatFailAtOnceAreAllRetried() throws {
        srv.fail = true
        let sent = 12
        DispatchQueue.concurrentPerform(iterations: sent) { i in
            if (try? Notify.send("demo", "Blocked \(i)", "needs you", urgency: "blocking")) == nil { XCTFail("notification \(i) was not sent") }
        }
        XCTAssertEqual(try DB.kvGet("notify_retry").arr.count, sent)
        srv.fail = false
        try Notify.flush()
        XCTAssertEqual(srv.got.count, sent)
    }

    func testDigestIsPushedLowPriorityAndUnsetTopicFailsSoftly() throws {
        try Notify.send("demo", "FYI", "small thing")
        XCTAssertEqual(srv.got.count, 0)
        try Notify.flush(force: true)
        XCTAssertEqual(srv.got[0].0["priority"].int, 2)
        try Config.set("notify.ntfy.topic", "")
        try Notify.send("demo", "Blocked", "x", urgency: "blocking")
        XCTAssertEqual(srv.got.count, 1)
    }
}

final class PopupTests: Base {
    func testPopupListsWaitingWorkWithReasonOncePerItem() throws {
        var shown: [(String, String)] = []
        let show: (String, String) -> Void = { shown.append(($0, $1)) }
        let w = try project()
        XCTAssertEqual(try Notify.popup(show: show), "")                          // nothing waiting
        try DB.workSet(w, ["state": "blocked", "blocker": "iPad is locked", "next_action": "unlock it, then studio resume"])
        XCTAssertEqual(try Notify.popup(show: show), "")                          // automatic pop-up is off by default
        try Config.set("notify.popup", true)
        try Notify.popup(show: show)
        try Notify.popup(show: show)                                              // same item: not shown again
        XCTAssertEqual(shown.count, 1)
        XCTAssertTrue(shown[0].0.contains("1 item"))
        for part in ["Demo #", "blocked, needs you", "Why: iPad is locked", "Next: unlock it"] { XCTAssertTrue(shown[0].1.contains(part), part) }
        try DB.workSet(w, ["state": "waiting_quota", "blocker": "no eligible provider", "not_before": now() + 600])
        try Notify.popup(show: show)                                              // new reason: shown again
        XCTAssertTrue(shown[1].1.contains("resumes about"))
        try DB.workSet(w, ["state": "done"])
        try Notify.popup(show: show)
        XCTAssertEqual(shown.count, 2)
        XCTAssertEqual(try DB.kvGet("popup_seen").arr, [])
    }

    func testApprovalPopupSaysWhatAndHow() throws {
        var shown: [String] = []
        let w = try project()
        let (aid, code) = try Approvals.request("demo", "upload", SCOPE, workId: w, summary: "Upload build 7", recommended: "approve if ok")
        try DB.workSet(w, ["state": "waiting_approval", "blocker": "approval \(aid)"])
        try Notify.popup(force: true) { _, m in shown.append(m) }
        for part in ["Needs your approval to: Upload build 7", "Recommended: approve if ok", "Request \(aid)", "studio decide"] {
            XCTAssertTrue(shown[0].contains(part), part)
        }
        XCTAssertFalse(shown[0].contains(try XCTUnwrap(code).prefix(4)))
    }
}

/// Decide.run with scripted answers: approve through the outbox code, evidence then deny, retry, cancel, later.
final class DecideTests: Base {
    var w = 0, told: [String] = [], started = 0, asked: [(String, [String])] = [], opened: [String] = []
    private var oldStarter: (() -> Void)!, oldOpener: ((String) -> Void)!

    override func setUpWithError() throws {
        try super.setUpWithError()
        w = try project()
        oldStarter = Decide.starter
        oldOpener = Decide.opener
        Decide.starter = { [unowned self] in started += 1 }
        Decide.opener = { [unowned self] in opened.append($0) }
    }

    override func tearDownWithError() throws {
        Decide.starter = oldStarter
        Decide.opener = oldOpener
        try super.tearDownWithError()
    }

    @discardableResult
    func go(_ answers: [String]) throws -> [String] {
        var answers = answers
        return try Decide.run(ask: { _, m, o in
            self.asked.append((m, o))
            return answers.removeFirst()
        }, tell: { _, m in self.told.append(m) })
    }

    func approval() throws -> (String, String) {
        let (aid, code) = try Approvals.request("demo", "upload", SCOPE, workId: w, summary: "Upload build 7", evidence: ["/tmp/m.json"])
        try DB.workSet(w, ["state": "waiting_approval", "blocker": "approval \(aid)"])
        asked = []
        return (aid, try XCTUnwrap(code))
    }

    func testApproveUsesOutboxCodeRequeuesAndStartsTheStudio() throws {
        let (aid, code) = try approval()
        let res = try go([Decide.approve])
        let (text, options) = asked[0]
        XCTAssertTrue(text.contains("may I upload build 7?"))
        XCTAssertTrue(text.contains("NOT running"))
        XCTAssertFalse(text.contains(code.prefix(4)))
        XCTAssertEqual(options, [Decide.approve, Decide.deny, Decide.evidence, Decide.later])
        let a = try XCTUnwrap(DB.one("SELECT * FROM approvals WHERE id=?", aid))
        XCTAssertEqual([a["state"].s, a["decided_by"].s, a["decision_channel"].s], ["approved", NSUserName(), "local"])
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued")
        XCTAssertEqual(started, 1)
        XCTAssertTrue(res[0].contains("approved"))
        XCTAssertTrue(told[0].contains("started working"))
    }

    func testEvidenceReasksThenDenyAndClosingTheDialogChangesNothing() throws {
        let (aid, _) = try approval()
        try go([Decide.evidence, Decide.deny])
        XCTAssertEqual(opened, ["/tmp/m.json"])
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", aid)?["state"].s, "denied")
        let (aid2, _) = try approval()
        try go([""])                                                              // closed the dialog
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", aid2)?["state"].s, "pending")
        XCTAssertEqual(try DB.work(w)?["state"].s, "waiting_approval")
    }

    // An item was cancelled in the window while its question was open. The answer to it failed, and the other questions were never asked.
    func testAnAnswerThatComesTooLateDoesNotEndTheOtherQuestions() throws {
        let other = try project("demo2")
        for id in [w, other] { try DB.workSet(id, ["state": "blocked", "blocker": "iPad is locked"]) }
        var first = true
        let said = try Decide.run(ask: { _, _, _ in
            if first { _ = try? Projects.setWorkState(self.w, "cancel") }
            first = false
            return Decide.cancel
        }, tell: { _, m in self.told.append(m) })
        XCTAssertEqual(said.count, 2)
        XCTAssertTrue(said[0].contains("#\(w) is cancelled"), said[0])
        XCTAssertEqual(try DB.work(other)?["state"].s, "cancelled")
        XCTAssertEqual(told.count, 1)
    }

    func testBlockedRetryAndCancelAndResumeCommand() throws {
        try DB.workSet(w, ["state": "blocked", "blocker": "iPad is locked"])
        try go([Decide.retry])
        XCTAssertTrue(asked[0].0.contains("STUCK (blocked):  iPad is locked"))
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued"); XCTAssertEqual(try DB.work(w)?["blocker"].s, "")
        try DB.workSet(w, ["state": "failed", "blocker": "boom"])
        try go([Decide.cancel])
        XCTAssertEqual(try DB.work(w)?["state"].s, "cancelled")
        let w2 = try project("demo2")
        try DB.workSet(w2, ["state": "blocked", "blocker": "x"])
        XCTAssertEqual(try Projects.setWorkState(w2, "resume"), "queued")
    }

    func testDeviceVerificationOffersObservedResultChoices() throws {
        let state: JSON = ["work_id": J(w), "project": "demo", "blocked": "verification needed: confirm alarm rings",
                           "verification": ["status": "human-needed", "commit": "abc123"]]
        try DB.x("INSERT INTO wf(work_id,next,state,updated) VALUES(?,?,?,?)", w, "", state.dump(), now())
        try DB.workSet(w, ["state": "blocked", "blocker": "verification needed: confirm alarm rings"])
        try go([Decide.verified])
        XCTAssertEqual(asked[0].1, [Decide.verified, Decide.stillFails, Decide.later])
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued")
        XCTAssertEqual(try DB.one("SELECT result FROM evidence WHERE work_id=? AND kind='owner-observed'", w)?["result"].s, "pass")
        let saved = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w)!["state"].s)
        XCTAssertEqual(saved?["verification"]["status"].s, "owner-passed")
    }
}

final class ApprovalExpiryTests: Base {
    func testApprovedButUnusedExpires() throws {
        let w = try project()
        let (id, _) = try Approvals.request("demo", "upload", ["b": "1"], workId: w)
        try DB.x("UPDATE approvals SET state='approved', decided_by='me', expires=? WHERE id=?", now() - 1, id)
        XCTAssertNotEqual(try Approvals.request("demo", "upload", ["b": "1"], workId: w).0, id)
    }
}
