// What an earlier session did, from the records of Claude Code and Codex.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class SessionsTests: WorkflowBase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        let homes = Sessions.homes, home = Files.join(tmp, "records")
        addTeardownBlock { Sessions.homes = homes }
        Sessions.homes = { [home] }
        func at(_ s: Int) -> String { "2026-01-02T03:04:\(s < 10 ? "0" : "")\(s).000Z" }
        func use(_ s: Int, _ id: String, _ command: String, _ what: String) -> JSON {
            ["type": "assistant", "timestamp": J(at(s)), "message": ["content": [["type": "tool_use", "id": J(id), "name": "Bash", "input": ["command": J(command), "description": J(what)]]]]]
        }
        func result(_ s: Int, _ id: String, _ text: String, _ failed: Bool = false) -> JSON {
            ["type": "user", "timestamp": J(at(s)), "message": ["content": [["type": "tool_result", "tool_use_id": J(id), "is_error": .bool(failed), "content": [["type": "text", "text": J(text)]]]]]]
        }
        let claude: [JSON] = [
            ["type": "user", "timestamp": J(at(1)), "cwd": "/work/shop", "message": ["content": [["type": "text", "text": "<system-reminder>rules</system-reminder>"], ["type": "text", "text": "Make the shop open"]]]],
            use(2, "a", "S=\"/Apps/Game Studio.app/studio\"; \"$S\" show 3 | grep 'a|b; rm' && xcrun devicectl list devices", "Look at the phone"), result(42, "a", String(repeating: "x", count: 500)),
            use(43, "b", "python3 - <<'E'\nimport json; print(1)\nE\nswift build", "Count"), result(44, "b", "Exit code 1", true),
            ["type": "user", "timestamp": J(at(45)), "message": ["content": "<task-notification>done</task-notification>"]],
            ["type": "assistant", "timestamp": J(at(46)), "message": ["content": [["type": "text", "text": "The shop opens."]]]],
        ]
        try Files.write(Files.join(home, "-work-shop/aaaa1111-claude.jsonl"), claude.map { $0.dump() }.joined(separator: "\n") + "\nnot json\n")
        let codex: [JSON] = [
            ["type": "session_meta", "timestamp": J(at(1)), "payload": ["cwd": "/work/other"]],
            ["type": "response_item", "timestamp": J(at(2)), "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "Fix the door"]]]],
            ["type": "response_item", "timestamp": J(at(3)), "payload": ["type": "function_call", "name": "shell", "call_id": "c", "arguments": "{\"command\":[\"bash\",\"-lc\",\"git status\"]}"]],
            ["type": "response_item", "timestamp": J(at(5)), "payload": ["type": "function_call_output", "call_id": "c", "output": "clean"]],
        ]
        try Files.write(Files.join(home, "2026/rollout-bbbb2222-codex.jsonl"), codex.map { $0.dump() }.joined(separator: "\n"))
    }
    private func run(_ args: String...) -> (code: Int32, out: String) { let r = CLI.main(["session"] + args); return (r.code, r.out) }

    func testTheListNamesWhatEachWasAsked() {
        let all = run().out
        XCTAssertTrue(all.contains("Make the shop open") && all.contains("Fix the door"), all)
        XCTAssertFalse(all.contains("rules"), "what the program added is nobody's request")
        XCTAssertFalse(run("--folder", "OTHER").out.contains("shop"))
        XCTAssertEqual(run("--folder", "nowhere").code, 1)
    }

    func testOneSessionShowsWhereItsEffortWent() {
        let r = run("aaaa1111").out
        for want in ["2 calls in 45 s, 41 s in calls, 511 characters read; folder /work/shop", "  studio: 1, 40 s, 500", "  devicectl: 1, 40 s", "  python3 script: 1, 1 s", "  swift: 1, 1 s", "[2] ", "failed: Count"] {
            XCTAssertTrue(r.contains(want), "\(want) in \(r)")
        }
        XCTAssertFalse(r.contains("  rm:") || r.contains("  import:") || r.contains("task-notification"), r)
        XCTAssertTrue(run("bbbb2222").out.contains("  git: 1, 2 s"), run("bbbb2222").out)
    }

    func testHowAThingWasDone() {
        let found = run("aaaa1111", "--search", "DEVICECTL").out
        XCTAssertTrue(found.hasPrefix("OK: 1 calls") && found.contains("xcrun devicectl list devices"), found)
        XCTAssertEqual(run("aaaa1111", "--search", "nothing like it").code, 1)
        XCTAssertTrue(run("aaaa1111", "--calls", "2").out.contains("> Exit code 1"))
        XCTAssertEqual(run("aaaa1111", "--calls", "7-9").code, 1)
        XCTAssertEqual(run("aaaa1111", "--calls", "9-7").code, 1)
        XCTAssertTrue(run("aaaa1111", "--story").out.contains("The shop opens."))
        XCTAssertEqual(run("cccc").code, 1)
    }
}
