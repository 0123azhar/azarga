// Issues in: which start work by themselves, which wait for the owner, and which left the queue again.
@_spi(Internal) import SwilChainCore
import Foundation

extension Factory {
    /// Returns the rows whose issue is not in the list any more: closed, deleted or without the label that brought it in.
    static func takeTickets(_ p: JSON, _ repo: String) throws -> Set<Int> {
        let slug = p["slug"].s, label = label(p), found = try Hub.issues(repo, label: label), open = Set(found.map { $0["number"].int })
        let rows = try DB.q("SELECT * FROM deliveries WHERE project=? AND issue IS NOT NULL", slug), known = Set(rows.map { $0["issue"].int })
        let new = found.filter { !known.contains($0["number"].int) }
        for i in new where waits(i) == nil { _ = try take(p, i, label: label, actor: "studio") }
        try DB.kvSet(waitingKey(slug), .array(new.filter { waits($0) != nil }.prefix(20).map {
            ["issue": $0["number"], "title": J(plain($0["title"].s).cut(120)), "who": J(waits($0) ?? ""), "url": $0["html_url"]]
        }))
        return Set(rows.filter { $0["state"].s == "working" && !$0["label"].s.isEmpty && !open.contains($0["issue"].int) }.map { $0["id"].int })
    }

    /// One that nobody has started on is cancelled when its issue is gone. The app's label may be another by now. Returns whether it was.
    static func leaveQueue(_ p: JSON, _ repo: String, _ row: JSON) throws -> Bool {
        let id = row["work_id"].int
        guard try DB.work(id)?["state"].s == "queued", try DB.one("SELECT 1 FROM steps WHERE work_id=? LIMIT 1", id) == nil else { return false }
        if let i = try Hub.issueIfThere(repo, row["issue"].int), i["state"].s == "open", labels(i).contains(row["label"].s.lowercased()) { return false }
        _ = try Projects.setWorkState(id, "cancel")
        try move(row, "closed", ["note": "the issue was closed, deleted or lost its label before work began"])
        return true
    }

    private static func labels(_ i: JSON) -> [String] { i["labels"].arr.map { firstNonEmpty($0["name"].s, $0.s).lowercased() } }

    /// Why an issue waits for the owner: who wrote it. nil when somebody on the team did.
    private static func waits(_ i: JSON) -> String? {
        if i["body"].s.contains(GitHubBridge.mark) { return "an agent of the studio wrote it" }
        return trusted.contains(i["author_association"].s) ? nil : "\(i["user"]["login"].s) wrote it, who is not on your team"
    }

    /// What agents get of an issue, and a code for exactly this text.
    private static func brief(_ i: JSON) -> (title: String, text: String, code: String) {
        let title = firstNonEmpty(plain(i["title"].s).cut(150), "Issue #\(i["number"].int)"), text = plain(i["body"].s).cut(20_000)
        return (title, text, String(sha256Hex(title + "\n" + text).prefix(12)))
    }

    /// Make work of an issue. A task list in it becomes the acceptance criteria. nil: it is work already.
    private static func take(_ p: JSON, _ i: JSON, label: String, actor: String) throws -> Int? {
        let n = i["number"].int, slug = p["slug"].s, what = brief(i)
        let tasks = Rx(#"(?:^|\n)\s*[-*+] \[[ xX]\] +([^\r\n]+)"#).all(what.text).map { $0[1].trimmed }
        var pay: JSON = ["by": "factory", "instructions": J(what.text)]
        if !tasks.isEmpty { pay["acceptance"] = J(tasks) }
        return try DB.tx {
            // By hand and by a round at the same moment. A round takes each issue once; the owner can try one again.
            let rows = try DB.q("SELECT state FROM deliveries WHERE project=? AND issue=?", slug, n)
            guard label.isEmpty ? !rows.contains(where: { live.contains($0["state"].s) }) : rows.isEmpty else { return nil }
            let id = try Projects.enqueue(slug, labels(i).contains { $0.contains("bug") } ? "fix" : "feature", what.title, payload: pay)
            try add(p, DB.work(id)!, issue: n, label: label)
            try DB.audit("factory.taken", actor: actor, project: slug, work: id, ref: "#\(n)")
            return id
        }
    }

    private static func issue(_ slug: String, _ n: Int) throws -> (p: JSON, issue: JSON) {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        guard mode(p) != .off else { throw StudioError.value("the factory is off for \(slug)") }
        let (owner, name) = try GitHubBridge.repo(p)
        guard let i = try Hub.issueIfThere("\(owner)/\(name)", n) else { throw StudioError.value("there is no issue #\(n)") }
        guard i["pull_request"].isNull else { throw StudioError.value("#\(n) is a pull request, not an issue") }
        return (p, i)
    }

    /// An issue as its agents would get it, for the owner to read. `who`: why it needs that, or "". `code` stands for this very text.
    public static func read(_ slug: String, issue n: Int) throws -> JSON {
        let i = try issue(slug, n).issue, what = brief(i)
        return ["issue": .int(n), "title": J(what.title), "text": J(what.text), "code": J(what.code), "who": J(waits(i) ?? ""), "url": i["html_url"]]
    }

    /// Start one issue by its number: somebody else's, one without the label, or one to try again. A stranger's needs the code of the text that the
    /// owner has read. `strangers`: false for a caller that is not the owner's own hand.
    @discardableResult
    public static func take(_ slug: String, issue n: Int, read code: String = "", actor: String = "owner", strangers: Bool = true) throws -> Int {
        let (p, i) = try issue(slug, n), last = try DB.one("SELECT * FROM deliveries WHERE project=? AND issue=? ORDER BY id DESC LIMIT 1", slug, n)
        // GitHub closed it with the merge that was taken back since.
        guard i["state"].s == "open" || last?["state"].s == "reverted" else { throw StudioError.value("issue #\(n) is closed") }
        if let last, live.contains(last["state"].s) { throw StudioError.value("issue #\(n) is already work #\(last["work_id"].int)") }
        if let who = waits(i) {
            guard strangers else { throw StudioError.value("\(who). Only the owner takes it, after reading it: on the app's page, or with `studio factory \(slug) --take \(n)` on the Mac") }
            guard code == brief(i).code else { throw StudioError.value(code.isEmpty ? "\(who). Read it first" : "the text of issue #\(n) is not the one that you have read. Read it again") }
        }
        guard let id = try take(p, i, label: "", actor: actor) else { throw StudioError.value("issue #\(n) is work already") }
        try DB.kvChange(waitingKey(slug)) { list in list = .array(list.arr.filter { $0["issue"].int != n }) }
        return id
    }
}
