@_spi(Internal) import SwilChainCore
import Foundation

/// Live activity of a work item: one readable line per agent step, appended while its provider CLI streams.
public enum Activity {
    public static func path(_ workId: Int) -> String { Files.join(Config.gsHome(), "logs", "work-\(workId).log") }

    /// Turn one stream-json line (Claude or Codex) into a short readable line, or nil to skip it.
    public static func summarize(_ line: String) -> String? { StreamSummary.line(line) }

    static func append(_ workId: Int, _ text: String) {
        let p = path(workId)
        try? Files.mkdir(Files.join(Config.gsHome(), "logs"))
        let data = Data("[\(fmtTime(now(), "HH:mm:ss"))] \(text)\n".utf8)
        if let h = FileHandle(forWritingAtPath: p) { h.seekToEndOfFile(); h.write(data); try? h.close() }
        else { FileManager.default.createFile(atPath: p, contents: data) }
    }

    /// Last `maxBytes` of a work item's activity log ("" when none).
    public static func tail(_ workId: Int, maxBytes: Int = 60_000) -> String {
        guard let h = FileHandle(forReadingAtPath: path(workId)) else { return "" }
        defer { try? h.close() }
        let size = h.seekToEndOfFile()
        h.seek(toFileOffset: size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0)
        return String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
    }
}
