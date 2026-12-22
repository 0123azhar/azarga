// Explicit owner preferences: structured rows looked up directly by app, never searched or embedded. A preference for project ""
// applies to every app; an app's own value for the same key wins. They are added to every specialist prompt within a fixed budget.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Prefs {
    static let maxChars = 1500

    /// Save a preference (project "" = every app). An empty value removes it.
    public static func set(_ project: String, _ key: String, _ value: String) throws {
        let key = key.trimmed, value = value.trimmed
        guard !key.isEmpty, key.count <= 80, value.count <= 400 else { throw StudioError.value("a preference needs a key (up to 80 characters) and a value up to 400 characters") }
        if DB.secretVal.test(key + " " + value) { throw StudioError.value("this looks like a credential; preferences are added to prompts, so it was not saved") }
        if !project.isEmpty, try DB.project(project) == nil { throw StudioError.value("unknown project \(project)") }
        if value.isEmpty { try DB.x("DELETE FROM prefs WHERE project=? AND key=?", project, key) }
        else { try DB.x("INSERT OR REPLACE INTO prefs(project,key,value,updated) VALUES(?,?,?,?)", project, key, value, now()) }
        try DB.audit(value.isEmpty ? "pref.removed" : "pref.set", project: project.isEmpty ? nil : project, ref: key)
    }

    /// Preferences in effect for one app (its own plus the global ones it does not override), or every row when `project` is nil.
    public static func list(_ project: String? = nil) throws -> [JSON] {
        guard let p = project else { return try DB.q("SELECT project, key, value, updated FROM prefs ORDER BY project, key") }
        return try DB.q("SELECT project, key, value, updated FROM prefs a WHERE project=? OR (project='' AND NOT EXISTS "
            + "(SELECT 1 FROM prefs b WHERE b.project=? AND b.key=a.key)) ORDER BY key", p, p)
    }

    /// Prompt block with the preferences in effect, or "".
    static func forPrompt(_ project: String) -> String {
        var out = ""
        for p in (try? list(project)) ?? [] {
            let line = "- \(p["key"].s): \(p["value"].s.replacingOccurrences(of: "\n", with: " "))\n"
            if out.count + line.count > maxChars { break }
            out += line
        }
        return out.isEmpty ? "" : "OWNER PREFERENCES (standing choices; follow them unless the task says otherwise):\n" + out + "\n"
    }
}
