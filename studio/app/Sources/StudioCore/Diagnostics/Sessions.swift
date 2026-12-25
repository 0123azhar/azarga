// What an earlier session of Claude Code or Codex did, read from the record it leaves on this Mac: what it was asked, where its time and its
// reading went, which calls failed, and how a thing was done. For whoever goes on with the work, so that nobody writes a parser for it again.
@_spi(Internal) import SwilChainCore
import Foundation

enum Sessions {
    /// Where the assistants keep their records; replaced in tests.
    nonisolated(unsafe) static var homes = { [Files.join(NSHomeDirectory(), ".claude/projects"), Files.join(NSHomeDirectory(), ".codex/sessions")] }

    struct Call {
        let n: Int, name: String, what: String, input: String, start: Double
        var end: Double?, output = "", failed = false
        var seconds: Double { max(0, (end ?? start) - start) }
    }
    struct Record {
        var folder = "", first = 0.0, last = 0.0, calls: [Call] = [], said: [(ts: Double, user: Bool, text: String)] = []
        var asked: [String] { said.filter { $0.user }.map(\.text) }
    }

    /// Every record, the newest first. Those of helpers that a session started lie in folders of their own and are left out.
    static func all(_ folder: String = "") -> [(path: String, changed: Double)] {
        let fm = FileManager.default
        return homes().flatMap { home -> [(String, Double)] in
            guard let e = fm.enumerator(at: URL(fileURLWithPath: home), includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
            return e.compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" && !$0.path.contains("/subagents/") }.compactMap { u in
                (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate.map { (u.path, $0.timeIntervalSince1970) }
            }
        }
        .filter { folder.isEmpty || place($0.0).lowercased().contains(folder.lowercased()) }
        .sorted { $0.1 > $1.1 }
    }

    /// The folder a session worked in, from the first lines of its record.
    private static func place(_ path: String) -> String {
        guard let f = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? f.close() }
        let head = String(decoding: (try? f.read(upToCount: 200_000)) ?? Data(), as: UTF8.self)
        return Rx(#""cwd":"([^"]+)""#).first(head).map { $0[1] } ?? ""
    }

    /// What people wrote, without what the program around the assistant put before and between it.
    private static func own(_ text: String) -> String? {
        let t = Rx(#"(?s)<(system-reminder|browser_instruction|ide_selection|ide_opened_file|environment_context|user_instructions|permissions instructions)\b.*?</\1>"#).sub(text, "").trimmed
        return t.isEmpty || t.hasPrefix("<task-notification>") || t.hasPrefix("Base directory for this skill:") || t.hasPrefix("This session is being continued from") || t.hasPrefix("# AGENTS.md instructions") ? nil : t
    }

    /// `start`: only as far as the first thing it was asked.
    static func read(_ path: String, start: Bool = false) throws -> Record {
        guard let file = FileHandle(forReadingAtPath: path) else { throw StudioError.value("cannot read \(path)") }
        defer { try? file.close() }
        var r = Record(), at: [String: Int] = [:]
        func text(_ v: JSON) -> String { v.str ?? v.arr.map { $0["text"].str ?? ($0["type"].s.contains("image") ? "[picture]" : "") }.joined(separator: "\n") }
        func began(_ id: String, _ name: String, _ input: JSON, _ ts: Double) {
            let o = input.str.flatMap(JSON.parse) ?? input
            let command = o["command"].str ?? o["cmd"].str ?? o["command"].arr.map(\.s).last ?? (o.str ?? o.dump())
            at[id] = r.calls.count
            r.calls.append(Call(n: r.calls.count + 1, name: name, what: o["description"].s, input: command, start: ts))
        }
        func ended(_ id: String, _ out: String, _ failed: Bool, _ ts: Double) {
            guard let i = at[id] else { return }
            (r.calls[i].end, r.calls[i].output, r.calls[i].failed) = (ts, out, failed || out.hasPrefix("Exit code ") || out.hasPrefix("FAIL"))
        }
        func line(_ d: JSON) {
            let ts = DeviceRun.date(d["timestamp"].s) ?? r.last, body = d["payload"], message = d["message"]
            if r.first == 0 { r.first = ts }
            r.last = max(r.last, ts)
            if r.folder.isEmpty { r.folder = firstNonEmpty(d["cwd"].s, body["cwd"].s) }
            switch (d["type"].s, body["type"].s) {
            case ("user", _), ("assistant", _):
                let user = d["type"].s == "user", parts = message["content"].str.map { [["type": "text", "text": J($0)] as JSON] } ?? message["content"].arr
                for c in parts {
                    switch c["type"].s {
                    case "text" where !d["isMeta"].truthy:
                        if let t = user ? own(c["text"].s) : c["text"].s { r.said.append((ts, user, t)) }
                    case "tool_use": began(c["id"].s, c["name"].s, c["input"], ts)
                    case "tool_result": ended(c["tool_use_id"].s, text(c["content"]), c["is_error"].truthy, ts)
                    default: break
                    }
                }
            case ("response_item", "message"):
                let user = body["role"].s == "user"
                guard user || body["role"].s == "assistant" else { return }
                if let t = own(text(body["content"])) { r.said.append((ts, user, t)) }
            case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
                began(body["call_id"].s, body["name"].s, body["arguments"].isNull ? body["input"] : body["arguments"], ts)
            case ("response_item", "function_call_output"), ("response_item", "custom_tool_call_output"): ended(body["call_id"].s, text(body["output"]), false, ts)
            default: break
            }
        }
        // In pieces: a record of a long day has 40 MB and more.
        var rest = Data()
        while let piece = try file.read(upToCount: start ? 1 << 18 : 4 << 20), !piece.isEmpty {
            rest.append(piece)
            while let end = rest.firstIndex(of: 10) {
                autoreleasepool { if let d = JSON.parse(String(decoding: rest[rest.startIndex..<end], as: UTF8.self)) { line(d) } }
                rest = rest[rest.index(after: end)...]
                if start, !r.asked.isEmpty { return r }
            }
            if start, try file.offset() > 4 << 20 { return r }
            rest = Data(rest)
        }
        if let d = JSON.parse(String(decoding: rest, as: UTF8.self)) { line(d) }
        return r
    }

    /// The programs that a shell command starts, each once. Those that only pass text on say nothing about the work.
    static func programs(_ command: String) -> Set<String> {
        let small: Set = ["cd", "echo", "head", "tail", "cut", "cat", "sort", "uniq", "wc", "tr", "awk", "true", "date", "for", "in", "case", "esac", "read", "Q", "export", "local", "printf", "do", "done", "then", "else", "fi", "exit", "return", "set", "E", "EOF"]
        // What stands in quotes is one word, whatever is in it.
        var plain = "", quote: Character?
        for c in Rx(#"(?s)<<-?\s*['"]?(\w+)['"]?.*?\n\1\b"#).sub(command, " HERE") {
            if let q = quote { if c == q { quote = nil } else { plain.append(" |;&\n(){}".contains(c) ? "_" : c) } } else if c == "'" || c == "\"" { quote = c } else { plain.append(c) }
        }
        let named = Rx(#"(?m)(?:^|[\s;&])(\w+)="?([^"\n;]*)"#).all(command).reduce(into: [String: String]()) { $0[$1[1]] = $1[2] }     // S="…/studio"; "$S" call
        var out = Set<String>()
        for part in Rx(#"\|\||&&|[;|&\n(){}]"#).sub(plain, "\n").lines {
            var words = part.split(separator: " ").map(String.init)[...]
            while let w = words.first, ["do", "then", "if", "while", "until", "!", "time", "xcrun", "exec", "env", "sudo"].contains(w) || Rx(#"^\w+=\S*$"#).test(w) { words.removeFirst() }
            guard let w = words.first else { continue }
            let bare = w.trimmingCharacters(in: ["\"", "'"]), name = ((bare.hasPrefix("$") ? named[String(bare.dropFirst())] ?? "" : bare) as NSString).lastPathComponent
            guard Rx(#"^[A-Za-z][\w.+-]*$"#).test(name), !small.contains(name) else { continue }
            out.insert(["python3", "python", "node", "ruby"].contains(name) && part.contains("HERE") ? name + " script" : name)
        }
        return out
    }

    // MARK: The command

    private static func short(_ s: String, _ n: Int) -> String { DB.redact(s).split(whereSeparator: \.isWhitespace).joined(separator: " ").cut(n) }
    private static func size(_ n: Int) -> String { n < 10_000 ? "\(n)" : "\(n / 1000)k" }
    private static func took(_ s: Double) -> String { s < 90 ? "\(Int(s)) s" : "\(Int(s / 60)) min" }
    private static func time(_ ts: Double) -> String { fmtTime(ts, "HH:mm:ss") }
    private static func row(_ c: Call) -> String { "[\(c.n)] \(time(c.start)) \(c.name) \(took(c.seconds)), \(size(c.output.count)) read\(c.failed ? ", failed" : ""): \(short(c.what.isEmpty ? c.input : c.what, 130))" }

    static func command(_ a: CLI.Args, _ o: inout CLI.Out) throws {
        guard let id = a.pos.first else {
            let some = all(a["folder"] ?? "").prefix(12)
            return o.set(!some.isEmpty, some.isEmpty ? "no session\(a["folder"].map { " in a folder with \"\($0)\" in its path" } ?? "") on this Mac" : "the last sessions, newest first; studio session ID for one", some.map { path, changed in
                let name = (path as NSString).lastPathComponent.replacingOccurrences(of: ".jsonl", with: "").replacingOccurrences(of: "rollout-", with: "")
                let long = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int).flatMap { $0 } ?? 0, r = try? read(path, start: true)
                return "\(name.suffix(36))  ended \(fmtTime(changed, "MM-dd HH:mm"))  \(((r?.folder ?? "") as NSString).lastPathComponent)  \(size(long)): \(short(r?.asked.first ?? "", 110))"
            })
        }
        let path = id.hasSuffix(".jsonl") ? id : all().first { ($0.path as NSString).lastPathComponent.contains(id) }?.path
        guard id.count > 3, let path, Files.exists(path) else { throw StudioError.value("no session \(id); studio session lists them") }
        let r = try read(path)
        if let find = a["search"] {
            let hits = r.calls.filter { $0.input.localizedCaseInsensitiveContains(find) || $0.what.localizedCaseInsensitiveContains(find) }
            raw(hits.isEmpty ? "FAIL: no call with \"\(find)\"" : "OK: \(hits.count) calls with \"\(find)\", the last \(min(6, hits.count))\n" + hits.suffix(6).map { row($0) + "\n" + DB.redact($0.input).cut(1500) }.joined(separator: "\n"), &o)
        } else if let range = a["calls"] {
            let ends = range.split(separator: "-").compactMap { Int($0) }
            guard let from = ends.first, let to = ends.last, from <= to else { throw StudioError.value("--calls takes a number or 40-45") }
            let some = r.calls.filter { ($0.n >= from) && ($0.n <= to) }.prefix(20)
            raw(some.isEmpty ? "FAIL: the session has \(r.calls.count) calls" : "OK: calls \(range) of \(r.calls.count)\n" + some.map { "\(row($0))\n\(DB.redact($0.input).cut(2500))\n> \(DB.redact($0.output).cut(1200))" }.joined(separator: "\n\n"), &o)
        } else if a.has("story") {
            raw("OK: what was said, \(r.said.count) texts\n" + r.said.map { "\(time($0.ts)) \($0.user ? "USER" : "ai  ") \(short($0.text, $0.user ? 600 : 300))" }.joined(separator: "\n"), &o)
        } else { raw(summary(r).joined(separator: "\n"), &o) }
    }
    private static func raw(_ text: String, _ o: inout CLI.Out) { Workbench.raw(text, &o) }

    /// Where the effort of a session went, for whoever wants to make the next one shorter.
    static func summary(_ r: Record) -> [String] {
        let total = r.calls.reduce(0) { $0 + $1.output.count }, waited = r.calls.reduce(0) { $0 + $1.seconds }
        var by: [String: (n: Int, s: Double, read: Int)] = [:]
        for c in r.calls {
            for p in ["Bash", "shell", "local_shell", "exec_command", "shell_command"].contains(c.name) ? programs(c.input) : [c.name] {
                let v = by[p] ?? (0, 0, 0)
                by[p] = (v.n + 1, v.s + c.seconds, v.read + c.output.count)
            }
        }
        let used = by.sorted { ($0.value.n, $1.key) > ($1.value.n, $0.key) }.prefix(14)
        func list(_ title: String, _ calls: [Call]) -> [String] { calls.isEmpty ? [] : [title] + calls.map { "  " + row($0) } }
        return ["OK: \(r.calls.count) calls in \(took(r.last - r.first)), \(took(waited)) in calls, \(size(total)) characters read; folder \(r.folder)",
                "asked:"] + r.asked.prefix(8).map { "  " + short($0, 400) }
            + ["what it used (calls, time, characters read):"] + used.map { "  \($0.key): \($0.value.n), \(took($0.value.s)), \(size($0.value.read))" }
            + list("slowest:", Array(r.calls.sorted { $0.seconds > $1.seconds }.prefix(8)))
            + list("read most:", Array(r.calls.sorted { $0.output.count > $1.output.count }.prefix(8)))
            + list("failed:", Array(r.calls.filter(\.failed).suffix(12)))
            + ["more: --story (what was said), --search TEXT (how something was done), --calls 40-45 (in full)"]
    }
}
