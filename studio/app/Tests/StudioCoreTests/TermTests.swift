// The built-in terminal: screen model, pty child and the work item command.
@_spi(Internal) import SwilChainTools
import XCTest
@testable import StudioCore

final class TermTests: Base {
    func testTextCursorAndErase() {
        let t = TermScreen(cols: 10, rows: 3)
        t.feed("hello\r\nworld")
        XCTAssertEqual(t.text, "hello\nworld")
        t.feed("\u{1B}[1;3H\u{1B}[K")                       // row 1, col 3: erase to end of line
        XCTAssertEqual(t.text, "he\nworld")
        t.feed("\u{1B}[2J\u{1B}[HX")
        XCTAssertEqual(t.text, "X")
        XCTAssertEqual([t.x, t.y], [1, 0])
    }

    func testWrapScrollbackAndRegion() {
        let t = TermScreen(cols: 4, rows: 2)
        t.feed("abcdef\r\n3\r\n4")
        XCTAssertEqual(t.scrollback.count, 2)
        XCTAssertEqual((0..<t.totalRows).map { t.text(row: $0) }, ["abcd", "ef", "3", "4"])
        let r = TermScreen(cols: 4, rows: 4)
        r.feed("a\r\nb\r\nc\r\nd\u{1B}[2;3r\u{1B}[3;1H\n")   // scroll only rows 2-3
        XCTAssertEqual(r.text, "a\nc\n\nd")
        XCTAssertEqual(r.scrollback.count, 0)
    }

    func testColoursAndStyles() {
        let t = TermScreen(cols: 20, rows: 2)
        t.feed("\u{1B}[1;31mR\u{1B}[0;38;5;200mP\u{1B}[38;2;1;2;3;48:2::4:5:6mT\u{1B}[mN")
        let c = t.row(0)
        XCTAssertEqual(c[0].fg, 1 << 24 | 1); XCTAssertEqual(c[0].flags, TermCell.bold)
        XCTAssertEqual(c[1].fg, 1 << 24 | 200); XCTAssertEqual(c[1].flags, 0)
        XCTAssertEqual(c[2].fg, 2 << 24 | 0x010203); XCTAssertEqual(c[2].bg, 2 << 24 | 0x040506)
        XCTAssertEqual(c[3], { var n = TermCell(); n.ch = "N"; return n }())
    }

    func testAltScreenModesTitleAndReplies() {
        let t = TermScreen(cols: 10, rows: 3)
        let replies = Locked<[String]>([])
        t.onReply = { replies.v.append($0) }
        t.feed("main\u{1B}[?1049h\u{1B}[?1h\u{1B}[?2004h\u{1B}[?25l\u{1B}[Halt\u{1B}]0;my title\u{07}\u{1B}[6n")
        XCTAssertTrue(t.altScreen && t.appCursorKeys && t.bracketedPaste && !t.cursorVisible)
        XCTAssertEqual(t.text, "alt"); XCTAssertEqual(t.title, "my title"); XCTAssertEqual(replies.v, ["\u{1B}[1;4R"])
        t.feed("\u{1B}[?1049l")
        XCTAssertEqual(t.text, "main"); XCTAssertEqual(t.x, 4); XCTAssertEqual(t.scrollback.count, 0)
    }

    func testUnicodeWidthAndSplitBytes() {
        let t = TermScreen(cols: 10, rows: 2)
        let bytes = Array("a🔧e\u{301}b".utf8)
        t.feed(Array(bytes[0..<3])); t.feed(Array(bytes[3...]))          // the emoji arrives in two reads
        XCTAssertEqual(t.text, "a🔧e\u{301}b")
        XCTAssertEqual(t.x, 5)                                           // 1 + 2 + 1 + 1
        XCTAssertNotEqual(t.row(0)[2].flags & TermCell.wideTail, 0)
    }

    func testEditingAndResize() {
        let t = TermScreen(cols: 8, rows: 3)
        t.feed("abcdef\u{1B}[1;2H\u{1B}[2P\u{1B}[1@Z")
        XCTAssertEqual(t.text, "aZdef")
        t.feed("\r\n2\r\n3")
        t.resize(cols: 4, rows: 2)
        XCTAssertEqual(t.text, "2\n3"); XCTAssertEqual(t.scrollback.count, 1); XCTAssertEqual([t.cols, t.rows, t.y], [4, 2, 1])
        t.resize(cols: 6, rows: 4)
        t.feed("\r\nok")
        XCTAssertEqual(t.text, "2\n3\nok")
    }

    /// Runs `args` on a pty until it exits; returns the screen text and exit code.
    private func run(_ args: [String], cwd: String, after: Double = 0, send: String = "") throws -> (String, Int32) {
        let t = Locked(TermScreen(cols: 250, rows: 24)), done = expectation(description: "exit")
        let code = Locked<Int32>(-1)
        let pty = try XCTUnwrap(Pty(args, cwd: cwd, env: WorkTerminal.environment(), cols: 250, rows: 24))
        pty.onData = { t.v.feed($0) }
        pty.onExit = { code.v = $0; done.fulfill() }
        if !send.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + after) { pty.write(send) } }
        wait(for: [done], timeout: 15)
        return (t.v.text, code.v)
    }

    func testPtyRunsChildOnATerminal() throws {
        let (text, code) = try run(["/bin/sh", "-c", "test -t 0 && stty size && pwd && read x && echo got-$x; exit 3"], cwd: tmp, after: 0.3, send: "hi\n")
        XCTAssertTrue(text.contains("24 250"), text)
        XCTAssertTrue(text.contains(tmp), text)
        XCTAssertTrue(text.contains("got-hi"), text)
        XCTAssertEqual(code, 3)
        XCTAssertNil(Pty(["/nonexistent"], cwd: tmp, env: [:], cols: 80, rows: 24))
    }

    func testWorkTerminalShowsActivityThenShell() throws {
        let dir = Files.join(tmp, "app"); try Files.mkdir(dir)
        let id = try project(workdir: dir)
        Activity.append(id, "🔧 Bash swift test")
        let cmd = WorkTerminal.command(id, shell: "/bin/echo")           // stands in for the shell: prints its arguments
        XCTAssertEqual(cmd.cwd, dir)
        let (text, code) = try run(cmd.args, cwd: cmd.cwd, after: 1, send: "\u{03}")   // Ctrl-C ends the log view
        XCTAssertTrue(text.contains("Work #\(id): live activity"), text)
        XCTAssertTrue(text.contains("🔧 Bash swift test"), text)
        XCTAssertTrue(text.hasSuffix("-l"), text)
        XCTAssertEqual(code, 0)
        XCTAssertEqual(WorkTerminal.command(9999).cwd, NSHomeDirectory())
    }
}
