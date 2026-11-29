@_spi(Internal) import SwilChainCore
@testable import StudioCore

/// Stream fixtures in the shapes the CLIs print (ProvidersTests has the captured originals). Reset times are far in the future so the
/// digests never depend on today's date.
enum Fixtures {
    static let farReset = 4_102_444_800.0                      // 2100-01-01
    static let claudeLimits: JSON = ["status": "allowed", "resetsAt": .double(farReset), "rateLimitType": "five_hour", "overageStatus": "rejected",
                                     "isUsingOverage": false,
                                     "unifiedWindows": ["five_hour": ["utilization": 0.25, "resetsAt": .double(farReset), "status": "allowed"],
                                                        "seven_day": ["utilization": 0.61, "resetsAt": .double(farReset + 86400), "status": "allowed"]]]
    static let codexLimits: JSON = ["ordinaryUsageAllowed": true,
                                    "rateLimits": ["limitId": "codex", "primary": ["usedPercent": 2, "windowDurationMins": 300, "resetsAt": .double(farReset)],
                                                   "secondary": ["usedPercent": 82, "windowDurationMins": 10080, "resetsAt": .double(farReset + 86400)],
                                                   "credits": ["hasCredits": false, "balance": "0"], "planType": "plus", "rateLimitReachedType": .null]]

    static let claudeOK: [JSON] = [
        ["type": "system", "subtype": "init", "session_id": "S1", "model": "claude-sonnet"],
        ["type": "assistant", "message": ["content": [["type": "thinking", "thinking": "Look at the launch path first"],
                                                      ["type": "text", "text": "Reading the app delegate"],
                                                      ["type": "tool_use", "id": "t1", "name": "mcp__studio__file_read", "input": ["path": "App/a.swift"]]]]],
        ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t1", "content": "OK: App/a.swift"]]]],
        ["type": "assistant", "message": ["content": [["type": "tool_use", "id": "t2", "name": "mcp__studio__term_run", "input": ["command": "swift test"]]]]],
        ["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": "t2", "is_error": true, "content": "FAIL: exit 1"]]]],
        ["type": "rate_limit_event", "rate_limit_info": claudeLimits],
        ["type": "result", "is_error": false, "result": "fixed", "session_id": "S1", "structured_output": ["summary": "fixed the crash"],
         "usage": ["input_tokens": 12, "cache_creation_input_tokens": 1200, "cache_read_input_tokens": 3400, "output_tokens": 76], "total_cost_usd": 0.0123],
    ]
    static let claudeFail: [JSON] = [
        ["type": "system", "subtype": "api_retry", "error": "rate_limit"],
        ["type": "result", "is_error": true, "result": "Claude AI usage limit reached"],
    ]
    static let codexOK: [JSON] = [
        ["type": "thread.started", "thread_id": "T1"],
        ["type": "turn.started"],
        ["type": "item.completed", "item": ["id": "i0", "type": "reasoning", "text": "Plan the change"]],
        ["type": "item.started", "item": ["id": "i1", "type": "command_execution", "command": "ls -la", "status": "in_progress"]],
        ["type": "item.completed", "item": ["id": "i1", "type": "command_execution", "command": "ls -la", "aggregated_output": "total 0", "exit_code": 0, "status": "completed"]],
        ["type": "item.started", "item": ["id": "i2", "type": "mcp_tool_call", "server": "studio", "tool": "file_read", "arguments": ["path": "App/a.swift"], "status": "in_progress"]],
        ["type": "item.completed", "item": ["id": "i2", "type": "mcp_tool_call", "server": "studio", "tool": "file_read", "arguments": ["path": "App/a.swift"],
                                            "result": ["content": [["type": "text", "text": "FAIL: no such file"]]], "status": "failed"]],
        ["type": "item.started", "item": ["id": "i3", "type": "mcp_tool_call", "server": "github", "tool": "search_code", "arguments": ["query": "AppDelegate"], "status": "in_progress"]],
        ["type": "item.completed", "item": ["id": "i3", "type": "mcp_tool_call", "server": "github", "tool": "search_code", "status": "completed"]],
        ["type": "item.started", "item": ["id": "i4", "type": "web_search", "query": "swift testing async"]],
        ["type": "item.completed", "item": ["id": "i4", "type": "web_search", "query": "swift testing async"]],
        ["type": "item.completed", "item": ["id": "i5", "type": "file_change", "changes": [["path": "App/a.swift", "kind": "update"]], "status": "completed"]],
        ["type": "item.completed", "item": ["id": "i6", "type": "agent_message", "text": "{\"summary\": \"fixed the crash\"}"]],
        ["type": "turn.completed", "usage": ["input_tokens": 1200, "cached_input_tokens": 1000, "output_tokens": 80]],
    ]
    static let codexFail: [JSON] = [
        ["type": "thread.started", "thread_id": "T2"],
        ["type": "error", "message": "stream disconnected before completion"],
        ["type": "turn.failed", "error": ["message": "You've hit your usage limit."]],
    ]
    static let geminiOK: [JSON] = [
        ["type": "init", "session_id": "G1", "model": "gemini-2.5-pro"],
        ["type": "message", "role": "user", "content": "Fix the crash on launch"],
        ["type": "message", "role": "assistant", "content": "{\"summary\": ", "delta": true],
        ["type": "tool_use", "tool_name": "read_file", "tool_id": "g1", "parameters": ["path": "App/a.swift"]],
        ["type": "tool_result", "tool_id": "g1", "status": "success", "output": "let a = 1"],
        ["type": "message", "role": "assistant", "content": "\"fixed the crash\"}", "delta": true],
        ["type": "result", "status": "success", "stats": ["input_tokens": 900, "output_tokens": 40, "cached": 100]],
    ]
    static let geminiFail: [JSON] = [["type": "error", "message": "Please sign in with Google to continue"]]
}

let CLAUDE_RL = JSON.parse("""
{"status": "allowed", "resetsAt": 1794619200, "rateLimitType": "five_hour", "overageStatus": "rejected",
 "overageDisabledReason": "org_level_disabled", "isUsingOverage": false,
 "unifiedWindows": {"five_hour": {"utilization": 0.25, "resetsAt": 1794619200, "status": "allowed"},
                    "seven_day": {"utilization": 0.61, "resetsAt": 1794740400, "status": "allowed"}}}
""")!
let CODEX_RL = JSON.parse("""
{"ordinaryUsageAllowed": true, "rateLimits": {"limitId": "codex", "primary": {"usedPercent": 2, "windowDurationMins": 300,
 "resetsAt": 1794619981}, "secondary": {"usedPercent": 82, "windowDurationMins": 10080, "resetsAt": 1795009702},
 "credits": {"hasCredits": false, "balance": "0"}, "planType": "plus", "rateLimitReachedType": null},
 "rateLimitResetCredits": {"availableCount": 3}}
""")!

final class FakeStream {
    let lines: [JSON], code: Int32, why: String
    var args: [String] = []
    init(_ lines: [JSON], code: Int32 = 0, why: String = "") {
        self.lines = lines
        self.code = code
        self.why = why
    }

    func install() {
        Providers.streamer = { [self] args, _, _, _, _, onLine in
            self.args = args
            for l in lines { try onLine(l.dump()) }
            return (code, why, "")
        }
    }

    func after(_ flag: String) -> String? { args.firstIndex(of: flag).map { args[$0 + 1] } }
}
