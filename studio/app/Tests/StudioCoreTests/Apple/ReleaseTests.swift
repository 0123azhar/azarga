// Port of tests/test_release.py.
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore

final class ReleaseTests: Base {
    var repo = "", w = 0, m: JSON = .null
    let git = ["-c", "user.name=t", "-c", "user.email=t@t"]

    override func setUpWithError() throws {
        try super.setUpWithError()
        repo = Files.join(tmp, "repo")
        try Files.mkdir(repo)
        XCTAssertTrue(Sh.run(["git", "-C", repo, "init", "-q"]).ok)
        try commit("init")
        w = try project(workdir: repo)
        let ev = "INSERT INTO evidence(ts,project,kind,check_name,target,os,device,result,commit_sha) VALUES(?,?,?,?,?,?,?,?,?)"
        try DB.x(ev, now(), "demo", "real-device", "install+launch", "ipados", "27.2", "iPad", "pass", head())
        try DB.x(ev, now(), "demo", "real-device", "build", "ios", "27.0", "iPhone", "pass", head())      // build only: not "tested"
        try DB.x("INSERT INTO failures(ts,project,check_name,symptoms) VALUES(?,?,?,?)", now(), "demo", "ui", "button clipped")
        m = try Release.manifest("demo", w, "1.0", "7", 1, toolchain: ["xcode": "test"])
    }

    func head() -> String { Sh.run(["git", "-C", repo, "rev-parse", "--short", "HEAD"]).out.trimmed }

    func commit(_ msg: String, file: String = "f.txt") throws {
        try Files.write(Files.join(repo, file), msg)
        XCTAssertTrue(Sh.run(["git", "-C", repo, "add", "-A"]).ok)
        XCTAssertTrue(Sh.run(["git", "-C", repo] + git + ["commit", "-qm", msg]).ok)
    }

    func approve(_ action: String = "upload") throws -> String {
        let (aid, code) = try Approvals.request("demo", action, m["scope"], workId: w)
        _ = try Approvals.respond(try XCTUnwrap(code), "approve", NSUserName())
        return aid
    }

    func assertApprovalError(_ body: @autoclosure () throws -> JSON, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { e in
            guard case StudioError.approval = e else { return XCTFail("\(e)", file: file, line: line) }
        }
    }

    func assertAmbiguous(_ body: @autoclosure () throws -> JSON, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try body(), file: file, line: line) { e in
            guard case StudioError.ambiguous = e else { return XCTFail("\(e)", file: file, line: line) }
        }
    }

    func testManifestContents() throws {
        XCTAssertEqual(m["scope"]["commit"].s, head())
        XCTAssertEqual(m["tested_devices"].strings, ["iPad (27.2)"])
        XCTAssertEqual(m["evidence"]["real-device"].strings, ["install+launch on ipados: pass @ \(head())", "build on ios: pass @ \(head())"])
        XCTAssertEqual(m["unresolved"].strings, ["ui: button clipped"])
        XCTAssertEqual(m["policy"]["mode"].s, "prepare")
        XCTAssertFalse(m["recovery"]["live"].isNull)
        XCTAssertTrue(Files.exists(m["path"].s) && !Files.isDir(m["path"].s))
    }

    func testDryRunNeedsNoApprovalAndRecordsEvidence() throws {
        XCTAssertTrue(try Release.execute("demo", "upload", m)["dry_run"].truthy)
        XCTAssertEqual(try DB.one("SELECT kind FROM evidence WHERE check_name='release.upload'")?["kind"].s, "dry-run")
    }

    func testRealActionRequiresMatchingApproval() throws {
        let svc = SimService()
        assertApprovalError(try Release.execute("demo", "upload", m, service: svc))
        let aid = try approve()
        try commit("changed after approval")                               // state drifted: digest no longer matches
        assertApprovalError(try Release.execute("demo", "upload", m, approvalId: aid, service: svc))
        XCTAssertEqual(svc.calls, 0)
    }

    func testSuccessConsumesApprovalAndIsIdempotent() throws {
        let svc = SimService()
        let aid = try approve()
        let r = try Release.execute("demo", "upload", m, approvalId: aid, service: svc)
        XCTAssertEqual(r["id"].s, "sim-upload-7")
        XCTAssertEqual(try Release.execute("demo", "upload", m, approvalId: aid, service: svc), r)   // done: no second call
        XCTAssertEqual(svc.calls, 1)
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", aid)?["state"].s, "used")
        assertApprovalError(try Release.execute("demo", "submit_review", m, approvalId: aid, service: svc))   // approval is per action
    }

    func testAmbiguousAfterSuccessReconcilesWithoutReupload() throws {
        let svc = SimService("ambiguous_after_success")
        let aid = try approve()
        assertAmbiguous(try Release.execute("demo", "upload", m, approvalId: aid, service: svc))
        XCTAssertEqual(try DB.one("SELECT state FROM external_actions")?["state"].s, "ambiguous")
        let r = try Release.execute("demo", "upload", m, approvalId: aid, service: svc)
        XCTAssertEqual(r["id"].s, "sim-upload-7"); XCTAssertEqual(svc.calls, 1)      // found, not uploaded again
        XCTAssertNotNil(try DB.one("SELECT 1 FROM audit WHERE event='release.reconcile'"))
    }

    func testAmbiguousBeforeRetriesOnce() throws {
        let svc = SimService("ambiguous_before")
        let aid = try approve()
        assertAmbiguous(try Release.execute("demo", "upload", m, approvalId: aid, service: svc))
        _ = try Release.execute("demo", "upload", m, approvalId: aid, service: svc)
        XCTAssertEqual(svc.calls, 2); XCTAssertEqual(try DB.kvGet("sim_asc").obj.count, 1)
        XCTAssertEqual(try DB.one("SELECT attempts FROM external_actions")?["attempts"].int, 2)
    }

    func testDefiniteFailureMarked() throws {
        let aid = try approve()
        XCTAssertThrowsError(try Release.execute("demo", "upload", m, approvalId: aid, service: SimService("fail"))) { e in
            guard case StudioError.release = e else { return XCTFail("\(e)") }
        }
        XCTAssertEqual(try DB.one("SELECT state FROM external_actions")?["state"].s, "failed")
        XCTAssertEqual(try DB.one("SELECT state FROM approvals WHERE id=?", aid)?["state"].s, "approved")     // not consumed
    }

    func testSweepReconcilesOrphanedAmbiguousAction() throws {
        let svc = SimService("ambiguous_after_success")
        let aid = try approve()
        assertAmbiguous(try Release.execute("demo", "upload", m, approvalId: aid, service: svc))
        let r = try Release.reconcilePending(SimService())                 // work item gone: sweep still finds it
        XCTAssertEqual(r.0, 1); XCTAssertEqual(r.1, 0)
        XCTAssertEqual(try DB.one("SELECT state FROM external_actions")?["state"].s, "done")
        XCTAssertEqual(svc.calls, 1)
    }

    func testEvidenceSurvivesDocsOnlyCommitsButNotCodeChanges() throws {
        try commit("store", file: "store/listing.json")
        try commit("notes", file: "docs/Übersicht.md")
        var m2 = try Release.manifest("demo", w, "1.0", "8", 1, toolchain: [:])
        XCTAssertEqual(m2["tested_devices"].strings, ["iPad (27.2)"])       // only store/ and docs/ changed since the evidence
        try commit("code change")                                          // f.txt is code
        m2 = try Release.manifest("demo", w, "1.0", "9", 1, toolchain: [:])
        XCTAssertEqual(m2["tested_devices"].strings, [])
    }

    func testCodeMovedIntoDocsIsACodeChange() throws {
        XCTAssertTrue(Sh.run(["git", "-C", repo, "mv", "f.txt", "docs.txt"]).ok)
        try Files.mkdir(Files.join(repo, "docs"))
        XCTAssertTrue(Sh.run(["git", "-C", repo, "mv", "docs.txt", "docs/f.txt"]).ok)
        XCTAssertTrue(Sh.run(["git", "-C", repo] + git + ["commit", "-qm", "move"]).ok)
        XCTAssertEqual(try Release.manifest("demo", w, "1.0", "8", 1, toolchain: [:])["tested_devices"].strings, [])
    }

    func testDryRunWithBoundApprovalStillChecksDigest() throws {
        let aid = try approve()
        try commit("drift")
        assertApprovalError(try Release.execute("demo", "upload", m, approvalId: aid))     // dry-run service, stale approval
    }
}
