// The audit log as a file of JSON lines for a log collector (a SIEM): each entry on a line, with its place in the hash chain.
@_spi(Internal) import SwilChainCore
import Foundation

public enum AuditLog {
    /// Where each file ended: {path: {seq, at, why}}. It counts when a collector has moved the file away or emptied it.
    static let key = "audit_files"
    /// The file that `security.audit_file` names, or "" for none.
    static var file: String { (Config.get("security.audit_file").s as NSString).expandingTildeInPath }

    /// Adds the entries that the file does not have yet and says how many. The last line of the file tells where it ended, so an export that was
    /// stopped, one that runs twice and one in another process neither lose nor repeat an entry. `all`: from the first entry, for an empty file.
    @discardableResult
    public static func export(to path: String, all: Bool = false) throws -> Int {
        let path = (path as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { throw StudioError.value("name the file with its whole path") }
        try Files.mkdir((path as NSString).deletingLastPathComponent)
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StudioError.value("\(path) cannot be opened: \(String(cString: strerror(errno)))") }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX) == 0 else { throw StudioError.value("\(path) is locked by another program") }     // freed when the file is closed
        let (end, last) = try tail(h)
        var seq = all ? 0 : try DB.kvGet(key)[path]["seq"].int
        if let last {
            seq = last["seq"].int
            guard let row = try DB.one("SELECT hash FROM audit WHERE seq=?", seq), row["hash"] == last["hash"] else {
                throw StudioError.value("\(path) ends with an entry that this studio's audit log does not have. Choose another file.")
            }
        }
        try h.truncate(atOffset: end)                             // a line that was cut off is written again
        try h.seek(toOffset: end)
        var n = 0
        while true {
            let rows = try DB.q("SELECT * FROM audit WHERE seq>? ORDER BY seq LIMIT 500", seq)
            guard let newest = rows.last else { break }
            try h.write(contentsOf: Data(rows.map { line($0) + "\n" }.joined().utf8))
            seq = newest["seq"].int
            n += rows.count
        }
        try DB.kvChange(key) { $0[path] = ["seq": .int(seq), "at": .double(now())] }
        return n
    }

    /// `ts`, `prev_hash` and `hash` are as the studio keeps them, so the chain can be checked again where the file ends up.
    static func line(_ r: JSON) -> String {
        var out: JSON = ["time": J(time.string(from: Date(timeIntervalSince1970: r["ts"].dbl))), "data": JSON.parse(r["data"].str) ?? [:]]
        for k in ["seq", "ts", "actor", "event", "project", "work_id", "ref", "prev_hash", "hash"] where !r[k].isNull { out[k] = r[k] }
        return out.dump()
    }
    private static let time: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Where the last whole line of the file ends, and that line.
    private static func tail(_ h: FileHandle) throws -> (end: UInt64, last: JSON?) {
        let size = try h.seekToEnd()
        var back: UInt64 = 1 << 16
        while true {
            let from = size > back ? size - back : 0
            try h.seek(toOffset: from)
            let data = try h.readToEnd() ?? Data()
            if let cut = data.lastIndex(of: 0x0A) {
                let start = data[..<cut].lastIndex(of: 0x0A)
                if start != nil || from == 0 {
                    let text = data[(start.map { $0 + 1 } ?? data.startIndex) ..< cut]
                    guard let last = JSON.parse(String(decoding: text, as: UTF8.self)), last["seq"].int > 0 else {
                        throw StudioError.value("the file holds something else than an audit log. Choose another one.")
                    }
                    return (from + UInt64(cut - data.startIndex) + 1, last)
                }
            } else if from == 0 {
                // Nothing, or a first entry that was cut off: every line of ours begins like this, because its keys are sorted.
                guard size == 0 || data.starts(with: Data("{\"actor\":".utf8)) else { throw StudioError.value("the file holds something else than an audit log. Choose another one.") }
                return (0, nil)
            }
            back *= 8
        }
    }

    /// Once a minute while the window or the scheduler runs, when `security.audit_file` names a file. Why it failed stays for the checkup.
    public static func keepUp() {
        let path = file
        guard !path.isEmpty else { return }
        var due = false
        _ = try? DB.kvChange(key) { s in
            due = now() - max(s[path]["at"].dbl, s[path]["tried"].dbl) >= 60
            if due { var one = s[path]; one["tried"] = .double(now()); s[path] = one }
        }
        guard due else { return }
        do { try export(to: path) } catch {
            _ = try? DB.kvChange(key) { s in var one = s[path]; one["why"] = J("\(error)"); s[path] = one }
        }
    }

    /// The row of the security checkup, when a file is set.
    static func check() -> (state: String, detail: String)? {
        let path = file
        guard !path.isEmpty else { return nil }
        let s = (try? DB.kvGet(key)[path]) ?? [:]
        if let why = s["why"].str { return ("bad", "\(path): \(why)") }
        guard s["at"].dbl > 0 else { return ("warn", "Nothing was written to \(path) yet. It is written once a minute while Azarga or its scheduler runs.") }
        return ("ok", "\(path) has every entry up to number \(s["seq"].int), written \(fmtTime(s["at"].dbl, "MM-dd HH:mm")).")
    }
}
