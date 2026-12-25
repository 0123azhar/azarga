import Foundation

/// Runtime proof for the studio. Its device runs launch the app with STUDIO_PROBE=1; each `check` then prints one line,
/// `STUDIO_PROBE {"detail":"…","id":"W12.AC2","pass":true,…}`, and appends it to Library/Caches/studio-probe.jsonl. The studio
/// records each line as evidence for that acceptance criterion of that work item on that hardware. Without STUDIO_PROBE it does nothing.
/// Report only what the app itself observed (an authorization status, a scheduled request, a delivered callback, a measured
/// frame time); never pass a check the code did not see happen.
enum StudioProbe {
    static let enabled = ProcessInfo.processInfo.environment["STUDIO_PROBE"] == "1"
    static let run = ProcessInfo.processInfo.environment["STUDIO_PROBE_RUN"] ?? ""

    static func check(_ id: String, _ pass: Bool, _ detail: String = "") {
        guard enabled else { return }
        let fields: [String: Any] = ["id": id, "pass": pass, "detail": String(detail.prefix(300)), "run": run,
                                     "t": Date().timeIntervalSince1970]
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
        let line = Data("STUDIO_PROBE ".utf8) + data + Data("\n".utf8)
        try? FileHandle.standardOutput.write(contentsOf: line)
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let fd = open(dir.appendingPathComponent("studio-probe.jsonl").path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        line.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }
}
