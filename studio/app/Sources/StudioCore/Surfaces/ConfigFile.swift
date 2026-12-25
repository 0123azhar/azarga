// The studio's entry in another app's config file, changed in place: comments, order, numbers and spacing around it stay as their owner left them.
// JSON may hold comments and trailing commas (VS Code, Zed, opencode); TOML is Codex's. A result is read again and compared before it is written.
@_spi(Internal) import SwilChainCore
import Foundation

enum ConfigFile {
    /// Change the file at `path` with `edit`, which gets its text ("" when there is none yet). Says whether anything changed. A link stays a link and the
    /// permissions stay; when the app writes between our reading and our writing, `edit` starts again from what is there then.
    @discardableResult
    static func change(_ path: String, _ edit: (String) throws -> String) throws -> Bool {
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().path, fm = FileManager.default
        for _ in 0..<5 {
            let old = try read(file, path), new = try edit(old ?? "")
            if new == old ?? "" { return false }
            let backup = path + ".bak-studio"
            if old != nil, !fm.fileExists(atPath: backup) { try? fm.copyItem(atPath: file, toPath: backup) }
            try fm.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let mode = (try? fm.attributesOfItem(atPath: file)[.posixPermissions]) ?? NSNumber(value: 0o600), next = "\(file).studio-\(getpid())-\(randomHex(4))"
            defer { try? fm.removeItem(atPath: next) }
            guard fm.createFile(atPath: next, contents: Data(new.utf8), attributes: [.posixPermissions: mode]) else { throw StudioError.value("\(path) cannot be written") }
            try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: next)
            guard try read(file, path) == old else { continue }
            guard rename(next, file) == 0 else { throw StudioError.value("\(path) cannot be written: \(String(cString: strerror(errno)))") }
            return true
        }
        throw StudioError.value("\(path) is being written all the time; try again when its app rests")
    }

    /// The text of a file, nil when there is none. One that cannot be read, or is no text, is never taken for an empty one.
    private static func read(_ file: String, _ path: String) throws -> String? {
        guard FileManager.default.fileExists(atPath: file) else {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: file)) != nil { throw StudioError.value("\(path) is a link to a file that is not there; not touched") }
            return nil
        }
        guard let data = FileManager.default.contents(atPath: file) else { throw StudioError.value("\(path) cannot be read; not touched") }
        let text = String(decoding: data, as: UTF8.self)
        guard text.utf8.elementsEqual(data) else { throw StudioError.value("\(path) is not a text file; not touched") }
        return text
    }

    // ------------------------------------------------------------ JSON

    /// `text` with the member at `path` set to `value`, or without it when that is nil.
    static func json(_ text: String, _ path: [String], to value: JSON?) throws -> String {
        guard let old = JSONText(text).plain(), case .object = old else { throw StudioError.value("not valid JSON; not touched") }
        let new = try JSONText(text).setting(path, to: value)
        guard JSONText(new).plain() == put(old, path[...], value) else { throw StudioError.value("its layout is one the studio cannot change safely; not touched") }
        return new
    }

    /// What `text` holds at `path`; nil when it holds nothing there or cannot be read.
    static func value(_ text: String, _ path: [String]) -> JSON? {
        var at = JSONText(text).plain()
        for key in path { at = at?.obj[key] }
        return at
    }

    /// `json` as it should be after the change, for comparison.
    private static func put(_ json: JSON, _ path: ArraySlice<String>, _ value: JSON?) -> JSON {
        guard let key = path.first else { return value ?? json }
        var members = json.obj
        if path.count == 1 { members[key] = value } else {
            guard value != nil || members[key]?.obj.isEmpty == false else { return json }
            members[key] = put(members[key] ?? [:], path.dropFirst(), value)
        }
        return .object(members)
    }

    // ------------------------------------------------------------ TOML

    /// A key of the entry and its value as TOML writes it. `keep`: only when the entry has none, because its owner may have chosen another.
    struct Key {
        let name: String, value: String, keep: Bool
        init(_ name: String, _ value: String, keep: Bool = false) { self.name = name; self.value = value; self.keep = keep }
    }

    /// `text` with these keys in `table`, or without the table and all below it when `keys` is nil. Other keys of the table and the tables below it stay.
    static func toml(_ text: String, _ table: [String], to keys: [Key]?) throws -> String {
        var doc = TOMLText(text)
        for t in doc.tables where !t.path.starts(with: table) {
            for k in t.keys where table.starts(with: t.path + k.path) || (t.path + k.path).starts(with: table) {
                throw StudioError.value("it holds \(table.joined(separator: ".")) in a form the studio does not change (line \(k.lines.lowerBound + 1)); not touched")
            }
        }
        if let keys { doc.set(table, keys) } else { doc.remove(table) }
        return doc.lines.joined(separator: "\n")
    }

    /// The value of a key in a table: text, number, true, false or a list of those. nil when it is not there.
    static func tomlValue(_ text: String, _ table: [String], _ key: String) -> JSON? {
        let doc = TOMLText(text)
        guard let k = doc.tables.last(where: { $0.path == table })?.keys.last(where: { $0.path == [key] }) else { return nil }
        return TOMLText.value(doc.lines[k.lines].joined(separator: "\n"))
    }
}

/// JSON as apps let their owners write it: any layout, comments, trailing commas. Positions are bytes, and nothing here is recursive over the depth of a file.
private struct JSONText {
    struct Member { let key: String, start: Int, value: Range<Int>, comma: Int?; var end: Int { comma.map { $0 + 1 } ?? value.upperBound } }
    private static let quote = UInt8(ascii: "\""), slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"), comma = UInt8(ascii: ","), open = UInt8(ascii: "{"), close = UInt8(ascii: "}"),
                       newline = UInt8(ascii: "\n"), bom: [UInt8] = [0xEF, 0xBB, 0xBF]
    let b: [UInt8]
    init(_ text: String) { b = Array(text.utf8) }
    init(_ bytes: [UInt8]) { b = bytes }

    private func blank(_ i: Int) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(b[i]) }

    /// The place after the comment that begins at `i`; `i` itself when none does. The end of its line does not belong to a `//` comment.
    private func comment(_ i: Int) -> Int {
        guard i + 1 < b.count, b[i] == Self.slash else { return i }
        var j = i + 2
        if b[i + 1] == Self.slash { while j < b.count, b[j] != Self.newline { j += 1 }; return j }
        guard b[i + 1] == Self.star else { return i }
        while j + 1 < b.count, !(b[j] == Self.star && b[j + 1] == Self.slash) { j += 1 }
        return min(j + 2, b.count)
    }

    /// The next place that is neither white space nor a comment.
    private func skip(_ from: Int) -> Int {
        var i = from == 0 && b.starts(with: Self.bom) ? 3 : from
        while i < b.count {
            if blank(i) { i += 1; continue }
            let end = comment(i)
            if end == i { break }
            i = end
        }
        return i
    }

    /// The place after the string whose opening quote is at `i`.
    private func string(_ i: Int) -> Int {
        var j = i + 1
        while j < b.count, b[j] != Self.quote { j += b[j] == UInt8(ascii: "\\") ? 2 : 1 }
        return min(j + 1, b.count)
    }

    /// The place after the value that begins at `i`.
    private func value(_ i: Int) -> Int {
        var j = i, depth = 0
        while j < b.count {
            switch b[j] {
            case Self.quote: j = string(j); if depth == 0 { return j }
            case Self.open, UInt8(ascii: "["): depth += 1; j += 1
            case Self.close, UInt8(ascii: "]"):
                if depth == 0 { return j }
                depth -= 1; j += 1
                if depth == 0 { return j }
            case _ where depth == 0 && (b[j] == Self.comma || blank(j) || comment(j) > j): return j
            default: j = max(j + 1, comment(j))
            }
        }
        return j
    }

    /// The members of the object that opens at `start`, and where it closes.
    private func members(_ start: Int) throws -> (list: [Member], close: Int) {
        var list: [Member] = [], i = skip(start + 1)
        while i < b.count, b[i] != Self.close {
            let at = i, end = b[i] == Self.quote ? string(i) : i, colon = skip(end)
            guard end > at, let key = JSON.parse(String(decoding: b[at..<end], as: UTF8.self))?.str, colon < b.count, b[colon] == UInt8(ascii: ":") else { throw StudioError.value("not valid JSON; not touched") }
            let from = skip(colon + 1), to = value(from), after = skip(to), comma = after < b.count && b[after] == Self.comma
            list.append(Member(key: key, start: at, value: from..<to, comma: comma ? after : nil))
            i = comma ? skip(after + 1) : after
        }
        guard i < b.count else { throw StudioError.value("not valid JSON; not touched") }
        return (list, i)
    }

    /// The value without comments and trailing commas; an empty file is an empty object. nil when it is not JSON.
    func plain() -> JSON? {
        var out: [UInt8] = [], i = b.starts(with: Self.bom) ? 3 : 0
        out.reserveCapacity(b.count)
        while i < b.count {
            let after = comment(i)
            if b[i] == Self.quote { let end = string(i); out += b[i..<end]; i = end }
            else if after > i { out.append(0x20); i = after }
            else {
                let next = b[i] == Self.comma ? skip(i + 1) : b.count
                if next == b.count || (b[next] != Self.close && b[next] != UInt8(ascii: "]")) { out.append(b[i]) }
                i += 1
            }
        }
        let text = String(decoding: out, as: UTF8.self)
        return text.trimmed.isEmpty ? [:] : JSON.parse(text)
    }

    // ------------------------------------------------------------ changing

    func setting(_ path: [String], to value: JSON?) throws -> String {
        var at = skip(0)
        if at == b.count {                                  // nothing in it yet but, perhaps, a comment
            guard let value else { return text(b) }
            let lead = b.isEmpty || b.last == Self.newline ? b : b + [Self.newline]
            return text(lead) + Self.nest(path[...], value).dump(indent: 2) + "\n"
        }
        guard b[at] == Self.open else { throw StudioError.value("not a JSON object; not touched") }
        for (n, key) in path.enumerated() {
            let (list, close) = try members(at)
            guard let hit = list.lastIndex(where: { $0.key == key }) else {
                return value.map { text(adding(key, Self.nest(path[(n + 1)...], $0), to: list, at, close)) } ?? text(b)
            }
            if n == path.count - 1 {
                if let value {
                    let place = list[hit].value
                    if JSONText(Array(b[place])).plain() == value { return text(b) }
                    return text(glue(b[..<place.lowerBound], ownLine(list[hit].start) ? dump(value, lineStart(list[hit].start))[...] : Array(value.dump().utf8)[...], b[place.upperBound...]))
                }
                return try JSONText(removing(hit, list, at, close)).setting(path, to: nil)       // a key can be there twice
            }
            at = list[hit].value.lowerBound
            guard b[at] == Self.open else {
                if value == nil { return text(b) }
                throw StudioError.value("“\(path[...n].joined(separator: "."))” in it is not an object; not touched")
            }
        }
        return text(b)
    }

    private func text(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self) }
    /// These pieces one after the other.
    private func glue(_ parts: ArraySlice<UInt8>...) -> [UInt8] { Array(parts.joined()) }
    private static func nest(_ path: ArraySlice<String>, _ value: JSON) -> JSON { path.reversed().reduce(value) { [$1: $0] } }
    private var lineBreak: [UInt8] { b.firstIndex(of: Self.newline).map { $0 > 0 && b[$0 - 1] == 0x0D ? [0x0D, 0x0A] : [0x0A] } ?? [0x0A] }

    /// The white space that the line holding `i` begins with.
    private func lineStart(_ i: Int) -> [UInt8] {
        let from = b[..<i].lastIndex(of: Self.newline).map { $0 + 1 } ?? 0
        return Array(b[from..<i].prefix { $0 == 0x20 || $0 == 0x09 })
    }
    /// Whether nothing but white space is before `i` on its line, which has to be another than the object's first.
    private func ownLine(_ i: Int) -> Bool { b[..<i].lastIndex(of: Self.newline).map { b[($0 + 1)..<i].allSatisfy { $0 == 0x20 || $0 == 0x09 } } ?? false }

    /// One level of indentation, as the first member of the file has it.
    private var unit: [UInt8] {
        guard let first = try? members(skip(0)).list.first, ownLine(first.start), case let u = lineStart(first.start), !u.isEmpty else { return [0x20, 0x20] }
        return u
    }

    /// `value` over several lines, in the indentation of the file, for a member whose line begins with `base`.
    private func dump(_ value: JSON, _ base: [UInt8]) -> [UInt8] {
        let step = unit
        return Array(value.dump(indent: 2).lines.enumerated().map { n, line in
            let deep = line.prefix { $0 == " " }.count
            return (n == 0 ? [] : base + (0..<(deep / 2)).flatMap { _ in step }) + Array(line.dropFirst(deep).utf8)
        }.joined(separator: lineBreak))
    }

    private func adding(_ key: String, _ value: JSON, to list: [Member], _ open: Int, _ close: Int) -> [UInt8] {
        let name = Array((J(key).dump() + ": ").utf8)
        guard let last = list.last else {                   // {} or only a comment in it
            let base = lineStart(open), line = base + unit
            var stop = close
            while stop > open + 1, blank(stop - 1) { stop -= 1 }
            return glue(b[..<stop], lineBreak[...], line[...], name[...], dump(value, line)[...], lineBreak[...], base[...], b[close...])
        }
        let done = last.value.upperBound, comma: ArraySlice<UInt8> = last.comma == nil ? [Self.comma] : [], also: ArraySlice<UInt8> = last.comma == nil ? [] : [Self.comma]
        guard ownLine(last.start) else { return glue(b[..<done], comma, b[done..<last.end], [0x20], name[...], Array(value.dump().utf8)[...], also, b[last.end...]) }
        var end = last.end                                  // a comment behind the last member stays on that member's line
        while end < close, b[end] != Self.newline { end = max(end + 1, comment(end)) }
        if end >= close { end = last.end } else if b[end - 1] == 0x0D { end -= 1 }
        let line = lineStart(last.start)
        return glue(b[..<done], comma, b[done..<end], lineBreak[...], line[...], name[...], dump(value, line)[...], also, b[end...])
    }

    private func removing(_ hit: Int, _ list: [Member], _ open: Int, _ close: Int) -> [UInt8] {
        let m = list[hit], before = hit > 0 ? list[hit - 1].comma : nil
        var from = m.start, to = m.end
        if list.count == 1, ((open + 1)..<from).allSatisfy(blank), (to..<close).allSatisfy(blank) {
            return glue(b[...open], b[close...])
        }
        while to < close, b[to] == 0x20 || b[to] == 0x09 { to += 1 }
        if ownLine(from), b[to] == Self.newline || b[to] == 0x0D {                            // the whole line goes, with the break before it
            from = b[..<from].lastIndex(of: Self.newline)!
            if from > 0, b[from - 1] == 0x0D { from -= 1 }
        } else if hit == list.count - 1, let before, ((before + 1)..<from).allSatisfy(blank) {
            (from, to) = (before + 1, m.end)
        }
        let lone = hit == list.count - 1 && m.comma == nil ? before : nil                     // the comma that would now end the list
        return glue(b[..<(lone ?? from)], lone.map { b[($0 + 1)..<from] } ?? [], b[to...])
    }
}

/// The lines of a TOML text by table. What looks like a header inside a text or a list of several lines is none.
private struct TOMLText {
    struct Table { let path: [String], header: Int?; var keys: [(path: [String], lines: Range<Int>)] = []; var end: Int { keys.last?.lines.upperBound ?? (header ?? -1) + 1 } }
    var lines: [String]
    private(set) var tables = [Table(path: [], header: nil)]
    init(_ text: String) { lines = text.components(separatedBy: "\n"); read() }

    private mutating func read() {
        tables = [Table(path: [], header: nil)]
        var i = 0
        while i < lines.count {
            let t = lines[i].trimmed
            if t.isEmpty || t.hasPrefix("#") { i += 1 }
            else if t.hasPrefix("[") { tables.append(Table(path: Self.path(t.drop { $0 == "[" }), header: i)); i += 1 }
            else { let end = valueEnd(i); tables[tables.count - 1].keys.append((Self.path(t[...]), i..<end)); i = end }
        }
    }

    /// The names of a header or a key: `a."b.c".'d'`, up to `]`, `=` or the end.
    private static func path(_ text: Substring) -> [String] {
        var out: [String] = [], word = "", quote: Character?, after = false
        for c in text {
            if let q = quote { if c == q { quote = nil } else { word.append(c) }; continue }
            if c == "\"" || c == "'" { quote = c; after = true }
            else if c == "." { out.append(word); word = ""; after = false }
            else if c == "]" || c == "=" || c == "#" { break }
            else if !c.isWhitespace, !after { word.append(c) }
        }
        return out + [word]
    }

    /// The line after the last one of the value that begins on line `from`.
    private func valueEnd(_ from: Int) -> Int {
        var quote = "", depth = 0
        for n in from..<lines.count {
            let c = Array(lines[n])
            var i = 0
            while i < c.count {
                let three = i + 2 < c.count && c[i] == c[i + 1] && c[i] == c[i + 2] ? String(c[i...(i + 2)]) : ""
                if !quote.isEmpty {
                    if c[i] == "\\", quote.hasPrefix("\"") { i += 2 }
                    else if quote.count == 3 ? three == quote : String(c[i]) == quote { i += quote.count; quote = "" }
                    else { i += 1 }
                } else if c[i] == "#" { break }
                else if c[i] == "\"" || c[i] == "'" { quote = three.isEmpty ? String(c[i]) : three; i += quote.count }
                else { depth += "[{".contains(c[i]) ? 1 : "]}".contains(c[i]) ? -1 : 0; i += 1 }
            }
            if quote.count == 1 { quote = "" }                  // such a text ends with its line
            if quote.isEmpty, depth <= 0 { return n + 1 }
        }
        return lines.count
    }

    /// The value in `key = value`, read as JSON: TOML's plain texts, numbers and lists are written the same way.
    static func value(_ line: String) -> JSON? {
        guard let eq = line.firstIndex(of: "=") else { return nil }
        var out = "", quote: Character?, comment = false, skip = false
        for c in line[line.index(after: eq)...] {
            if comment { comment = c != "\n"; continue }
            if skip { out.append(c); skip = false; continue }
            if let q = quote {
                if c == q { quote = nil; out.append("\"") }
                else if q == "'", c == "\\" || c == "\"" { out += "\\" + String(c) }
                else { skip = q == "\"" && c == "\\"; out.append(c) }
            } else if c == "\"" || c == "'" { quote = c; out.append("\"") }
            else if c == "#" { comment = true } else { out.append(c) }
        }
        return JSONText(out).plain()
    }

    mutating func remove(_ table: [String]) {
        for t in tables.reversed() where t.path.starts(with: table) {
            guard let header = t.header else { continue }
            var from = header, to = t.end
            if from > 0, lines[from - 1].trimmed.isEmpty, to >= lines.count || lines[to].trimmed.isEmpty { from -= 1 }       // the empty line that set it apart
            else if from == 0 { while to < lines.count - 1, lines[to].trimmed.isEmpty { to += 1 } }
            lines.removeSubrange(from..<to)
        }
        read()
    }

    mutating func set(_ table: [String], _ keys: [ConfigFile.Key]) {
        let cr = lines.first?.hasSuffix("\r") == true ? "\r" : ""
        guard let t = tables.last(where: { $0.path == table }) else {
            let ended = lines.count > 1 && lines.last == ""
            if ended { lines.removeLast() }
            if lines == [""] { lines = [] }
            if !lines.isEmpty { lines.append(cr) }
            lines += ["[" + table.joined(separator: ".") + "]" + cr] + keys.map { "\($0.name) = \($0.value)\(cr)" } + [""]
            return read()
        }
        lines.insert(contentsOf: keys.filter { k in !t.keys.contains { $0.path == [k.name] } }.map { "\($0.name) = \($0.value)\(cr)" }, at: t.end)
        for old in t.keys.reversed() {                          // from the end, so that the places before stay right
            guard let k = keys.first(where: { [$0.name] == old.path }), !k.keep, Self.value(lines[old.lines].joined(separator: "\n")) != Self.value("x = " + k.value) else { continue }
            lines.replaceSubrange(old.lines, with: ["\(k.name) = \(k.value)\(cr)"])
        }
        read()
    }
}
