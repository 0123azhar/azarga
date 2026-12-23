// Issues in: which start work by themselves, which wait for the owner, and which left the queue again.
@_spi(Internal) import SwilChainCore
import Foundation

extension Factory {
    static func takeTickets(_ p: JSON, _ repo: String) throws {
        let slug = p["slug"].s, label = label(p), found = try Hub.issues(repo, label: label), open = Set(found.map { $0["number"].int })
        let rows = try DB.q("SELECT * FROM deliveries WHERE project=? AND issue IS NOT NULL", slug), known = Set(rows.map { $0["issue"].int })
        let new = found.filter { !known.contains($0["number"].int) }
        for i in new where waits(i) == nil { _ = try take(p, i, label: label, actor: "studio") }
        try DB.kvChange(waitingKey(slug)) { list in
            let before = Dictionary(list.arr.map { ($0["issue"].int, $0) }) { $1 }
            list = .array(new.filter { waits($0) != nil }.prefix(20).map { listed($0, before[$0["number"].int]) })
        }
        // One that nobody has started on leaves the queue when it is closed or loses the label that brought it in. The app's label may be another by now.
        for row in rows where row["state"].s == "working" && !row["label"].s.isEmpty && !open.contains(row["issue"].int) {
            let id = row["work_id"].int
            guard try DB.work(id)?["state"].s == "queued", try DB.one("SELECT 1 FROM steps WHERE work_id=? LIMIT 1", id) == nil else { continue }
            let i = try Hub.issue(repo, row["issue"].int)
            if i["state"].s == "open", labels(i).contains(row["label"].s.lowercased()) { continue }
            _ = try Projects.setWorkState(id, "cancel")
            try move(row, "closed", ["note": "the issue was closed or lost its label before work began"])
        }
    }

    private static func labels(_ i: JSON) -> [String] { i["labels"].arr.map { firstNonEmpty($0["name"].s, $0.s).lowercased() } }

    /// Why an issue waits for the owner: who wrote it. nil when somebody on the team did.
    private static func waits(_ i: JSON) -> String? {
        if i["body"].s.contains(GitHubBridge.mark) { return "an agent of the studio wrote it" }
        return trusted.contains(i["author_association"].s) ? nil : "\(i["user"]["login"].s) wrote it, who is not on your team"
    }

    /// An issue that waits, and its text as it was when the owner could read it. `changed`: when the text became another one.
    private static func listed(_ i: JSON, _ before: JSON?) -> JSON {
        let text = digest(i), changed = before.map { $0["text"].s == text ? $0["changed"].dbl : now() } ?? 0
        return ["issue": i["number"], "title": J(plain(i["title"].s).cut(120)), "who": J(waits(i) ?? ""), "url": i["html_url"], "text": J(text), "changed": .double(changed)]
    }
    private static func digest(_ i: JSON) -> String { sha256Hex(i["title"].s + "\n" + i["body"].s) }

    /// Make work of an issue. A task list in it becomes the acceptance criteria. nil: it is work already.
    private static func take(_ p: JSON, _ i: JSON, label: String, actor: String) throws -> Int? {
        let n = i["number"].int, slug = p["slug"].s, body = plain(i["body"].s)
        let tasks = Rx(#"(?:^|\n)\s*[-*+] \[[ xX]\] +([^\r\n]+)"#).all(body).map { $0[1].trimmed }
        var pay: JSON = ["by": "factory", "instructions": J(body.cut(20_000))]
        if !tasks.isEmpty { pay["acceptance"] = J(tasks) }
        return try DB.tx {
            // By hand and by a round at the same moment. A round takes each issue once; the owner can try one again.
            let rows = try DB.q("SELECT state FROM deliveries WHERE project=? AND issue=?", slug, n)
            guard label.isEmpty ? !rows.contains(where: { live.contains($0["state"].s) }) : rows.isEmpty else { return nil }
            let title = firstNonEmpty(plain(i["title"].s).cut(150), "Issue #\(n)")
            let id = try Projects.enqueue(slug, labels(i).contains { $0.contains("bug") } ? "fix" : "feature", title, payload: pay)
            try add(p, DB.work(id)!, issue: n, label: label)
            try DB.audit("factory.taken", actor: actor, project: slug, work: id, ref: "#\(n)")
            return id
        }
    }

    /// The owner takes one issue by its number: somebody else's, one without the label, or one to try again. `strangers`: false for a caller that
    /// is not the owner's own hand. The text goes to agents, and only the owner can say that they have read it.
    @discardableResult
    public static func take(_ slug: String, issue n: Int, actor: String = "owner", strangers: Bool = true) throws -> Int {
        guard let p = try DB.project(slug) else { throw StudioError.value("unknown app \(slug)") }
        guard mode(p) != .off else { throw StudioError.value("the factory is off for \(slug)") }
        let (owner, name) = try GitHubBridge.repo(p), i = try Hub.issue("\(owner)/\(name)", n)
        guard i["pull_request"].isNull else { throw StudioError.value("#\(n) is a pull request, not an issue") }
        let last = try DB.one("SELECT * FROM deliveries WHERE project=? AND issue=? ORDER BY id DESC LIMIT 1", slug, n)
        // GitHub closed it with the merge that was taken back since.
        guard i["state"].s == "open" || last?["state"].s == "reverted" else { throw StudioError.value("issue #\(n) is closed") }
        if let who = waits(i) {
            guard strangers else { throw StudioError.value("\(who). Only the owner takes it, after reading it: on the app's page, or with `studio factory \(slug) --take \(n)` on the Mac") }
            let same = try DB.kvChange(waitingKey(slug)) { list in
                guard let k = list.arr.firstIndex(where: { $0["issue"].int == n }), list.arr[k]["text"].s != digest(i) else { return true }
                var all = list.arr
                all[k] = listed(i, all[k])
                list = .array(all)
                return false
            }
            guard same else { throw StudioError.value("issue #\(n) was changed after it was listed here. Read it again, then take it") }
        }
        guard let id = try take(p, i, label: "", actor: actor) else { throw StudioError.value("issue #\(n) is work already") }
        try DB.kvChange(waitingKey(slug)) { list in list = .array(list.arr.filter { $0["issue"].int != n }) }
        return id
    }
}
