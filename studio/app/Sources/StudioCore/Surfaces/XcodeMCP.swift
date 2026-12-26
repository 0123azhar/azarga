// Xcode's own MCP tools (Xcode 26.3+: `xcrun mcpbridge`) inside the studio's MCP servers, as `xcode_<Tool>`.
// One bridge process per studio process, started on first use. Each role gets a curated subset (XcodeBridge.roleTools):
// build, test, diagnostics, previews and documentation for engineers and QA; crash and performance reports for QA, release
// and the owner. Never exposed: file edits (they would bypass the role's write scope; agents use repo tools), entitlement,
// Info.plist and build-setting changes, device control, the debugger, and opening arbitrary workspaces.
// The studio picks the workspace: it opens the app's .xcodeproj (Apple.xcproject) and injects its identifier, so an agent
// can only touch its own app. Absolute paths in arguments must be inside the app's folder; ".." is refused; crash and
// performance tools are pinned to the app's bundle id. Xcode asks the owner once to approve the `studio` binary
// (Xcode's MCP menu-bar icon, or `sudo xcrun mcp-server approve ID`).
@_spi(Internal) import SwilChainCore
import Foundation

public enum XcodeBridge {
    public static let roleTools: [String: [String]] = {
        let docs = ["DocumentationSearch"]
        let build = ["BuildProject", "GetBuildLog", "XcodeRefreshCodeIssuesInFile", "GetTestList", "RunAllTests", "RunSomeTests", "RenderPreview",
                     "XcodeListSchemes", "XcodeListRunDestinations", "GetTargetBuildSettings", "GetConsoleOutput"]
        let field = ["GetTopCrashIssues", "GetCrashIssueLogs", "GetTopFieldPerformanceIssues", "GetFieldPerformanceIssueLogs"]
        return ["research": docs, "planning": docs, "engineer": docs + build + ["RunCodeSnippet"], "qa": docs + build + field,
                "release": ["GetTargetBuildSettings"] + field, "owner": docs + ["GetTopCrashIssues", "GetTopFieldPerformanceIssues"]]
    }()
    static let pathKeys = ["filePath", "sourceFilePath", "projectPath", "path"]
    static let bundleTools: Set<String> = ["GetTopCrashIssues", "GetCrashIssueLogs", "GetTopFieldPerformanceIssues", "GetFieldPerformanceIssueLogs"]
    static let noWorkspace: Set<String> = ["DocumentationSearch"]

    /// Test hook: answer one JSON-RPC request instead of a real bridge.
    public static var transport: (@Sendable (JSON) throws -> JSON)? {
        get { shared.transport }
        set { shared.transport = newValue }
    }
    public static let shared = StdioMCP("Xcode", client: "game-studio") { ("/usr/bin/xcrun", ["mcpbridge"], nil) }

    public static var isLive: Bool { shared.transport != nil }

    public static var available: Bool {
        guard Connections.isActive("xcode-tools") else { return false }
        return transport != nil || Sh.run(["xcrun", "--find", "mcpbridge"], timeout: 10).code == 0
    }

    /// Workspace identifier for a project file, opening it in Xcode when needed (cached per bridge).
    static func workspace(_ path: String, agent: Bool = false) throws -> String {
        if let w = shared.cache[path] { return w }
        if agent, refusedLately { throw StudioError.value(forAgents) }
        let (text, err) = try shared.call("XcodeOpenWorkspace", ["path": J(path)], timeout: 180)
        if err {
            guard unapproved(text) else { throw StudioError.value(text.cut(400)) }
            remember(refusal: now())
            throw StudioError.value(agent ? forAgents : explain(text))
        }
        remember(refusal: 0)
        guard let id = XcodeBridge.workspaceId(text) else { throw StudioError.value("Xcode opened \(path) but did not say its workspace id: \(text.cut(200))") }
        shared.remember(id, for: path)
        return id
    }

    /// The identifier from XcodeOpenWorkspace's answer (JSON with a workspace identifier, or text naming it).
    static func workspaceId(_ text: String) -> String? {
        if let j = JSON.parse(text) {
            for k in ["workspaceIdentifier", "identifier", "id", "workspaceId"] { if let v = j[k].str ?? j["workspace"][k].str, !v.isEmpty { return v } }
        }
        for pat in [#"(?i)workspace ?identifier\W+([A-Za-z0-9._:-]+)"#, #"(?i)\bid\W+([A-Za-z0-9._:-]{6,})"#] {
            if let r = text.range(of: pat, options: .regularExpression) {
                let m = String(text[r]), parts = m.split(whereSeparator: { !($0.isLetter || $0.isNumber || "._:-".contains($0)) })
                if let last = parts.last { return String(last) }
            }
        }
        return nil
    }

    /// Xcode takes a minute to say that the owner has not approved the studio, and each agent asked it again. For five minutes the
    /// agents hear it at once. The owner's own call always asks Xcode, and an answer from the app's project counts for everybody.
    private static var refusedLately: Bool { ((try? DB.kvGet("xcode_refused")) ?? .null).dbl > now() - 300 }
    private static func remember(refusal at: Double) { try? DB.kvSet("xcode_refused", .double(at)) }
    static let forAgents = "Xcode's own tools are not available: the owner has not approved the studio in Xcode. Do not try them again in this run; "
        + "build and test with apple_build and apple_test, and find and read code with file_outline and file_read"

    static func unapproved(_ text: String) -> Bool { text.contains("waiting for the user to approve") || text.contains("isn't approved") }

    /// Turn Xcode's approval errors into one clear sentence for the owner.
    static func explain(_ text: String) -> String {
        if unapproved(text) {
            return "Xcode needs you to approve the studio once: click Xcode's MCP icon in the menu bar and allow \"game-studio\", then retry"
        }
        return text.cut(400)
    }

    // ---------------------------------------------------------------- tools for a role

    /// Studio tools wrapping the Xcode tools this role may use, for `project` (nil = owner: picks an app per call).
    static func tools(role: String, project: JSON?) -> [MCPServer.Tool] {
        guard let allowed = roleTools[role], available, let listed = try? shared.tools() else { return [] }
        return listed.filter { allowed.contains($0["name"].s) }.map { t in
            let name = t["name"].s
            var schema = t["inputSchema"]
            var props = schema["properties"].obj
            props.removeValue(forKey: "workspaceIdentifier")
            if bundleTools.contains(name), project != nil { props.removeValue(forKey: "bundle_id") }
            if project == nil, !noWorkspace.contains(name) { props["app"] = ["type": "string", "description": "studio app slug"] }
            schema["properties"] = .object(props)
            var req = schema["required"].strings.filter { $0 != "workspaceIdentifier" && !(project != nil && $0 == "bundle_id") }
            if project == nil, props["app"] != nil { req.append("app") }
            schema["required"] = J(req)
            let desc = "Xcode: " + (t["description"].str ?? name).cut(600)
            return MCPServer.Tool(name: "xcode_\(name)", desc: desc, params: [], schema: schema) { args in
                try run(name, args, project: project)
            }
        }
    }

    static func run(_ name: String, _ given: JSON, project: JSON?) throws -> String {
        var args = given
        var p = project
        if p == nil, let slug = args["app"].str {
            guard let found = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
            p = found
        }
        args = .object(args.obj.filter { $0.key != "app" && $0.key != "workspaceIdentifier" })
        if let p = p {
            let root = Files.resolve(p["workdir"].s)
            for k in pathKeys {
                guard let v = args[k].str else { continue }
                if v.split(separator: "/").contains("..") { throw StudioError.value("\(k): '..' is not allowed") }
                if v.hasPrefix("/") {
                    let full = Files.resolve(v)
                    guard full == root || full.hasPrefix(root + "/") else { throw StudioError.value("\(k) must be inside the app's folder") }
                }
            }
            if bundleTools.contains(name) {
                guard !p["bundle_id"].s.isEmpty else { throw StudioError.value("the app has no bundle id yet") }
                args["bundle_id"] = p["bundle_id"]
            }
            if !noWorkspace.contains(name) {
                let (proj, _) = Apple.xcproject(p)
                if proj.isEmpty { throw StudioError.value("no .xcodeproj in \(p["slug"].s)") }
                args["workspaceIdentifier"] = J(try workspace(Files.join(root, Apple.container(p, proj)[1]), agent: project != nil))
            }
        } else if !noWorkspace.contains(name) {
            throw StudioError.value("give the app")
        }
        let long: Set<String> = ["BuildProject", "RunAllTests", "RunSomeTests", "RenderPreview", "RunCodeSnippet"]
        let (text, err) = try shared.call(name, args, timeout: long.contains(name) ? 1800 : 180)
        if !err, args["workspaceIdentifier"].truthy, refusedLately { remember(refusal: 0) }                // approved, although the workspace was known
        return MCPServer.fmt(!err, "xcode \(name)\(err ? ": " + explain(text).cut(200) : "")", err ? nil : J(text))
    }
}
