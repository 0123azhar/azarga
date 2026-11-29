// The command a work item's terminal runs (WorkTerminal). TermScreen and Pty live in SwilChainTools; the Mac app draws
// TermScreen and sends keys to Pty (TerminalView.swift).
@_spi(Internal) import SwilChainCore
import Foundation

/// What a work item's terminal runs: its live activity log first, then (Ctrl-C) the owner's shell in the app's folder.
public enum WorkTerminal {
    public static func environment() -> [String: String] {
        var e = SwilChainCore.environment()
        for k in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT"] { e.removeValue(forKey: k) }
        e["TERM"] = "xterm-256color"; e["COLORTERM"] = "truecolor"; e["TERM_PROGRAM"] = "GameStudio"
        if e["LANG"] == nil, e["LC_ALL"] == nil { e["LANG"] = "en_US.UTF-8" }
        return e
    }

    public static func command(_ workId: Int, shell: String? = nil) -> (args: [String], cwd: String) {
        let w = (try? DB.work(workId)).flatMap { $0 }, dir = (try? DB.project(w?["project"].str)).flatMap { $0 }?["workdir"].s ?? ""
        let cwd = Files.isDir(dir) ? dir : NSHomeDirectory()
        let log = Activity.path(workId)
        try? Files.mkdir(Files.join(Config.gsHome(), "logs"))
        if !Files.exists(log) { FileManager.default.createFile(atPath: log, contents: nil) }
        let sh = shell ?? env("SHELL") ?? "/bin/zsh"
        // `trap : INT` keeps this wrapper alive when Ctrl-C ends tail, so it can hand over to the shell.
        let script = #"trap : INT; printf '\033[2mWork #%s: live activity. Press Ctrl-C for a shell in %s\033[0m\n' "$1" "$PWD"; tail -n 500 -F "$2"; trap - INT; echo; exec "$3" -l"#
        return (["/bin/sh", "-c", script, "sh", "\(workId)", log, sh], cwd)
    }
}
