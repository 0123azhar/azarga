// The studio agent: owner-tools-only runs, conversation continuity per channel, and its manual reader.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class StudioAgentTests: Base {
    var calls: [(String, String?, String, String?, String)] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = try project()
        calls = []
        StudioAgent.runner = { [unowned self] text, session, provider, effort, channel in
            calls.append((text, session, provider, effort, channel))
            return ("reply to \(text)", "s-\(calls.count)", provider)
        }
    }

    func testConversationContinuesThenResets() throws {
        let r = try StudioAgent.ask("what is running?", provider: "codex")
        XCTAssertEqual(r["reply"].s, "reply to what is running?")
        _ = try StudioAgent.ask("and then?")
        XCTAssertEqual(calls[1].1, "s-1")                          // resumes the same provider session
        XCTAssertEqual(calls[1].4, "app")
        XCTAssertEqual(StudioAgent.status()["history"].arr.count, 4)
        StudioAgent.reset()
        XCTAssertTrue(StudioAgent.status()["history"].arr.isEmpty)
        _ = try StudioAgent.ask("fresh")
        XCTAssertNil(calls[2].1)
        XCTAssertEqual(StudioAgent.status("phone")["history"].arr.count, 0)   // channels are separate
    }

    func testMarkdownReplyIsPersistedVerbatimForAgentTranscript() throws {
        StudioAgent.runner = { _, _, _, _, _ in ("## Status\n\n- **Ready**\n\n```swift\nlet answer = 42\n```", "s-markdown", "codex") }

        _ = try StudioAgent.ask("show status", provider: "codex")

        let history = StudioAgent.status()["history"].arr
        XCTAssertEqual(history.last?["text"].s, "## Status\n\n- **Ready**\n\n```swift\nlet answer = 42\n```")
    }

    func testExistingTranscriptLoadsAndResetKeepsSelectedEngine() throws {
        let reply = "Existing **history** must remain selectable and copyable."
        StudioAgent.runner = { _, _, engine, _, _ in (reply, "legacy-session", engine) }
        try StudioAgent.setProvider("codex:gpt-5.6-terra")
        _ = try StudioAgent.ask("load the existing conversation")

        let beforeReset = StudioAgent.status()
        XCTAssertEqual(beforeReset["history"].arr.map { $0["role"].s }, ["owner", "agent"])
        XCTAssertEqual(beforeReset["history"].arr.last?["text"].s, reply)
        XCTAssertEqual(beforeReset["provider"].s, "codex:gpt-5.6-terra")

        StudioAgent.reset()
        let afterReset = StudioAgent.status()
        XCTAssertTrue(afterReset["history"].arr.isEmpty)
        XCTAssertEqual(afterReset["provider"].s, "codex:gpt-5.6-terra")
    }

    func testAgentRequestCancellationStopsTheChildProcess() {
        let token = Sh.CancellationToken()
        let ready = Files.join(tmp, "ready")
        XCTAssertTrue(FileManager.default.createFile(atPath: ready, contents: nil))
        let fd = open(ready, O_EVTONLY)
        XCTAssertGreaterThanOrEqual(fd, 0)
        guard fd >= 0 else { return }
        let childStarted = expectation(description: "child wrote its ready marker")
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .global())
        watcher.setEventHandler { childStarted.fulfill() }
        watcher.setCancelHandler { close(fd) }
        watcher.activate()
        defer { watcher.cancel() }
        let result = expectation(description: "cancelled request completes")
        let exitCode = Locked<Int32>(0)
        DispatchQueue.global().async {
            exitCode.v = Sh.run(["/bin/sh", "-c", "echo ready > \"$1\"; exec sleep 30", "child", ready],
                                timeout: 15, cancellation: token).code
            result.fulfill()
        }
        wait(for: [childStarted], timeout: 5)
        token.cancel()
        wait(for: [result], timeout: 5)
        XCTAssertLessThan(exitCode.v, 0)
    }

    /// The window gave up after 16 minutes, but the agent may work for an hour on each provider that it turns to.
    func testTheWindowWaitsAsLongAsTheAgentMayTake() throws {
        XCTAssertEqual(StudioAgent.longest, 2 * 900 + 60)
        try StudioAgent.setDirect(true)
        XCTAssertEqual(StudioAgent.longest, 2 * 3600 + 60)
        XCTAssertEqual(CLI.reason("asking claude\nFAIL: claude is out of quota until 05:00\nmore"), "claude is out of quota until 05:00")
        XCTAssertEqual(CLI.reason("  zsh: command not found: studio\n"), "zsh: command not found: studio")
    }

    func testGuideReadsManualsAndIsAnOwnerTool() {
        XCTAssertTrue(Guide.answer(nil).hasPrefix("OK: capabilities"))
        XCTAssertTrue(Guide.answer("restore points").contains("## "))
        XCTAssertTrue(OwnerMCP().toolNames.contains("studio_guide"))
    }

    func testRealRunHasNoShellOrFileTools() {
        let spec = RunSpec(prompt: "x", cwd: "/tmp")
        XCTAssertTrue(spec.tools.isEmpty)                            // the agent's spec only adds mcpRole "owner"
    }

    func testEngineSplitsProviderAndModel() {
        XCTAssertTrue(StudioAgent.split("claude:opus") == ("claude", "opus"))
        XCTAssertTrue(StudioAgent.split("codex") == ("codex", nil))
        XCTAssertTrue(StudioAgent.choices().allSatisfy { Providers.names().contains(StudioAgent.split($0).0) })
    }

    func testSpecificClaudeAndCodexModelVersionsPersistAndRun() throws {
        let engine = "claude:claude-opus-5-5"
        try Config.set("providers.claude.model_list", ["haiku", "sonnet", "opus"])
        XCTAssertTrue(StudioAgent.choices().contains("claude:claude-fable-5-2")) // shipped IDs survive an old persisted list
        XCTAssertTrue(StudioAgent.choices().contains(engine))
        try StudioAgent.setProvider(engine)
        XCTAssertEqual(StudioAgent.status()["provider"].s, engine)

        _ = try StudioAgent.ask("use the selected engine")
        XCTAssertEqual(calls.last?.2, engine)

        let codex = "codex:gpt-5.6-terra"
        XCTAssertTrue(StudioAgent.choices().contains(codex))
        try StudioAgent.setProvider(codex)
        _ = try StudioAgent.ask("switch exact engine")
        XCTAssertEqual(calls.last?.2, codex)
    }

    func testSelectedEffortIsPassedToAdapter() throws {
        try StudioAgent.setProvider("codex")
        try StudioAgent.setEffort("high")
        _ = try StudioAgent.ask("use high effort")
        XCTAssertEqual(calls.last?.2, "codex")
        XCTAssertEqual(calls.last?.3, "high")
        XCTAssertEqual(StudioAgent.status()["effort"].s, "high")
    }

}
