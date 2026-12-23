// The text that crosses the border between GitHub and the studio. What comes in goes to agents, so it has to be what the owner could read on the
// page. What goes out is public in a public repository, so it names results and leaves out logs, devices and the folders of this Mac.
@_spi(Internal) import SwilChainCore
import Foundation

extension Factory {
    /// Text from GitHub as a reader sees it there: without comments and without characters that nobody can see.
    static func plain(_ s: String) -> String {
        let seen = String(String.UnicodeScalarView(s.unicodeScalars.filter { !hidden($0.value) })).replacingOccurrences(of: "\r\n", with: "\n")
        // An unclosed comment hides all the rest. `[x]: # (text)` is a link that goes nowhere, and shows nothing.
        return Rx(#"(?m)^ {0,3}\[[^\]\n]+\]: *(?:#|<>)[^\n]*$"#).sub(Rx(#"<!--[\s\S]*?(?:-->|\z)"#).sub(seen, ""), "").trimmed
    }

    /// Zero width, text direction, tags and variation selectors that no emoji uses. The joiners of emoji and scripts stay.
    private static func hidden(_ c: UInt32) -> Bool {
        switch c {
        case 0x00AD, 0x200B, 0x200E...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF, 0xE0000...0xE0FFF: true
        default: false
        }
    }

    private static let localPath = Rx(#"(?<![A-Za-z0-9_.~-])/(?:Volumes|Users|private|var|tmp)/"#)

    /// Text for GitHub: files of the app by their path in the repository, and no line that names another place on this Mac.
    static func publicText(_ s: String, _ p: JSON) -> String {
        var out = DB.redact(s)
        for root in [p["workdir"].s, p["repo"].s].sorted(by: { $0.count > $1.count }) where root.count > 1 {
            out = out.replacingOccurrences(of: root + "/", with: "").replacingOccurrences(of: root, with: "the app's folder")
        }
        return out.lines.filter { !localPath.test($0) }.joined(separator: "\n").trimmed
    }

    static func publicTitle(_ row: JSON, _ p: JSON) -> String { firstNonEmpty(publicText(row["title"].s, p), "Work #\(row["work_id"].int) of Game Studio") }

    /// What the pull request says.
    static func body(_ row: JSON, _ w: JSON, _ p: JSON) throws -> String {
        let st = JSON.parse(try DB.one("SELECT state FROM wf WHERE work_id=?", w["id"])?["state"].str) ?? [:]
        // A command of the owner's is named, not quoted: it can hold paths and keys.
        let checks = try DB.q("SELECT DISTINCT CASE kind WHEN 'command' THEN check_name ELSE target END AS name FROM evidence WHERE work_id=? AND result='pass' "
            + "AND kind IN (\(Proof.checkKinds.sorted().map { "'\($0)'" }.joined(separator: ","))) ORDER BY name", w["id"])
        var out = [publicText(st["build"]["summary"].s, p)]
        if let n = row["issue"].optInt { out.append("Closes #\(n)") }
        let asked = Workflow.requestedCriteria(w).map { publicText($0, p) }.filter { !$0.isEmpty }
        if !asked.isEmpty { out.append("Asked for:\n" + asked.map { "- \($0)" }.joined(separator: "\n")) }
        var proof = checks.isEmpty ? [] : [publicText("Checks passed: \(checks.map { $0["name"].s.cut(80) }.joined(separator: ", ")).", p)]
        let open = try findings(row).count
        if open > 0 { proof.append("The review left \(open) finding\(open == 1 ? "" : "s") open.") } else if st["qa"]["passed"].truthy { proof.append("Reviewed by an agent that did not write it.") }
        out.append(proof.joined(separator: " "))
        out.append("Work #\(w["id"].int) of Game Studio.")
        return out.filter { !$0.isEmpty }.joined(separator: "\n\n") + "\n"
    }
}
