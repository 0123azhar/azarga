// Studio's own development tools for agents, served by the role MCP server instead of each provider's built-in tools:
// files (AgentFiles), a sandboxed terminal on a pty (AgentTerm + Seatbelt) and the web (AgentWeb). One implementation, the same
// limits and audit trail for Claude, Codex and Gemini; the owner watches the commands in the work item's terminal window.
// The implementations live in SwilChainTools; these facades bind them to the studio's settings (Wiring.swift).
@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainTools
import Foundation

/// macOS sandbox for agent commands (`Wiring.sandbox`): writes only inside the app's folder (never `.git`) and build caches, no reads
/// of credentials or the studio's own data, no network unless the owner allows it (`terminal.network`).
public enum Seatbelt {
    public static let exe = Sandbox.exe
    public static var available: Bool { Wiring.sandbox.available }
    static func real(_ path: String) -> String { Sandbox.real(path) }
    public static func profile(root: String, network: Bool? = nil) -> String { Wiring.sandbox.profile(root: root, network: network) }
    /// The command line that runs `script` in a shell, sandboxed when the sandbox is available.
    public static func shell(_ script: String, root: String) -> [String] { Wiring.sandbox.shell(script, root: root) }
}

extension AgentTerm {
    /// A terminal in the studio's sandbox whose commands show in the work item's activity log.
    public init(root: String, workId: Int?) {
        self.init(root: root, sandbox: Wiring.sandbox, log: workId.map { w in { @Sendable (line: String) in Activity.append(w, line) } })
    }
}

/// Web pages and search for research agents (`Wiring.web`). Everything returned is untrusted data.
public enum AgentWeb {
    /// Test hook: (url) -> (status, body).
    static var fetcher: WebTools.Fetch = WebTools.httpFetch

    public static func plain(_ html: String) -> String { WebTools.plain(html) }
    public static func fetch(_ url: String, offset: Int = 0, max: Int = 6000) throws -> String { try Wiring.web.fetch(url, offset: offset, max: max) }
    public static func search(_ query: String, k: Int = 6) throws -> String { try Wiring.web.search(query, k: k) }
}

/// The owner's own view of an app's files (the Files tab of a work item's window): browse, read and save inside the app folder.
public enum OwnerFiles {
    static func resolve(_ root: String, _ rel: String) throws -> String {
        let base = Files.resolve(root), full = Files.resolve(Files.join(base, rel))
        guard !rel.isEmpty, full.hasPrefix(base + "/") else { throw StudioError.value("path is outside the app folder") }
        let r = String(full.dropFirst(base.count + 1))
        if r.lowercased() == ".git" || r.lowercased().hasPrefix(".git/") { throw StudioError.value("git internals are off limits") }   // the disk ignores case
        return full
    }

    /// Every file git does not ignore, sorted, and the ones that differ from the last commit.
    public static func list(_ root: String) -> (files: [String], changed: Set<String>) {
        let base = Files.resolve(root)
        guard Files.isDir(base) else { return ([], []) }
        var files: [String]
        if AgentFiles.isRepo(base) {
            files = Git.names(base, "ls-files", "-co", "--exclude-standard")
        } else {
            files = (FileManager.default.enumerator(atPath: base)?.compactMap { $0 as? String } ?? []).filter { !Files.isDir(Files.join(base, $0)) }
        }
        return (files.filter { Files.exists(Files.join(base, $0)) }.sorted(), Set(Git.changed(base)))
    }

    public static func read(_ root: String, _ rel: String) throws -> String { try AgentFiles.text(try resolve(root, rel), rel) }

    /// Save the owner's edit of a file. `opened` is the text it started from: when the file says something else by now, an agent has
    /// changed it, and saving would silently undo that.
    public static func save(_ root: String, _ rel: String, _ text: String, opened: String) throws {
        let full = try resolve(root, rel)
        guard (try? read(root, rel)) == opened else { throw StudioError.runtime("not saved: the file has changed since you opened it. Copy your text, then press Revert to see it") }
        try Files.write(full, text)
        _ = try? DB.audit("owner.file.saved", ref: rel, ["bytes": .int(text.utf8.count)])
    }
}

/// The file that the owner has open in the Files tab. The app keeps it outside the view, so an edit outlives the tab and the window.
public struct OpenFile {
    public let root: String
    public private(set) var name: String?
    public var text = ""
    public private(set) var note = ""
    private var saved = ""

    public init(_ root: String) { self.root = root }

    public var unsaved: Bool { name != nil && text != saved }

    /// Show another file; refused while this one has an edit that is not saved.
    public mutating func open(_ file: String) {
        guard !unsaved else { if file != name { note = "Save or revert \((name! as NSString).lastPathComponent) first" }; return }
        read(file)
    }

    /// What the file says by now, unless it has an edit that is not saved: an agent may have changed it while nobody looked.
    public mutating func refresh() { if !unsaved, let name { read(name) } }

    /// Back to what the file says now. The edit goes even when the file cannot be read any more: otherwise it would keep every other file
    /// from opening.
    public mutating func revert() { text = saved; if let name { read(name) } }

    /// False, with the reason in `note`, when nothing was written.
    @discardableResult public mutating func save() -> Bool {
        guard let name else { return true }
        do { try OwnerFiles.save(root, name, text, opened: saved) } catch { note = "\(error)"; return false }
        saved = text; note = "Saved \(fmtTime(now(), "HH:mm:ss"))"
        return true
    }

    private mutating func read(_ file: String) {
        do { text = try OwnerFiles.read(root, file); saved = text; name = file; note = "" } catch { note = "\(error)" }
    }
}
