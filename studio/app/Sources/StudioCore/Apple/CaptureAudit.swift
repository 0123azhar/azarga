// Audit of code that records sound, run after every test of an app beside `InfoPlistAudit`. A recorder can give nothing but silence although
// permission is granted: during a call, while another app has the microphone, through iPhone Mirroring. No error is thrown, so an app that does
// not look saves an empty take as if it were one. Tests that hand the app a finished file cannot show that. Problems fail the check.
@_spi(Internal) import SwilChainCore
import Foundation

public enum CaptureAudit {
    static let named = Rx("\\b(\\w+)\\s*(?::\\s*AVAudioRecorder\\b|=\\s*(?:try[?!]?\\s*)?AVAudioRecorder\\()")
    /// `recorder?.record()` as a whole statement: nobody has its answer, unless what stands around it takes it (`answered`).
    static let start = Rx("^(?:_\\s*=\\s*)?(?:\\w+[?!]?\\.)*(\\w+)[?!]?\\.record\\((?:(?:atTime|forDuration):.*)?\\)$")
    /// What tells sound from silence. Samples do not count: they are read to draw or to convert a finished file, too.
    static let level = Rx("\\b(averagePower|peakPower)\\b")
    static let goesOn = Rx("(=|&&|\\|\\||[(,!?:]|\\b(return|guard|if|while|try|await|in))$"), branch = Rx("^(if|guard|while|for|else|switch|do|catch)\\b")
    static let gives = Rx("\\bBool\\b|\\breturn\\b|[^=!<>]=[^=]")

    struct Statement { var text: String, line: Int, before: Character = "\n", after: Character = "\n" }

    /// Statements in the order they stand, each with the mark before and after it: `{`, `}`, `;`, or a line end when there is no other.
    static func statements(_ text: String) -> [Statement] {
        var out: [Statement] = [], mark: Character = "\n"
        func ended(by c: Character) {
            if c != "\n" { mark = c; if let last = out.indices.last, out[last].after == "\n" { out[last].after = c } }
        }
        for (i, line) in text.lines.enumerated() where !line.trimmed.hasPrefix("//") {
            var word = ""
            func close() {
                guard !word.trimmed.isEmpty else { return word = "" }
                out.append(Statement(text: word.trimmed, line: i + 1, before: mark))
                (word, mark) = ("", "\n")
            }
            for c in line.replacingOccurrences(of: "//.*$", with: "", options: .regularExpression) {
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
        return all[i].before == "{" && all[i].after == "}" && gives.test(last) && (!branch.test(last) || last.contains("Bool"))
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
            all.indices.filter { i in start.first(all[i].text).map { names.contains($0[1]) } == true && !answered(all, i) }.map { i in
                "Recording: \(file):\(all[i].line) ignores the answer of record(). It is false when the microphone cannot be had, and the app then "
                    + "shows a recording that does not run. Fix: check it, and tell the person that the recording did not begin."
            }
        }
        if !text.contains(where: { level.test($0.1) }) {
            out.append("Recording: \(first.0) records with AVAudioRecorder, but nothing in the app looks at whether sound arrives. During a call, while "
                + "another app has the microphone or through iPhone Mirroring it records silence without an error, although permission is granted. "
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
