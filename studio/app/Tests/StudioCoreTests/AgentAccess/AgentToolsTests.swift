// Studio's own file, terminal and web tools for agents (AgentTools.swift) and how providers are pointed at them.
@_spi(Internal) import SwilChainTools
@_spi(Internal) import SwilChainMemory
import Foundation
import ImageIO
import XCTest
@testable import StudioCore

final class AgentToolsTests: Base {
    // Seatbelt permits writes throughout the system temp folder. Keep the denial fixture outside that grant, and only that: the checkout can be on
    // a slow disk, where one test after another waited for its database.
    override var temporaryParent: String { name.contains("Sandboxed") ? FrameworkBoundaryTests.root.appendingPathComponent(".build").path : super.temporaryParent }
    var p: JSON = .null
    var root: String { Files.resolve(p["workdir"].s) }

    override func setUpWithError() throws {
        try super.setUpWithError()
        p = try Projects.new("Demo", parent: tmp, scaffold: false)
        try Files.write(Files.join(root, "App", "a.swift"), (1...300).map { "let v\($0) = \($0)" }.joined(separator: "\n") + "\n")
        try Files.write(Files.join(root, "README.md"), "readme\n")
    }

    func server(_ role: String, work: Int? = nil) throws -> MCPServer { try MCPServer(role: role, project: "demo", workId: work) }

    func testFileReadListSearch() throws {
        let e = try server("engineer")
        let r = e.call("file_read", ["path": "App/a.swift", "offset": 10, "limit": 3])
        XCTAssertEqual(r, "OK: App/a.swift lines 10-12 of 300 (offset=13 for more)\n10\tlet v10 = 10\n11\tlet v11 = 11\n12\tlet v12 = 12")
        XCTAssertEqual(e.call("file_read", ["path": "App/a.swift"]).lines.count, 151)                 // default range, never the whole file
        XCTAssertTrue(e.call("file_read", ["path": "App/a.swift", "offset": 900]).hasPrefix("FAIL"))
        XCTAssertTrue(e.call("file_read", ["path": "../x"]).contains("escapes"))
        XCTAssertTrue(e.call("file_read", ["path": ".git/config"]).contains("off limits"))
        XCTAssertTrue(e.call("file_read", ["path": "App"]).contains("file_list"))
        XCTAssertTrue(e.call("file_list").contains("App/a.swift"))
        XCTAssertEqual(e.call("file_list", ["glob": "*.md"]), "OK: 1 files\nREADME.md")
        XCTAssertTrue(e.call("file_list", ["path": "App", "glob": "App/**/*.swift"]).contains("App/a.swift"))
        let s = e.call("file_search", ["pattern": "v29[0-9] ", "glob": "*.swift"])
        XCTAssertTrue(s.hasPrefix("OK: 10 matches in 1 files"), s)
        XCTAssertTrue(s.contains("App/a.swift:295:let v295 = 295"))
        XCTAssertEqual(e.call("file_search", ["pattern": "nothing-here"]), "OK: no matches")
        XCTAssertTrue(e.call("file_search", ["pattern": "README", "ignore_case": true, "path": "README.md"]).contains("README.md:1:readme"))
        XCTAssertTrue(try server("release").toolNames.contains("file_read"))                          // every role reads through the studio
    }

    /// The agent that drew the first app icon could only measure it: it had the right sizes, and its outer lines ended at the edge.
    func testAgentsLookAtPictures() throws {
        func draw(_ rel: String, _ side: Int, alpha: CGImageAlphaInfo) throws {
            let c = try XCTUnwrap(CGContext(data: nil, width: side, height: side / 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue))
            c.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: side, height: side / 2))
            let to = URL(fileURLWithPath: Files.join(root, rel)), file = try XCTUnwrap(CGImageDestinationCreateWithURL(to as CFURL, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(file, try XCTUnwrap(c.makeImage()), nil); XCTAssertTrue(CGImageDestinationFinalize(file))
        }
        func shown(_ e: MCPServer) -> [Int] {
            guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: e.lastImage) as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return [] }
            return [i.width, i.height]
        }
        try draw("App/icon.png", 1200, alpha: .noneSkipLast); try draw("App/small.png", 40, alpha: .premultipliedLast)
        let e = try server("engineer")
        let large = e.call("image_view", ["path": "App/icon.png"])
        XCTAssertTrue(large.hasPrefix("OK: App/icon.png: 1200 x 600 pixels, opaque, no alpha channel") && large.hasSuffix("; shown at 1000 x 500"), large); XCTAssertEqual(shown(e), [1000, 500])
        XCTAssertTrue(e.call("image_view", ["path": "App/icon.png", "size": 60]).hasSuffix("shown at 60 x 30")); XCTAssertEqual(shown(e), [60, 30])
        let small = e.call("image_view", ["path": "App/small.png"])
        XCTAssertTrue(small.contains("40 x 20 pixels, with an alpha channel") && !small.contains("shown at"), small); XCTAssertEqual(shown(e), [40, 20], "it is not made larger than it is")
        var page = CGRect(x: 0, y: 0, width: 200, height: 100)
        let pdf = try XCTUnwrap(CGContext(URL(fileURLWithPath: Files.join(root, "App/logo.pdf")) as CFURL, mediaBox: &page, nil))
        pdf.beginPDFPage(nil); pdf.fill(CGRect(x: 10, y: 10, width: 50, height: 50)); pdf.endPDFPage(); pdf.closePDF()
        XCTAssertTrue(e.call("image_view", ["path": "App/logo.pdf", "size": 80]).hasPrefix("OK: App/logo.pdf: drawn from lines")); XCTAssertEqual(shown(e), [80, 40])
        for (path, why) in [("App/a.swift", "no picture"), ("App/none.png", "does not exist"), ("App", "does not exist"), ("../x.png", "escapes")] {
            let r = e.call("image_view", ["path": J(path)])
            XCTAssertTrue(r.hasPrefix("FAIL") && r.contains(why), r)
        }
        XCTAssertTrue(try server("qa").toolNames.contains("image_view")); XCTAssertFalse(try server("planning").toolNames.contains("image_view"))
        XCTAssertFalse(Git.changed(root).contains { $0.contains("picture-") }, "nothing is left in the app's folder")
    }

    func testFileWriteAndEditStayInScopeAndOutOfTheAudit() throws {
        let e = try server("engineer")
        XCTAssertEqual(e.call("file_write", ["path": "App/new/b.swift", "content": "let b = 1\nlet c = 2\n"]), "OK: created App/new/b.swift (3 lines)")
        XCTAssertEqual(e.call("file_edit", ["path": "App/new/b.swift", "old": "let c = 2", "new": "let c = 3\nlet d = 4"]), "OK: edited App/new/b.swift at line 2-3")
        XCTAssertEqual(Files.read(Files.join(root, "App/new/b.swift")), "let b = 1\nlet c = 3\nlet d = 4\n")
        // several edits in one call: all or none
        XCTAssertTrue(e.call("file_edit", ["path": "App/new/b.swift", "edits": [["old": "b = 1", "new": "b = 9"], ["old": "nope", "new": "x"]]]).contains("edit 2: old text not found"))
        XCTAssertTrue(Files.read(Files.join(root, "App/new/b.swift"))!.contains("b = 1"))
        XCTAssertEqual(e.call("file_edit", ["path": "App/new/b.swift", "edits": [["old": "b = 1", "new": "b = 9"], ["old": "b = 9", "new": "b = 1"]]]),
                       "OK: edited App/new/b.swift at line 1, line 1")
        XCTAssertTrue(e.call("file_edit", ["path": "App/new/b.swift"]).contains("each edit needs old and new"))
        XCTAssertTrue(OwnerMCP().call("app_files", ["app": "demo", "action": "read", "path": "App/new/b.swift", "glob": "*.swift"]).contains("1\tlet b = 1"))
        XCTAssertTrue(OwnerMCP().call("app_files", ["app": "demo", "action": "write", "path": "x"]).hasPrefix("FAIL"))
        XCTAssertTrue(e.call("file_edit", ["path": "App/new/b.swift", "old": "let", "new": "var"]).contains("occurs 3 times"))
        XCTAssertTrue(e.call("file_edit", ["path": "App/new/b.swift", "old": "let", "new": "var", "all": true]).contains("(3 places)"))
        XCTAssertTrue(e.call("file_edit", ["path": "App/new/b.swift", "old": "absent", "new": "x"]).contains("not found"))
        let r = try server("research")
        XCTAssertTrue(r.call("file_write", ["path": "App/x.swift", "content": "secret-body"]).contains("outside this role's write scope"))
        XCTAssertTrue(r.call("file_write", ["path": "docs/research/n.md", "content": "notes"]).hasPrefix("OK"))
        XCTAssertFalse(r.toolNames.contains("term_run"))
        let rows = try DB.q("SELECT data FROM audit WHERE event='mcp.call' AND ref IN ('file_write','file_edit')")
        XCTAssertFalse(rows.isEmpty)
        XCTAssertFalse(rows.contains { $0["data"].s.contains("secret-body") || $0["data"].s.contains("let c") })
    }

    func testTerminalRunsSandboxedInTheAppFolder() throws {
        let w = try DB.x("INSERT INTO work(project,kind,title,state,created,updated) VALUES('demo','feature','t','running',?,?)", now(), now()).lastRowId
        let e = try server("engineer", work: w)
        XCTAssertEqual(e.call("term_run", ["command": "pwd; printf 'a\\rb\\n'; echo \"\\033[31mred\\033[0m\""]), "OK: exit 0\n\(Seatbelt.real(root))\nb\nred")
        XCTAssertTrue(e.call("term_run", ["command": "echo out > made.txt && cat made.txt; exit 3"]).hasPrefix("FAIL: exit 3\nout"))
        XCTAssertTrue(Files.exists(Files.join(root, "made.txt")))
        let log = Activity.tail(w)
        XCTAssertTrue(log.contains("🖥 $ pwd") && log.contains("🖥 exit 3"), log)                    // the owner's terminal window shows it
        // long output: head and tail only
        let long = e.call("term_run", ["command": "seq 1 500", "lines": 20])
        XCTAssertTrue(long.contains("… 480 lines omitted …") && long.hasSuffix("\n500"), long)
        guard Seatbelt.available else { return }
        let outside = Files.join(tmp, "outside.txt")
        XCTAssertTrue(e.call("term_run", ["command": "echo x > '\(outside)'"]).hasPrefix("FAIL"))
        XCTAssertFalse(Files.exists(outside))
        XCTAssertTrue(e.call("term_run", ["command": "touch .git/x"]).hasPrefix("FAIL"))             // no commits from the terminal
        XCTAssertTrue(e.call("term_run", ["command": "git status --short | head -3"]).hasPrefix("OK"))
        XCTAssertTrue(e.call("term_run", ["command": "ls '\(Config.gsHome())'"]).hasPrefix("FAIL"))  // the studio's own data is unreadable
        XCTAssertFalse(Seatbelt.profile(root: root, network: true).contains("network-outbound"))
        XCTAssertTrue(Seatbelt.profile(root: root).contains("deny network-outbound"))
    }

    func testTerminalSessionsReadWriteStop() throws {
        let e = try server("qa")
        let r = e.call("term_run", ["command": "read -r name; echo \"hello $name\"; sleep 30", "wait_s": 0])
        XCTAssertTrue(r.hasPrefix("OK: still running as session 1"), r)
        XCTAssertTrue(e.call("term_read").contains("1: read -r name"))
        XCTAssertTrue(e.call("term_write", ["session": 1, "text": "studio\n"]).contains("hello studio"))
        XCTAssertTrue(e.call("term_write", ["session": 1, "key": "f13"]).contains("unknown key"))
        XCTAssertTrue(e.call("term_stop", ["session": 1]).hasPrefix("OK: stopped session 1"))
        XCTAssertTrue(e.call("term_read", ["session": 1]).contains("no session 1"))
        XCTAssertEqual(e.call("term_read"), "OK: no sessions running")
        // ctrl-c ends a command, also one that has only just started; the session then reports its exit
        XCTAssertTrue(e.call("term_run", ["command": "echo up; sleep 30", "wait_s": 0]).hasPrefix("OK: still running as session 2"))
        let interrupted = e.call("term_write", ["session": 2, "key": "ctrl-c"])
        XCTAssertTrue(interrupted.contains("exit 130"), interrupted)
        XCTAssertEqual(AgentTerm.key("ctrl-c"), "\u{03}")
        XCTAssertNil(AgentTerm.environment().keys.first { $0.contains("TOKEN") })
    }

    func testWebFetchAndSearch() throws {
        defer { AgentWeb.fetcher = { try Http.request($0) } }
        let asked = Locked<[String]>([])
        AgentWeb.fetcher = { url in
            asked.v.append(url)
            if url.contains("duckduckgo") {
                return (200, Data(#"<a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1&amp;rut=x">Example <b>A</b></a><a class="result__snippet" href="x">A &amp; B snippet</a>"#.utf8))
            }
            return (200, Data("<html><head><title>t</title></head><body><script>bad()</script><h1>Title</h1><p>One &amp; two</p><ul><li>item</li></ul></body></html>".utf8))
        }
        let r = try server("research")
        let page = r.call("web_fetch", ["url": "https://example.com/page"])
        XCTAssertTrue(page.hasPrefix("OK: example.com characters 0-"), page)
        XCTAssertTrue(page.contains("UNTRUSTED") && page.contains("# Title\nOne & two\n- item") && !page.contains("bad()"), page)
        let s = r.call("web_search", ["query": "swift ui"])
        XCTAssertTrue(s.contains("Example A | https://example.com/a?b=1 | A & B snippet"), s)
        XCTAssertTrue(asked.v.last!.hasSuffix("?q=swift%20ui"))
        for bad in ["file:///etc/passwd", "http://localhost:8080/", "http://192.168.1.4/x", "http://printer/", "http://[::1]/"] {
            XCTAssertTrue(r.call("web_fetch", ["url": J(bad)]).hasPrefix("FAIL"), bad)
        }
        XCTAssertFalse(try server("engineer").toolNames.contains("web_fetch"))
    }

    func testProvidersUseStudioToolsUnlessTheOwnerKeepsBuiltIns() throws {
        var spec = RunSpec(prompt: "x", cwd: root)
        spec.tools = ["read", "write", "web"]
        XCTAssertEqual(Providers.native(spec), ["read", "write", "web"])                  // no studio server: built-ins stay
        spec.mcpRole = "owner"
        XCTAssertEqual(Providers.native(spec), ["read", "write", "web"])
        spec.mcpRole = "engineer"
        XCTAssertEqual(Providers.native(spec), ["web"])                                   // engineers have no web_search of their own
        spec.mcpRole = "research"
        XCTAssertEqual(Providers.native(spec), [])
        try MCPServer.setTool("research", "file_read", enabled: false)                    // a withdrawn Studio tool falls back to the built-in
        XCTAssertEqual(Providers.native(spec), ["read"])
        try MCPServer.setTool("research", "file_read", enabled: true)
        try Config.set("agent_tools.provider_tools", ["read", "write"])
        XCTAssertEqual(Providers.native(spec), ["read", "write"])
        XCTAssertTrue(Experts.common().contains("file_edit") && Experts.common().contains("term_run"))
        // agents called `term_run`, which does not exist, 12 times in a week: they see the tools under their full names only
        XCTAssertTrue(Experts.common().contains("mcp__studio__term_run"))
        XCTAssertTrue(Experts.common(provider: "gemini").contains("mcp_studio_term_run"), "Gemini CLI puts single underscores around the server")
        XCTAssertTrue(Experts.common(studioTools: false).contains("your own file tools"))
        XCTAssertTrue(Config.get("codex_features_off").strings.contains("apps"))
    }

    func testOwnerFilesListReadSaveInsideTheAppFolder() throws {
        let l = OwnerFiles.list(root)
        XCTAssertTrue(l.files.contains("App/a.swift") && l.changed.contains("App/a.swift"))
        try OwnerFiles.save(root, "App/a.swift", "let a = 2\n", opened: try OwnerFiles.read(root, "App/a.swift"))
        XCTAssertEqual(try OwnerFiles.read(root, "App/a.swift"), "let a = 2\n")
        XCTAssertThrowsError(try OwnerFiles.save(root, "../escape.txt", "x", opened: ""))
        XCTAssertThrowsError(try OwnerFiles.read(root, ".git/config"))
        XCTAssertEqual(try DB.q("SELECT ref FROM audit WHERE event='owner.file.saved'").last?["ref"].s, "App/a.swift")
    }

    func testSavingNeverUndoesWhatAnAgentWroteMeanwhile() throws {
        let opened = try OwnerFiles.read(root, "App/a.swift"), file = Files.join(root, "App", "a.swift")
        try Files.write(file, "let a = 3\n")                                 // an agent, while the owner edits
        XCTAssertThrowsError(try OwnerFiles.save(root, "App/a.swift", "let a = 4\n", opened: opened)) { XCTAssertTrue("\($0)".contains("changed since you opened it")) }
        XCTAssertEqual(try OwnerFiles.read(root, "App/a.swift"), "let a = 3\n")
        unlink(file)
        XCTAssertThrowsError(try OwnerFiles.save(root, "App/a.swift", "let a = 4\n", opened: "let a = 3\n"))      // deleted counts as changed
        XCTAssertFalse(Files.exists(file))
    }

    /// An edit in the Files tab was gone after a look at another tab. The window keeps this value outside the tab, and asks before it quits.
    func testAnEditStaysUntilItIsSavedOrDropped() throws {
        let file = Files.join(root, "App", "a.swift")
        var open = OpenFile(root)
        open.open("App/a.swift")
        XCTAssertFalse(open.unsaved)
        open.text = "let a = 9\n"
        open.open("README.md")
        XCTAssertEqual([open.name ?? "", open.text, open.note, "\(open.unsaved)"], ["App/a.swift", "let a = 9\n", "Save or revert a.swift first", "true"])
        XCTAssertTrue(open.save())
        XCTAssertEqual([Files.read(file) ?? "", "\(open.unsaved)"], ["let a = 9\n", "false"])
        open.text = "mine\n"
        try Files.write(file, "let a = 10\n")                                // an agent, meanwhile
        XCTAssertFalse(open.save())
        XCTAssertTrue(open.unsaved && open.note.contains("changed since you opened it"), open.note)
        open.revert()
        XCTAssertEqual([open.text, "\(open.unsaved)"], ["let a = 10\n", "false"])
        try Files.write(file, "let a = 11\n")
        open.refresh()                                                      // back on the Files tab, which showed the old text
        XCTAssertEqual([open.text, "\(open.unsaved)"], ["let a = 11\n", "false"])
        open.text = "mine\n"
        open.refresh()
        XCTAssertEqual([open.text, "\(open.unsaved)"], ["mine\n", "true"])
        unlink(file)
        open.revert()                                                       // an edit that cannot be dropped would keep every other file from opening
        XCTAssertFalse(open.unsaved)
        open.open("README.md")
        XCTAssertEqual([open.name, open.text], ["README.md", "readme\n"])
    }

    func testRepoDiffShowsWholeDiffsInPages() throws {
        _ = try Git.commit(root, "base")
        try Files.write(Files.join(root, "App", "a.swift"), (1...300).map { "let w\($0) = \($0)" }.joined(separator: "\n") + "\n")
        let e = try server("planning")
        XCTAssertTrue(e.call("repo_diff").contains("App/a.swift"))
        let d = e.call("repo_diff", ["path": "App/a.swift"])
        XCTAssertTrue(d.hasPrefix("OK: diff HEAD lines 0-150 of ") && d.contains("(offset=150 for more)") && d.contains("-let v1 = 1"), String(d.prefix(200)))
        XCTAssertTrue(e.call("repo_diff", ["path": "App/a.swift", "offset": 150]).contains("lines 150-300"))
        XCTAssertTrue(e.call("repo_diff", ["base": "--output=/tmp/x"]).hasPrefix("FAIL"))
        XCTAssertTrue(e.call("repo_diff", ["base": "nonexistent-branch"]).hasPrefix("FAIL"))
        XCTAssertTrue(e.call("repo_diff", ["path": "README.md"]).contains("no changes"))
    }
}
