// Audit of code that records sound, run after every successful Xcode build beside `InfoPlistAudit`. A recorder can give nothing but silence
// although permission is granted: during a call, while another app has the microphone, through iPhone Mirroring. No error is thrown, so an app
// that does not look saves an empty take as if it were one. Tests with a finished file cannot show that. Problems fail the check.
@_spi(Internal) import SwilChainCore
import Foundation

public enum CaptureAudit {
    static let recorder = Rx("\\bAVAudioRecorder\\b")
    /// `recorder?.record()` as a statement of its own: whether it began is thrown away.
    static let unheard = Rx("^\\s*(_\\s*=\\s*)?(\\w+[?!]?\\.)+record\\(((atTime|forDuration):.*)?\\)\\s*;?\\s*(//.*)?$")
    /// What tells sound from silence: the recorder's level, or the samples themselves.
    static let level = Rx("\\b(averagePower|peakPower|floatChannelData|int16ChannelData|int32ChannelData)\\b")

    /// What is wrong in these sources (path, text), each a self-contained instruction for the fixing agent.
    static func problems(_ sources: [(String, String)]) -> [String] {
        let code = sources.map { file, text in (file, text.lines.map { $0.trimmed.hasPrefix("//") ? "" : $0 }) }
        let recording = code.filter { _, lines in lines.contains(where: recorder.test) }
        guard let first = recording.first else { return [] }
        var out = recording.flatMap { file, lines in
            lines.enumerated().filter { unheard.test($0.element) }.map { i, _ in
                "Recording: \(file):\(i + 1) ignores the answer of record(). It is false when the microphone cannot be had, and the app then shows a "
                    + "recording that does not run. Fix: check it, and tell the person that the recording did not begin."
            }
        }
        if !code.contains(where: { _, lines in lines.contains(where: level.test) }) {
            out.append("Recording: \(first.0) records with AVAudioRecorder, but nothing in the app looks at whether sound arrives. During a call, while "
                + "another app has the microphone or through iPhone Mirroring it records silence without an error, although permission is granted. "
                + "Fix: set isMeteringEnabled, read averagePower(forChannel:) while it records, keep no take that is silent or shorter than a moment, "
                + "and tell the person that the microphone gave no sound and what to try.")
        }
        return out
    }

    /// Audit the Swift sources of one app, without its tests.
    public static func audit(workdir: String) -> [String] {
        problems(InfoPlistAudit.files(workdir).swift.sorted().compactMap { f in Files.read(Files.join(workdir, f)).map { (f, $0) } })
    }
}
