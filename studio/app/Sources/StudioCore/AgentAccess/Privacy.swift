// Screen privacy: the always-on "screen in use" session (drawn by ScreenIndicator), the owner's Stop, time-boxed desktop access,
// protected apps that block all screen access while they are open, and retention of whole-desktop screenshots.
@_spi(Internal) import SwilChainCore
import AppKit
import Foundation

public enum Privacy {
    /// Who is using the screen in this process ("qa on demo"); set by the agent MCP server.
    static var who = "an agent"
    /// Test hook: no indicator process is started when false.
    static var showIndicator = true
    /// Test hook: bundle ids of the apps with a window on screen.
    static var onScreenApps: () -> [(id: String, name: String)] = {
        let wins = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let pids = Set(wins.filter { ($0[kCGWindowLayer as String] as? Int) == 0 }.compactMap { $0[kCGWindowOwnerPID as String] as? Int })
        return pids.compactMap { NSRunningApplication(processIdentifier: pid_t($0)) }
            .compactMap { a in a.bundleIdentifier.map { ($0, a.localizedName ?? $0) } }
    }
    /// The frame stays this long after the last look or action, so it does not flicker between an agent's steps.
    static let linger = 45.0
    static let pause = 600.0

    static var sessionPath: String { Files.join(Config.home(), "screen-session.json") }
    static var stopPath: String { Files.join(Config.home(), "screen-stop") }
    static var lockPath: String { Files.join(Config.home(), "screen-indicator.lock") }

    // ---------------------------------------------------------------- desktop access (time-boxed)
    /// When the current whole-desktop grant ends, or nil (off, or no limit).
    public static func desktopExpires() -> Double? {
        let c = Config.get("security.desktop_control"), mins = Config.get("privacy.session_minutes").int
        guard c["enabled"].truthy, mins > 0, let at = c["enabled_at"].optDbl else { return nil }
        return at + Double(mins) * 60
    }

    /// Whole-desktop control is on and its time box has not run out. An expired grant is switched off (audited).
    public static func desktopEnabled() -> Bool {
        guard Config.get("security.desktop_control.enabled").truthy else { return false }
        if let end = desktopExpires(), now() >= end {
            if (try? Config.set("security.desktop_control.enabled", false)) != nil { _ = try? DB.audit("privacy.desktop_expired", ref: "after \(Config.get("privacy.session_minutes").int) minutes") }
            return false
        }
        return true
    }

    // ---------------------------------------------------------------- session + stop
    /// Why no app may be operated right now, or nil: the owner pressed Stop.
    static func stopped() -> String? {
        guard let until = Double(Files.read(stopPath)?.trimmed ?? ""), now() < until else { return nil }
        return "the owner stopped screen access; do not retry before \(fmtTime(until, "HH:mm"))"
    }

    /// Why the screen may not be used right now, or nil: the owner pressed Stop, or a protected app is open.
    public static func blocked() -> String? {
        if let why = stopped() { return why }
        let protected = Set(Config.get("privacy.protected_apps").strings)
        let open = onScreenApps().filter { protected.contains($0.id) }.map(\.name)
        if !open.isEmpty {
            return "screen access is blocked while a protected app is open (\(Set(open).sorted().joined(separator: ", "))); the owner must close or hide it"
        }
        return nil
    }

    /// Record that the screen is being used (mode: desktop = the whole screen, app = the app under test) and make sure the
    /// indicator is showing. Throws when the screen is blocked.
    public static func use(_ mode: String, _ project: String = "") throws {
        if let why = blocked() { throw StudioError.value(why) }
        let old = JSON.parse(Files.read(sessionPath) ?? "") ?? [:], t = now()
        let fresh = t - old["ts"].dbl > linger
        let s: JSON = ["mode": J(mode == "desktop" || (!fresh && old["mode"].s == "desktop") ? "desktop" : "app"), "who": J(who), "project": J(project),
                       "pid": .int(Int(getpid())), "ts": .double(t), "started": .double(fresh ? t : old["started"].dbl)]
        try? Files.write(sessionPath, s.dump())
        if fresh {
            _ = try? DB.audit("privacy.screen_session", project: project.isEmpty ? nil : project, ref: mode, ["who": J(who)])
            purgeScreenshots()
        }
        startIndicator()
    }

    /// The live screen session {mode, who, project, started, ts}, or nil when nothing is using the screen.
    public static func session() -> JSON? {
        guard let s = JSON.parse(Files.read(sessionPath) ?? ""), now() - s["ts"].dbl < linger, kill(pid_t(s["pid"].int), 0) == 0 else { return nil }
        return s
    }

    /// The owner's Stop: ends the session, switches whole-desktop control off and pauses app driving for ten minutes.
    public static func stop(actor: String = "owner") throws {
        try? FileManager.default.removeItem(atPath: sessionPath)
        _ = try? DB.audit("privacy.screen_stopped", actor: actor)
        let paused = Result { try Files.write(stopPath, String(now() + pause)) }
        if Config.get("security.desktop_control.enabled").truthy { try Config.set("security.desktop_control.enabled", false) }
        try paused.get()
    }

    /// Lift the pause that Stop put on app driving.
    public static func resume() { try? FileManager.default.removeItem(atPath: stopPath) }

    static func startIndicator() {
        guard showIndicator, env("STUDIO_QA") == nil else { return }
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return }          // an indicator already holds the lock
        flock(fd, LOCK_UN)
        let bin = Config.studioBin()
        guard Files.executable(bin) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["screen-indicator"]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    // ---------------------------------------------------------------- screenshots
    /// They are in the folder of an app or of a work item (Config.artifacts). The build caches beside them hold tens of thousands of files.
    static func desktopShots() -> [String] {
        func below(_ dirs: [String]) -> [String] { dirs.flatMap { d in Files.ls(d).filter { !$0.hasPrefix("DerivedData-") }.map { Files.join(d, $0) } } }
        let top = below([Files.join(Config.home(), "artifacts")]), apps = below(top)
        let items = below(apps.filter { Rx("/w\\d+$").first($0) != nil })
        return (top + apps + items).filter { let n = ($0 as NSString).lastPathComponent; return n.hasPrefix("desktop-") && n.hasSuffix(".png") }
    }

    /// Delete whole-desktop screenshots older than the retention setting (all of them with `all`). Returns how many were deleted.
    /// `spare`: seconds a new one always stays. With "delete after use", an agent may only now be getting it.
    @discardableResult
    public static func purgeScreenshots(all: Bool = false, spare: Double = 0) -> Int {
        let cutoff = now() - max(spare, Double(Config.get("privacy.desktop_screenshot_keep_days").int) * 86400)
        let gone = desktopShots().filter { all || Files.mtime($0) < cutoff }
        gone.forEach { try? FileManager.default.removeItem(atPath: $0) }
        if all { _ = try? DB.audit("privacy.screenshots_deleted", actor: "owner", ref: "\(gone.count)") }
        return gone.count
    }

    /// Called once a screenshot has been handed to the agent: with "delete after use" nothing of the desktop stays on disk.
    static func used(_ image: String) {
        if (image as NSString).lastPathComponent.hasPrefix("desktop-"), Config.get("privacy.desktop_screenshot_keep_days").int <= 0 {
            try? FileManager.default.removeItem(atPath: image)
        }
    }

    // ---------------------------------------------------------------- settings
    public static func setSessionMinutes(_ n: Int) throws {
        guard [0, 15, 60, 480].contains(n) else { throw StudioError.value("session minutes must be 15, 60, 480 or 0 (no limit)") }
        try Config.set("privacy.session_minutes", .int(n))
    }

    public static func setKeepDays(_ n: Int) throws {
        guard (0...365).contains(n) else { throw StudioError.value("keep days must be 0 (delete after use) to 365") }
        try Config.set("privacy.desktop_screenshot_keep_days", .int(n))
        purgeScreenshots()
    }

    public static func protect(_ bundleId: String, _ on: Bool) throws {
        let id = bundleId.trimmed
        guard id.contains("."), !id.contains(" "), id.count <= 200 else { throw StudioError.value("give an app bundle id such as com.example.Bank") }
        let ids = Config.get("privacy.protected_apps").strings
        guard on || ids.contains(id) else { throw StudioError.value("\(id) is not a protected app") }
        try Config.set("privacy.protected_apps", J(ids.filter { $0 != id } + (on ? [id] : [])))
    }

    /// Everything the Privacy card and `studio privacy` show.
    public static func state() -> JSON {
        let shots = desktopShots()
        let bytes = shots.reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1))?[.size] as? NSNumber)?.intValue ?? 0) }
        let stop = Double(Files.read(stopPath)?.trimmed ?? "").flatMap { now() < $0 ? $0 : nil }
        return ["session": session() ?? .null, "desktop": .bool(desktopEnabled()), "desktop_expires": J(desktopExpires()),
                "session_minutes": Config.get("privacy.session_minutes"), "keep_days": Config.get("privacy.desktop_screenshot_keep_days"),
                "protected_apps": Config.get("privacy.protected_apps"), "screenshots": .int(shots.count), "screenshot_bytes": .int(bytes),
                "stopped_until": J(stop)]
    }
}
