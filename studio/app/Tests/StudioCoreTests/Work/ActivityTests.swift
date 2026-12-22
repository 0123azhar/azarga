import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainStore
import Foundation

final class ActivityTests: XCTestCase {
    func testSummarize() {
        XCTAssertEqual(Activity.summarize(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"a.swift"}}]}}"#), "🔧 Edit a.swift")
        XCTAssertEqual(Activity.summarize(#"{"type":"item.started","item":{"type":"command_execution","command":"swift test"}}"#), "🔧 $ swift test")
        XCTAssertEqual(Activity.summarize(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__studio__file_read","input":{"path":"a.swift"}}]}}"#), "🔧 file_read a.swift")
        XCTAssertEqual(Activity.summarize(#"{"type":"item.started","item":{"type":"mcp_tool_call","server":"studio","tool":"term_run","arguments":{"command":"swift test"}}}"#), "🔧 term_run swift test")
        XCTAssertEqual(Activity.summarize(#"{"type":"item.completed","item":{"type":"agent_message","text":"done"}}"#), "💬 done")
        XCTAssertNil(Activity.summarize(#"{"type":"rate_limit_event"}"#))
        XCTAssertNil(Activity.summarize("not json"))
    }
}

final class RunStepTests: XCTestCase {
    func testEntryHonoursStart() {
        XCTAssertEqual(Workflow.entry(["kind": "feature", "payload": #"{"start":"build"}"#]), "build")
        XCTAssertEqual(Workflow.entry(["kind": "feature", "payload": #"{"start":"nope","plan":true}"#]), "plan")
        XCTAssertEqual(Workflow.entry(["kind": "product", "payload": ["start": "decide"]]), "decide")
    }
}

final class ActivitySummaryContractTests: ContractBase {
    func testActivitySummaries() {
        let all = Fixtures.claudeOK + Fixtures.claudeFail + Fixtures.codexOK + Fixtures.codexFail + Fixtures.geminiOK + Fixtures.geminiFail
        assertGolden("activity.summarize", .array(all.map { l in [l["type"], Activity.summarize(l.dump()).map { J($0) } ?? .null] }))
    }
}
