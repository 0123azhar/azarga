// The commands for whoever has only a shell: each is used as a script would use it, through CLI.main, and judged by its text and its exit code.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class WorkbenchTests: WorkflowBase {
    private var said: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let (stdin, say) = (Workbench.stdin, Workbench.say)
        addTeardownBlock { (Workbench.stdin, Workbench.say) = (stdin, say) }
        Workbench.say = { [unowned self] in said.append($0) }
    }

    private func run(_ args: String..., stdin: String = "") -> (code: Int32, out: String) {
        Workbench.stdin = { stdin }
        let r = CLI.main(args)
        return (r.code, r.out)
    }

    // MARK: outline, edit

    func testOutlineOfAnyFolder() throws {
        let f = Files.join(tmp, "code/Shop.swift")
        try Files.write(f, "struct Shop {\n    func sell() {\n    }\n}\n")
        XCTAssertEqual(run("outline", f).out, "OK: Shop.swift: 2 declarations in 4 lines\n1-4 struct Shop\n  2-3 func sell()\n")
        XCTAssertEqual(run("outline", Files.join(tmp, "code")).out, "OK: 1 file with declarations\nShop.swift (4 lines): struct Shop\n")
        XCTAssertEqual(run("outline", f, "Shop.sell").out, "OK: Shop.swift:2-3 func sell()\n2\t    func sell() {\n3\t    }\n")
        let none = run("outline", f, "buy")
        XCTAssertEqual(none.code, 1)
        XCTAssertEqual(none.out, "FAIL: nothing is called buy in Shop.swift\n")
        XCTAssertEqual(run("outline", Files.join(tmp, "nowhere")).code, 1)
    }

    func testEditChangesAllBlocksOrNothing() throws {
        let f = Files.join(tmp, "a.txt")
        try Files.write(f, "one\ntwo \"$x\" \\n\nthree\nfour")
        let good = run("edit", f, stdin: "<<<<<<< old\ntwo \"$x\" \\n\n=======\n2 'y'\n2b\n>>>>>>> new\n\n<<<<<<<\nthree\n=======\n>>>>>>>\n<<<<<<<\nfour\n=======\n4\n>>>>>>>\n")
        XCTAssertEqual(good.code, 0, good.out)
        XCTAssertEqual(Files.read(f), "one\n2 'y'\n2b\n4")
        for (bad, says) in [("<<<<<<<\none\n=======\n1\n>>>>>>>\n<<<<<<<\nmissing\n=======\nx\n>>>>>>>\n", "edit 2: old lines not found"), ("", "no blocks"), ("hello", "outside a block"),
                            ("<<<<<<<\none\n=======\n1\n", "not closed"), ("<<<<<<<\non\n=======\nx\n>>>>>>>\n", "FAIL")] {
            let r = run("edit", f, stdin: bad)
            XCTAssertEqual(r.code, 1, bad)
            XCTAssertTrue(r.out.contains(says), r.out)
            XCTAssertEqual(Files.read(f), "one\n2 'y'\n2b\n4", "nothing is changed: \(bad)")
        }
    }

    func testEditChangesSeveralFilesOrNone() throws {
        let a = Files.join(tmp, "a.txt"), b = Files.join(tmp, "b.txt")
        try Files.write(a, "one\ntwo\n"); try Files.write(b, "three\n")
        let bad = run("edit", stdin: "<<<<<<< \(a)\none\n=======\n1\n>>>>>>>\n<<<<<<< \(b)\nfour\n=======\n4\n>>>>>>>\n")
        XCTAssertEqual(bad.code, 1)
        XCTAssertTrue(bad.out.contains("not found in \(b)"), bad.out)
        XCTAssertEqual(Files.read(a), "one\ntwo\n", "the first file is not changed when the second does not fit")
        let good = run("edit", stdin: "<<<<<<< \(a)\none\n=======\n1\n>>>>>>>\n<<<<<<<\ntwo\n=======\n2\n>>>>>>>\n<<<<<<< \(b)\nthree\n=======\n3\n>>>>>>>\n")
        XCTAssertEqual(good.out, "OK: edited \(a) at line 1, 2\nOK: edited \(b) at line 1\n")
        XCTAssertEqual((Files.read(a) ?? "") + (Files.read(b) ?? ""), "1\n2\n3\n")
        let twice = run("edit", stdin: "<<<<<<< \(a)\n1\n=======\none\n>>>>>>>\n<<<<<<< \(tmp)/./a.txt\n2\n=======\ntwo\n>>>>>>>\n")
        XCTAssertEqual(twice.code, 0, twice.out)
        XCTAssertEqual(Files.read(a), "one\ntwo\n", "two spellings of one path are one file, and no edit undoes the other")
        for (text, says) in [("", "no blocks"), ("<<<<<<<\none\n=======\n1\n>>>>>>>\n", "names no file"), ("hello\n", "outside a block"), ("<<<<<<< \(a)\n1\n=======\n", "not closed")] {
            let r = run("edit", stdin: text)
            XCTAssertEqual(r.code, 1, text)
            XCTAssertTrue(r.out.contains(says), r.out)
        }
    }

    func testAuditOfAnAppsCodeNowAndThen() throws {
        let dir = Files.join(tmp, "recorder"), git = { (a: String...) in _ = Sh.run(["git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.com"] + a, timeout: 30) }
        try Files.write(Files.join(dir, "App/A.swift"), "let r = try AVAudioRecorder(url: url, settings: [:])\nr.record()\n")
        git("init", "-q"); git("add", "."); git("commit", "-qm", "one")
        let bad = run("audit", dir)
        XCTAssertEqual(bad.code, 1)
        XCTAssertTrue(bad.out.contains("App/A.swift:2"), bad.out)
        try Files.write(Files.join(dir, "App/A.swift"), "let x = 1\n")
        XCTAssertEqual(run("audit", dir).code, 0)
        XCTAssertEqual(run("audit", dir, "--commit", "HEAD").code, 1, "as it was then")
        XCTAssertEqual(run("audit", dir, "--commit", "--upload-pack=x").code, 1)
        XCTAssertEqual(run("audit", dir, "--commit", "nowhere").code, 1)
        XCTAssertTrue(Sh.run(["git", "-C", dir, "branch", "side"]).ok)
        XCTAssertTrue(run("audit", dir, "--commit", "side").out.contains("found in"), "a branch that is not checked out")
        XCTAssertEqual(run("audit", "nowhere").code, 1)
    }

    // `count = 1` is no line of `let discount = 1`.
    func testABlockHoldsWholeLines() throws {
        let f = Files.join(tmp, "a.swift")
        try Files.write(f, "let discount = 1\r\n    let b = 2\r\nx\nx\n")
        for (old, says) in [("count = 1", "not found"), ("let b = 2", "at line 2 with other spaces"), ("x", "occur 2 times in"), ("", "not found")] {
            let r = run("edit", f, stdin: "<<<<<<<\n\(old)\n=======\nnew\n>>>>>>>\n")
            XCTAssertEqual(r.code, 1, old)
            XCTAssertTrue(r.out.contains(says), r.out)
        }
        XCTAssertEqual(run("edit", f, stdin: "<<<<<<<\n    let b = 2\n=======\n    let b = 3\n    let c = 4\n>>>>>>>\n").out, "OK: edited \(f) at line 2-3\n")
        XCTAssertEqual(Files.read(f), "let discount = 1\r\n    let b = 3\r\n    let c = 4\r\nx\nx\n")
    }

    // MARK: call

    func testCallUsesTheToolsOfARole() throws {
        let list = run("call")
        XCTAssertEqual(list.code, 0)
        XCTAssertTrue(list.out.contains("\nadd_work(") || list.out.contains("queue_work("), list.out)
        XCTAssertTrue(run("call", "--role", "engineer", "--project", slug).out.contains("file_outline(path?, symbol?)"))
        XCTAssertTrue(run("call", "--role", "engineer").out.contains("needs --project"))

        try Files.write(Files.join(p["workdir"].s, "A.swift"), "func a() {}\n")
        let r = run("call", "file_outline", #"{"path": "A.swift"}"#, "--role", "engineer", "--project", slug)
        XCTAssertEqual(r.out, "OK: A.swift: 1 declaration in 1 lines\n1 func a()\n")
        XCTAssertEqual(run("call", "file_read", "-", "--role", "engineer", "--project", slug, stdin: #"{"path": "A.swift"}"#).code, 0)

        for (args, says) in [(["call", "diagnose_wrk"], "diagnose_work"), (["call", "diagnose_work"], "diagnose_work("), (["call", "diagnose_work", "7"], "no JSON object"),
                             (["call", "diagnose_work", #"{"work_id": 999}"#], "FAIL")] {
            let r = CLI.main(args)
            XCTAssertEqual(r.code, 1, "\(args)")
            XCTAssertTrue(r.out.contains(says), r.out)
        }
    }

    func testStepsSayWhichOneWasNotAsExpected() throws {
        let f = Files.join(tmp, "steps.json")
        try Files.write(f, #"""
        [{"tool": "handoff", "args": {}, "expect": "no handoff note"},
         {"tool": "handoff", "args": {}, "expect": "zebra"},
         {"tool": "handoff", "args": {}, "without": "no handoff"},
         {"tool": "no_such_tool", "args": {}}]
        """#)
        let r = run("call", "--steps", f)
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.out.hasPrefix("FAIL: 1 of 4 steps as expected"), r.out)
        let heads = said.filter { !$0.hasPrefix("      ") }
        XCTAssertEqual(heads.map { String($0.prefix(5)) }, ["ok  1", "BAD 2", "BAD 3", "BAD 4"])
        XCTAssertTrue(heads[1].hasSuffix("wants “zebra”"))
        XCTAssertTrue(heads[2].hasSuffix("must not say “no handoff”"))
        XCTAssertTrue(said.contains { $0.contains("      OK: no handoff note") }, "what it said instead: \(said)")
        XCTAssertEqual(run("call", "--steps", Files.join(tmp, "none.json")).code, 1)
    }

    func testPicturesOfAToolAreKept() throws {
        let png = Data([1, 2, 3]), dir = Files.join(tmp, "pictures")
        let reply: (JSON) -> JSON? = { _ in ["result": ["content": [["type": "text", "text": "OK: seen"], ["type": "image", "mimeType": "image/png", "data": J(png.base64EncodedString())]]]] }
        try Files.mkdir(dir)
        XCTAssertEqual(Workbench.ask("look", [:], reply, dir, 3), "OK: seen\npicture: \(dir)/3.png")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: "\(dir)/3.png")), png)
        XCTAssertEqual(Workbench.ask("look", [:], reply, nil, 3), "OK: seen\n(with a picture; --save DIR keeps it)")
    }

    func testAWindowOfNoAppNamesThoseThatRun() {
        let r = run("window", "No Such App 7")
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.out.hasPrefix("FAIL: no app No Such App 7 is running; there are "), r.out)
    }

    // MARK: show, watch

    func testShowIsOnePage() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try DB.x("UPDATE work SET state='blocked', stage='qa', next_action='Say which one', blocker='two timers' WHERE id=?", w)
        try DB.x("INSERT OR REPLACE INTO wf(work_id, state, updated) VALUES(?,?,?)", w,
                 (["qa": ["passed": false, "commit": "0123456789", "summary": "One defect.", "findings": [["severity": "high", "kind": "bug", "title": "It stops", "detail": "at\nnight"]]]] as JSON).dump(), now())
        let r = run("show", "#\(w)")
        XCTAssertEqual(r.code, 0)
        for s in ["#\(w) feature in \(slug): Add a timer", "step qa", "next: Say which one", "last review of 0123456: not passed: One defect.", "  high bug: It stops | at night"] {
            XCTAssertTrue(r.out.contains(s), "\(s) is not in\n\(r.out)")
        }
        XCTAssertFalse(r.out.contains("\n\n"), "no empty lines")
        XCTAssertTrue(run("show", "999").out.contains("no work #999"))
        XCTAssertTrue(run("show", "timer").out.contains("timer is not the number"))
    }

    func testWatchEndsWhenNothingWillHappenByItself() throws {
        let w = try Projects.enqueue(slug, "feature", "Add a timer")
        try DB.x("UPDATE work SET state='waiting_owner', next_action='Answer it' WHERE id=?", w)
        let over = run("watch", "\(w)")
        XCTAssertEqual(over.code, 0, over.out)
        XCTAssertTrue(over.out.contains("Answer it"), over.out)
        XCTAssertEqual(run("watch").out, "OK: nothing is running or about to\n")

        try DB.x("UPDATE work SET state='queued', not_before=? WHERE id=?", now() + 7200, w)
        XCTAssertEqual(run("watch", "\(w)").code, 0, "it waits for hours")
        try DB.x("UPDATE work SET not_before=0 WHERE id=?", w)
        var o = CLI.Out()
        try Workbench.watch(w, minutes: 1, &o, every: 0.01)
        XCTAssertFalse(o.ok)
        XCTAssertTrue(o.head.hasPrefix("nothing runs this work"), o.head)
        XCTAssertTrue(run("watch", "999").out.contains("no work #999"))
    }

    // MARK: usage

    func testUsageTellsWhenToStop() throws {
        XCTAssertEqual(run("usage", "--pool", "claude", "--stop-at", "97").code, 0)
        try fresh("codex_sub", 99)
        XCTAssertEqual(run("usage", "--pool", "claude", "--stop-at", "97").code, 0, "another pool is not asked about")
        try fresh("claude_sub", 97)
        let r = run("usage", "--pool", "claude", "--stop-at", "97")
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.out.hasPrefix("FAIL: stop here: claude_sub"), r.out)
        XCTAssertFalse(r.out.contains("codex_sub"))
        XCTAssertEqual(run("usage").code, 0)
        XCTAssertEqual(run("usage", "--pool", "cluade", "--stop-at", "97").code, 1, "a mistyped pool is no good news")
        XCTAssertEqual(run("quota-set", "claude_sub", "seven_day", "99").code, 0)
        try DB.x("DELETE FROM quota WHERE pool='claude_sub' AND win='five_hour'")
        XCTAssertEqual(run("usage", "--pool", "claude", "--stop-at", "97").code, 1, "entered by hand, without the time of the reset")
        try DB.x("DELETE FROM quota")
        XCTAssertEqual(run("usage", "--pool", "claude", "--stop-at", "97").code, 1, "nothing is known")
    }

    /// The page is drawn by the window's own program; what it needs is refused before that starts.
    func testAPageIsPicturedInTheBackground() throws {
        let old = Workbench.windowProgram, fake = Files.join(tmp, "StudioApp"), file = Files.join(tmp, "page.png")
        defer { Workbench.windowProgram = old }
        Workbench.windowProgram = { fake }
        XCTAssertTrue(CLI.main(["page", "usage", "--save", file]).out.contains("swift build --product StudioApp"))
        try Files.write(fake, "#!/bin/sh\n[ \"$2\" = nowhere ] && { echo \"no such page\"; exit 1; }\necho \"$@\" > \"$3\"\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake)
        XCTAssertTrue(CLI.main(["page", "diagnostics/patterns", "--save", file, "--size", "1000x2000"]).out.hasPrefix("OK: \(file)"))
        XCTAssertEqual(Files.read(file)?.trimmed, "--picture diagnostics/patterns \(file) 1000x2000")
        XCTAssertTrue(CLI.main(["page", "nowhere", "--save", Files.join(tmp, "x.png")]).out.contains("FAIL: no picture: no such page"))
        for bad in [["page", "usage"], ["page", "usage", "--save", file, "--size", "10x10"], ["page", "usage", "--save", file, "--size", "big"]] {
            XCTAssertNotEqual(CLI.main(bad).code, 0, "\(bad)")
        }
    }
}
