// A2A (Agent2Agent protocol, v1.0 with v0.3 aliases): other agents delegate to the studio over the remote endpoint (Remote.swift).
//   GET  /.well-known/agent-card.json   public Agent Card (header or query A2A-Version: 0.3 gives the v0.3 card)
//   POST /a2a                           JSON-RPC 2.0 with the remote OAuth bearer token (same sign-in as the MCP connector)
// The protocol is SwilChainA2A's A2AServer (Wiring.a2a); this facade is the studio's configuration of it. A text message is one
// Studio agent turn on channel "a2a" (owner tools only, no shell/files; release approvals stay on the Mac); a data part
// {"tool": NAME, "args": {...}} runs one owner tool at once. SendMessage waits up to 90 s (Cloudflare cuts responses at 100 s);
// a longer turn comes back WORKING and the caller polls GetTask. Turns run one at a time, at most 5 waiting.
// Tasks belong to the signed-in client that sent them; at most 100 are kept, finished ones for 7 days.
@_spi(Internal) import SwilChainA2A
import Foundation

public enum A2A {
    static let key = "a2a"                                       // kv: {tasks: {id: task}, context: contextId of the agent conversation}
    static let maxTasks = 100, keepFor = 7 * 86400.0, maxWaiting = 5, maxText = 20_000
    static var waitCap = 90.0                                    // tests shorten it
    static let terminal = A2AServer.terminal
    static var server = Wiring.a2a

    static let studioCard = A2ACard(
        name: "Game Studio",
        description: "Autonomous product studio on the owner's Mac that plans, builds, tests and ships Apple-platform apps and games.",
        skills: [
            ["id": "studio-agent", "name": "Studio agent", "tags": ["studio", "apps", "games", "xcode", "godot"],
             "description": "Ask or instruct the studio in plain language: what it is doing, queue and steer work, apps, models, usage, restore points, sync. It acts only through the studio's owner tools; release, signing and upload approvals stay with the owner.",
             "examples": ["What is the studio working on?", "Queue a fix for the crash on launch in MyGame", "Which models are close to their quota?"],
             "inputModes": ["text/plain"], "outputModes": ["text/plain"]],
            ["id": "owner-tool", "name": "Owner tool call", "tags": ["tools", "automation"],
             "description": "Run one owner tool directly with a data part {\"tool\": NAME, \"args\": {...}}. GET /api/v1/actions lists the tools and their input schemas.",
             "examples": ["{\"tool\": \"list_work\", \"args\": {\"app\": \"MyGame\"}}"],
             "inputModes": ["application/json"], "outputModes": ["text/plain"]],
        ],
        defaultInputModes: ["text/plain", "application/json"],
        oauth: .init(scheme: "studio", scopes: ["studio": "Run the studio as its owner"]))

    static let texts: A2AServer.Texts = {
        var t = A2AServer.Texts()
        t.busy = "The studio already has {n} messages waiting; send this again when they finish."
        t.cannotStop = "a running Studio agent turn cannot be stopped; poll GetTask"
        t.failed = "The Studio agent could not answer: "
        t.restarted = "Remote access restarted before this finished; send the message again."
        return t
    }()

    static func load() -> JSON { try! Blocking.wait { await Wiring.a2aTasks.load() } }
    @discardableResult
    static func mutate<T: Sendable>(_ f: @escaping @Sendable (inout JSON) -> T) -> T { try! Blocking.wait { await Wiring.a2aTasks.mutate(f) } }
    /// Remote access (re)started: turns that were running in a previous process will never finish.
    static func recover() { server.recover() }
    static func card(_ issuer: String, v03: Bool) -> JSON { studioCard.json(issuer: issuer, v03: v03) }
    static func cardResponse(_ r: Remote.Request, issuer: String) -> Remote.Response { server.cardResponse(r, issuer: issuer) }
    /// One JSON-RPC request from an authenticated client; data parts run on `mcp`.
    static func rpc(_ r: Remote.Request, client: String, mcp: OwnerMCP) -> Remote.Response {
        server.rpc(r, client: client, tool: { mcp.call($0, $1) })
    }
}
