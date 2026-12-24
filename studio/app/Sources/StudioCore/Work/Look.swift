// How a changed screen looks, judged on the running app against marks that the builder knows beforehand. "Does it look good?" gets a yes
// from most reviewers; five numbers with what was seen for each do not, and one below its pass mark fails the work like a failed criterion.
// A fix is not judged: a wrong label must not wait for a new design.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Look {
    struct Mark: Sendable { let id: String, pass: Int, asks: String }

    /// Scores go from 1 to 5. Where agents do well by themselves (craft, use) the mark finds slips; design and character are where they
    /// settle for the template.
    static let marks = [
        Mark(id: "design", pass: 4, asks: "colour, type, spacing and motion form one look that fits what this app is for, and the eye goes first to what matters most on the screen"),
        Mark(id: "character", pass: 3, asks: "decisions made for this app and its owner; not a stock list, default tint and SF Symbol on every row"),
        Mark(id: "craft", pass: 4, asks: "alignment, even spacing, contrast of 4.5:1 for text, 44 pt targets, light and dark, and nothing cut off at the largest text size"),
        Mark(id: "use", pass: 4, asks: "someone new finds and finishes the main task without guessing, and empty, loading and error states say what to do"),
    ]

    /// Two reports as they should read, so that a 3 means the same to every reviewer.
    static let examples = "Example, a timer whose screen is a default List with a blue toolbar button: design 3 (tidy, but the running time is no larger than its label), "
        + "character 2 (nothing says what this app is for), craft 4 (aligned, readable in dark), use 4. It fails. "
        + "Example, the same timer with the time filling the width, one warm accent used only for what can be tapped, and a ring that empties: design 5, character 4, "
        + "craft 3 (at the largest text size the time is cut off), use 5. It fails on craft alone."

    /// Whether this work is judged by its look: it changed a screen of an Apple app and is no fix.
    static func applies(_ w: JSON, _ p: JSON, files: [String]) -> Bool {
        w["kind"].s != "fix" && Checks.commands(p).isEmpty && files.contains { f in
            f.hasSuffix(".swift") && !f.contains("Tests/") && drawsRx.test(Files.read(Files.join(p["workdir"].s, f)) ?? "")
        }
    }
    private static let drawsRx = Rx(":\\s*(some\\s+)?(View|UIView|NSView|UIViewController|NSViewController|Widget)\\b")

    private static func phone(_ p: JSON) -> Bool { !Set(p["platforms"].strings).isDisjoint(with: ["ios", "ipados"]) }

    private static var list: String { marks.map { "\($0.id) (pass \($0.pass)): \($0.asks)" }.joined(separator: "\n- ") }

    /// For the builder, before anything is built.
    static func brief(_ w: JSON, _ p: JSON) -> String {
        guard w["kind"].s != "fix" else { return "" }
        let picture = "\nIF YOU MAKE A PICTURE (an app icon, artwork): look at it with image_view, large and as small as it is used, and correct it before you finish.\n"
        guard Checks.commands(p).isEmpty else { return picture }
        return "\n\nIF YOU CHANGE A SCREEN: an independent reviewer looks at it in the running app and scores it from 1 to 5. One score below its pass mark fails the work:\n- \(list)\n" + picture
    }

    /// For the reviewer. No tool changes the appearance or text size of a Mac app, because those are the owner's own settings.
    static func review(_ p: JSON) -> String {
        let sim = phone(p)
        return "\nTHE LOOK: this work changed a screen. Open the app (ui_launch, ui_view), look at each changed screen "
            + (sim ? "in light and dark and at the largest text size (ui_view with appearance and text_size), " : "as this Mac shows it (its other appearance and text sizes cannot be shown: do not list them as missed), ")
            + "and fill `look` with one entry for each mark. Score what you saw, never what the code intends; name the screen and what is there. What you could not see goes "
            + "into `missed`, with the reason, and never lowers a score; leave out a mark of which you saw nothing. When you hesitate between two scores, give the lower one.\n- \(list)\n\(examples) "
            + "If the app cannot be opened, leave `look` empty and say why in the summary.\n"
    }

    /// For the reviewer of new pictures. They were made without a look at them, and measured: one had the right size and was cut off by the edge.
    static func pictures(_ w: JSON, _ p: JSON, files: [String]) -> String {
        let made = files.filter { Pictures.isOne($0) && !$0.contains("Tests/") }
        guard w["kind"].s != "fix", let first = made.first else { return "" }
        let home = phone(p) && Checks.commands(p).isEmpty ? ", and on the simulator's Home Screen with ui_key home, which shows its default version in every appearance; "
            + "the dark and tinted ones only as files" : ""
        return "\nPICTURES: this work made or changed \(made.count == 1 ? first : "\(made.count) image files (\(made.prefix(4).joined(separator: ", "))\(made.count > 4 ? ", …" : ""))"). Look at them "
            + "with image_view, large and as small as they are used (an app icon: size 60\(home)). "
            + "What is cut off, too near an edge, off centre or lost at the small size is a P1 defect.\n"
    }

    /// The scores of a report. A mark that failed `before` and is left out now keeps its score: nobody has seen the repaired screen.
    static func scores(_ report: JSON, before: JSON) -> JSON {
        .array(marks.compactMap { m in
            let of = { (look: JSON) in look.arr.last { $0["mark"].s == m.id } }
            if let now = of(report["look"]) { return now }
            guard var old = of(before), Int(old["score"].s) ?? m.pass < m.pass else { return nil }
            old["missed"] = "nobody has seen it since the repair"
            return old
        })
    }

    /// The scores below their pass mark, as findings that a code change can settle.
    static func findings(_ report: JSON) -> [JSON] {
        marks.compactMap { m in
            guard let e = report["look"].arr.last(where: { $0["mark"].s == m.id }), let score = Int(e["score"].s), score < m.pass else { return nil }
            return ["severity": "P1", "title": J("The look: \(m.id) is below its pass mark"), "kind": "defect", "scope": "in-scope", "file": "",
                    "detail": J("\(score) of 5, passes with \(m.pass) (\(m.asks)). Seen: \(e["seen"].s.cut(500))" + (e["missed"].s.trimmed.isEmpty ? "" : ". Not seen: \(e["missed"].s.trimmed.cut(200))"))]
        }
    }

    /// What the review could not see, and the marks that it gave no score. No repair settles that, so it is no finding.
    static func missed(_ report: JSON) -> String {
        let scored = Set(report["look"].arr.map { $0["mark"].s }), left = marks.map(\.id).filter { !scored.contains($0) }
        return (report["look"].arr.compactMap { e in e["missed"].s.trimmed.isEmpty ? nil : "\(e["mark"].s): \(e["missed"].s.trimmed.cut(200))" }
            + (left.isEmpty ? [] : ["\(left.joined(separator: ", ")): no score. \(firstNonEmpty(report["summary"].s.cut(160), "The review gave no reason"))"])).joined(separator: "; ")
    }

    /// Later work that looks at it: a review, because a fix would find nothing to repair and nobody judges its look.
    static func later(_ workId: Int) -> String { "Look at what the review of work \(workId) did not see" }
    static func followUp(_ workId: Int, _ missed: String) -> JSON {
        ["title": J(later(workId)), "severity": "P2", "work_kind": "qa", "file": "", "detail": J("Open the app (ui_launch, ui_view) and look at this. "
            + "Report as a finding what is cut off, hard to read, out of line or unclear: \(missed)")]
    }

    /// One line for the activity: the scores, or that nobody looked.
    static func summary(_ report: JSON) -> String {
        let given = marks.compactMap { m in report["look"].arr.last { $0["mark"].s == m.id }.map { "\(m.id) \($0["score"].s)/\(m.pass)" } }
        return given.isEmpty ? "the look was not judged: \(firstNonEmpty(report["summary"].s.cut(160), "the review gave no scores"))"
            : "the look (score/pass mark): " + given.joined(separator: ", ") + (missed(report).isEmpty ? "" : ". What nobody saw: " + missed(report))
    }
}
