// Audit of code that records sound, run after every test of an app beside `InfoPlistAudit`. A recorder can give nothing but silence although
// permission is granted: during a call, while another app has the microphone, while a Mac shows the screen (Device Hub, iPhone Mirroring). No error is
// thrown, so an app that does not look saves an empty take as if it were one. Tests that hand the app a finished file cannot show that. Problems fail the check.
@_spi(Internal) import SwilChainCore
import Foundation

public enum CaptureAudit {
    static let named = Rx("\\b(\\w+)\\s*(?::\\s*AVAudioRecorder\\b|=\\s*(?:try[?!]?\\s*)?AVAudioRecorder\\()")
    /// `recorder?.record()` as a whole statement: nobody has its answer, unless what stands around it takes it (`answered`).
    static let start = Rx("^(?:_\\s*=\\s*)?(?:\\w+[?!]?\\.)*(\\w+)[?!]?\\.record\\((?:(?:atTime|forDuration):.*)?\\)$")
    /// What tells sound from silence. Samples do not count: they are read to draw or to convert a finished file, too.
    static let level = Rx("\\b(averagePower|peakPower)\\b")
    static let goesOn = Rx("(=|&&|\\|\\||[(,!?:]|\\b(return|guard|if|while|try|await))$"), branch = Rx("^(if|guard|while|for|else|switch|do|catch)\\b")
    static let gives = Rx("\\breturn\\b|[^=!<>]=[^=]"), function = Rx("\\b(func|init)\\b"), task = Rx("\\bTask\\b")
    /// `[weak self] granted in` after a brace, and `case .start:`: what follows is a statement of its own.
    static let header = Rx("^(?!for\\b)(?:\\[[^\\]]*\\]\\s*)?(?:\\([^)]*\\)|[\\w, ]*?)\\s*(?:->\\s*\\S+\\s*)?\\bin\\b\\s*(.*)$"), label = Rx("^(?:case\\b[^:]*|(?:@unknown )?default):\\s*(.*)$")
    static let other = Rx("\\b(?:let|var)\\s+(\\w+)\\s*(?::\\s*(?!AVAudioRecorder\\b)\\w|=\\s*(?:try[?!]?\\s*)?(?!AVAudioRecorder\\()[A-Z]\\w*\\()")

    struct Statement { var text: String, line: Int, before: Character = "\n", after: Character = "\n" }

    /// The text without its remarks, line for line. A `/*` in a string ("image/*") begins none, and one remark can hold another.
    static func code(_ text: String) -> String {
        let all = Array(text)
        var out = "", i = 0, depth = 0, quoted = false, rest = false
        while i < all.count {
            let c = all[i], next = i + 1 < all.count ? all[i + 1] : "\n"
            i += 1
            if c.isNewline { out.append(c); (quoted, rest) = (false, false) }
            else if rest { continue }
            else if depth > 0 {
                if c == "/", next == "*" { depth += 1; i += 1 } else if c == "*", next == "/" { depth -= 1; i += 1 }
            } else if quoted, c == "\\", !next.isNewline { out += [c, next]; i += 1 }
            else if c == "\"" { quoted.toggle(); out.append(c) }
            else if !quoted, c == "/", next == "/" { rest = true }
            else if !quoted, c == "/", next == "*" { depth = 1; i += 1; out.append(" ") }
            else { out.append(c) }
        }
        return out
    }

    /// Statements in the order they stand, each with the mark before and after it: `{`, `}`, `;`, or a line end when there is no other.
    static func statements(_ text: String) -> [Statement] {
        var out: [Statement] = [], mark: Character = "\n"
        func ended(by c: Character) {
            if c != "\n" { mark = c; if let last = out.indices.last, out[last].after == "\n" { out[last].after = c } }
        }
        for (i, line) in code(text).lines.enumerated() {
            var word = ""
            func close() {
                word = word.trimmed
                if mark == "{", let rest = header.first(word) { word = rest[1] }
                if let rest = label.first(word) { (word, mark) = (rest[1], ";") }
                guard !word.isEmpty else { return }
                out.append(Statement(text: word, line: i + 1, before: mark))
                (word, mark) = ("", "\n")
            }
            for c in line {
                if "{};".contains(c) { close(); ended(by: c) } else { word.append(c) }
            }
            close()
        }
        return out
    }

    /// Whether what stands around statement `i` takes its answer: a line that goes on, or the only expression of a body that gives a value.
    static func answered(_ all: [Statement], _ i: Int) -> Bool {
        guard i > 0 else { return false }
        let last = all[i - 1].text
        if all[i].before == "\n" { return goesOn.test(last) }
        guard all[i].before == "{", all[i].after == "}", !branch.test(last) else { return false }
        if function.test(last) { return Rx("->.*\\bBool\\b").test(last) }
        return last.contains("Bool") || gives.test(last) && !task.test(last)
    }

    /// What is wrong in these sources (path, text), each a self-contained instruction for the fixing agent.
    static func problems(_ sources: [(String, String)]) -> [String] {
        let code = sources.map { ($0.0, statements($0.1)) }, text = code.map { file, all in (file, all.map(\.text).joined(separator: "\n")) }
        guard let first = text.first(where: { $0.1.contains("AVAudioRecorder") }) else { return [] }
        var names = Set(text.flatMap { named.all($0.1).map { $0[1] } })
        if !names.isEmpty {                                          // `if let take = recorder`
            let alias = Rx("\\b(?:let|var)\\s+(\\w+)\\s*=\\s*(?:self\\.)?(?:\(names.sorted().joined(separator: "|")))\\b(?!\\s*[.?(])")
            names.formUnion(text.flatMap { alias.all($0.1).map { $0[1] } })
        }
        var out = code.flatMap { file, all in
            let mine = names.subtracting(all.flatMap { other.all($0.text).map { $0[1] } })             // `let recorder = VoiceRecorder()` is another thing
            return all.indices.filter { i in start.first(all[i].text).map { mine.contains($0[1]) } == true && !answered(all, i) }.map { i in
                "Recording: \(file):\(all[i].line) ignores the answer of record(). It is false when the microphone cannot be had, and the app then "
                    + "shows a recording that does not run. Fix: check it, and tell the person that the recording did not begin."
            }
        }
        if !text.contains(where: { level.test($0.1) }) {
            out.append("Recording: \(first.0) records with AVAudioRecorder, but nothing in the app looks at whether sound arrives. During a call, while "
                + "another app has the microphone or while a Mac shows the screen (Device Hub, iPhone Mirroring) it records silence without an error, although permission is granted. "
                + "Fix: set isMeteringEnabled, read averagePower(forChannel:) while it records, keep no take that is silent or shorter than a moment, "
                + "and tell the person that the microphone gave no sound and what to try.")
        }
        return out
    }

    /// Audit the Swift sources of one app and of its local packages, without their tests. Only a test run fails on it: an app has to open in the
    /// Simulator or on a device for somebody to look into its recording.
    public static func audit(workdir: String, action: String = "test") -> [String] {
        guard action == "test" else { return [] }
        let files = InfoPlistAudit.files(workdir, skip: InfoPlistAudit.skipDirs.subtracting(["Packages"])).swift.sorted()
        return problems(files.compactMap { f in Files.read(Files.join(workdir, f)).map { (f, $0) } })
    }
}
