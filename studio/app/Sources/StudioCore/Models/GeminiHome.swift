// A home folder for one run of Gemini CLI. Since 0.68 it skips a settings file that is passed to it from a folder which is not the system's, so a run had none of
// the studio's tools, and it does not start in a folder that nobody trusted. In a home of its own it finds the run's servers and way of signing in.
@_spi(Internal) import SwilChainCore
import Foundation

enum GeminiHome {
    /// Test hook: where the owner's Gemini CLI keeps its files.
    static var own: () -> String = { Files.join(NSHomeDirectory(), ".gemini") }

    /// Arguments and environment of a run whose settings file is named in `args`. The owner's other files are there as links, so a Google sign-in holds;
    /// conversations are kept with the studio's data, where a later run finds them again. The folder goes with the run's temporary files.
    static func prepare(_ args: [String], _ env: [String: String], keyed: Bool) throws -> (args: [String], env: [String: String]) {
        let mark = "GEMINI_CLI_SYSTEM_SETTINGS_PATH=", fm = FileManager.default
        guard let given = args.first(where: { $0.hasPrefix(mark) }).map({ String($0.dropFirst(mark.count)) }) else { return (args, env) }
        let home = Files.join((given as NSString).deletingLastPathComponent, "home"), dir = Files.join(home, ".gemini"), kept = Files.join(Config.home(), "gemini")
        try Files.mkdir(dir)
        for name in ["tmp", "history"] {
            try Files.mkdir(Files.join(kept, name))
            try? fm.createSymbolicLink(atPath: Files.join(dir, name), withDestinationPath: Files.join(kept, name))
        }
        for name in Files.ls(own()) where !["settings.json", "trustedFolders.json", "tmp", "history"].contains(name) {
            try? fm.createSymbolicLink(atPath: Files.join(dir, name), withDestinationPath: Files.join(own(), name))
        }
        var settings = ConfigFile.value(Files.read(Files.join(own(), "settings.json")) ?? "", [])?.obj ?? [:]
        settings["mcpServers"] = nil                            // agents get the servers that the studio gives them, not the owner's
        settings.merge(JSON.parse(Files.read(given) ?? "")?.obj ?? [:]) { $1 }
        if keyed {
            var security = settings["security"]?.obj ?? [:]
            security["auth"] = ["selectedType": "gemini-api-key"]
            settings["security"] = .object(security)
        }
        try Files.write(Files.join(dir, "settings.json"), JSON.object(settings).dump())
        return (args.filter { !$0.hasPrefix(mark) }, env.merging(["GEMINI_CLI_HOME": home, "GEMINI_CLI_TRUST_WORKSPACE": "true"]) { $1 })
    }
}
