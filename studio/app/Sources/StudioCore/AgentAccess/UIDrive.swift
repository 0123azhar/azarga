// Drive the app under test like a person would: launch it on this Mac or in the iOS Simulator, look at it (accessibility tree +
// screenshot), and tap, type, press keys and scroll. An app in the simulator is operated from inside it (SimulatorDriver), which needs no
// permission. For an app on this Mac it uses the macOS Accessibility API, so it needs the Accessibility permission for the process that runs
// the studio, and Screen Recording for screenshots of its window. The same way, through the window that shows the simulator (SimulatorWindow),
// it reaches a simulated app that the owner looks at, or for which the driver did not start. Missing permissions are reported as blockers.
@_spi(Internal) import SwilChainCore
import Foundation
import ApplicationServices
import AppKit

public enum UIDrive {
    /// `ax` is nil for an element that the driver in the simulator found; `touch` is where to tap when that is not the middle.
    struct El {
        let ax: AXUIElement?, role: String, label: String, value: String, frame: CGRect
        var touch: CGPoint?
        var spot: CGPoint { touch ?? CGPoint(x: frame.midX, y: frame.midY) }
    }

    /// Session of the app being driven, kept per project so it survives agent restarts.
    static var qaSession: String?
    static func sessionPath(_ project: String) -> String {
        if project == "game-producer", let path = qaSession { return path }
        return Files.join(Config.artifacts(project), "ui-session.json")
    }
    static func session(_ project: String) -> JSON { JSON.parse(Files.read(sessionPath(project)) ?? "") ?? [:] }

    public static func trusted(prompt: Bool = false) -> Bool {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary)
    }
    static let needAX = "Accessibility permission missing: the owner must allow Game Studio (or the terminal running studio) in "
        + "System Settings > Privacy & Security > Accessibility"

    /// While the Mac's screen is locked, macOS shows no program the windows of another, and keys go to the login window.
    static var locked: () -> Bool = { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }    // tests set it
    static let lockedScreen = "the Mac's screen is locked: macOS hides every window, so there are no elements, taps, keys or scrolling until the owner unlocks it"

    /// The driver in the simulator, for a session that was launched with it.
    static func driver(_ project: String) -> SimulatorDriver? {
        let s = session(project)
        return s["driver"].truthy ? SimulatorDriver(udid: s["udid"].s, bundle: s["bundle"].s) : nil
    }

    // ------------------------------------------------------------------ launch
    /// Build if needed, launch, and remember the session. platform: macos | ios-sim. Returns result, summary. `window`: the owner wants to
    /// look at the app, so the simulator is shown. Agents need no window, and none comes up over what the owner is doing.
    public static func launch(_ project: String, _ workId: Int?, _ platform: String, simulator: String = "", window: Bool = false) throws -> JSON {
        if project == "game-producer" {
            guard platform == "macos" else { throw StudioError.value("studio self-QA supports macos only") }
            quit(project)
            let home = Files.join(NSTemporaryDirectory(), "game-studio-qa-home-\(UUID().uuidString)")
            try Files.mkdir(home)
            let (app, _) = try Apple.studioQAApp()
            let session = Files.join(home, "ui-session.json")
            qaSession = session
            let cfg = NSWorkspace.OpenConfiguration(); cfg.createsNewApplicationInstance = true; cfg.activates = true
            cfg.environment = ["GAME_STUDIO_HOME": home, "STUDIO_QA": "1", "STUDIO_REMOTE_DISABLED": "1"]
            var pid: pid_t = 0, err = ""
            let sem = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: cfg) { ra, e in pid = ra?.processIdentifier ?? 0; err = e.map { "\($0)" } ?? ""; sem.signal() }
            _ = sem.wait(timeout: .now() + 30)
            guard pid > 0 else { throw StudioError.value("could not launch Game Studio QA: \(err)") }
            var record: JSON = ["platform": "macos", "own": true, "qa_home": J(home)]
            StoredProcess.remember(pid, in: &record)
            try Files.write(session, record.dump())
            Thread.sleep(forTimeInterval: 3)
            guard alive(project) else { return ["result": "fail", "summary": "the QA app exited right after launch"] }
            return ["result": "pass", "summary": "launched isolated Game Studio QA instance"]
        }
        guard let p = try DB.project(project) else { throw StudioError.value("unknown project \(project)") }
        var sim = JSON.null
        if platform == "ios-sim" {
            let (sel, st) = Apple.readySimulator(Simulator.wanted(p, simulator))
            guard let d = sel else { return ["result": "blocked", "summary": st["detail"]] }
            guard SimulatorDriver.free(d["udid"].s) else { return ["result": "blocked", "summary": J(SimulatorDriver.busy)] }     // before this app is ended: it may be the one under test
            sim = d
        }
        end(project, keepDriver: !window)
        var s: JSON = ["platform": J(platform)], launched = 0.0, through = ""
        switch platform {
        case "macos":
            let b = try Apple.xcode(project, workId, "macos", "build")
            if b["result"].s != "pass" { return ["result": b["result"], "summary": J("build failed: \(b["summary"].s)")] }
            let app = Apple.appPath(project, "macos")
            guard !app.isEmpty else { return ["result": "fail", "summary": "no macOS build to launch"] }
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.createsNewApplicationInstance = true
            cfg.activates = true
            var pid: pid_t = 0, err = ""
            let sem = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: cfg) { ra, e in
                pid = ra?.processIdentifier ?? 0
                err = e.map { "\($0)" } ?? ""
                sem.signal()
            }
            _ = sem.wait(timeout: .now() + 30)
            guard pid > 0 else { return ["result": "fail", "summary": J("could not launch \(app): \(err)")] }
            StoredProcess.remember(pid, in: &s)
            s["own"] = true
            launched = now()
        case "ios-sim":
            let d = sim, udid = d["udid"].s
            var noDriver = window ? "the owner looks at the app" : ""
            if !window { do { try SimulatorDriver(udid: udid, bundle: "").start() } catch { noDriver = "\(error)" } }        // gets ready during the build
            if !noDriver.isEmpty, let no = try openWindow(d) { return no }
            let b = try Apple.xcode(project, workId, "ios-sim", "build", device: d)
            if b["result"].s != "pass" { return ["result": b["result"], "summary": J("simulator build failed: \(b["summary"].s)")] }
            let app = Apple.appPath(project, "ios-sim")
            guard !app.isEmpty else { return ["result": "fail", "summary": "no simulator build to install"] }
            let i = Apple.sh(["xcrun", "simctl", "install", udid, app], timeout: 300)
            if i.0 != 0 { return ["result": "fail", "summary": J("install failed: \(i.1.trimmed.tail(300))")] }
            let bundle = Apple.bundleId(app, p)
            s["bundle"] = J(bundle); s["udid"] = J(udid); s["device"] = d["name"]
            let l = Apple.sh(["xcrun", "simctl", "launch", "--terminate-running-process", udid, bundle], timeout: 120)
            if l.0 != 0 { return ["result": "fail", "summary": J("launch failed: \(l.1.trimmed.tail(300))")] }
            launched = now()
            if noDriver.isEmpty, let own = pid_t(l.1.trimmed.split(separator: " ").last ?? "") {
                StoredProcess.remember(own, in: &s)
                do { _ = try SimulatorDriver(udid: udid, bundle: bundle).look() } catch {
                    if StoredProcess.running(s) != nil {                                    // the app runs, so this is about the driver
                        noDriver = "\(error)"
                        if let no = try openWindow(d) { return no }
                    }
                }
                s["driver"] = .bool(noDriver.isEmpty)
            }
            if !s["driver"].truthy {
                if let no = try findWindow(d, &s) { return no }
                launched = now()                                                // the window needs its time too
            }
            if !window, !noDriver.isEmpty { through = ", through its window, because the driver did not start: \(noDriver.cut(200))" }
        default: throw StudioError.value("platform must be macos or ios-sim")
        }
        try Files.write(sessionPath(project), s.dump())
        Thread.sleep(forTimeInterval: max(0, launched + 3 - now()))
        let where_ = platform == "macos" ? "this Mac" : "Simulator \(s["device"].s)", up = alive(project)
        let what = up ? "launched for UI testing on \(where_)" : "the app exited right after launch (crash on launch?)"
        try Apple.record(project, workId, "ui", "launch", where_, up ? "pass" : "fail", what)
        if !up { return ["result": "fail", "summary": J(what)] }
        return ["result": "pass", "summary": J("launched on \(where_)\(through)" + (trusted() || s["driver"].truthy ? "" : ". Warning: \(needAX)"))]
    }

    /// Show the simulator in a window, before the build so that it is there after it. Returns why the app cannot be launched, if so.
    private static func openWindow(_ d: JSON) throws -> JSON? {
        let viewer = SimulatorWindow.app()
        if viewer.isHub, try Apple.devices().contains(where: { $0["name"].s == d["name"].s }) {
            return ["result": "blocked", "summary": J("a connected device has the same name as the simulator \(d["name"].s), so their windows cannot be told apart; "
                                                      + "rename the device, or choose another simulator (apple.simulator)")]
        }
        _ = Apple.sh(SimulatorWindow.command(viewer, udid: d["udid"].s), timeout: 60)
        return nil
    }

    /// The app that shows the simulator becomes the one that is read and touched. Its window may have been closed during the build, or not
    /// be listed yet: open it again and wait.
    private static func findWindow(_ d: JSON, _ s: inout JSON) throws -> JSON? {
        let viewer = SimulatorWindow.app()
        func running() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: SimulatorWindow.bundles[viewer.isHub ? 1 : 0]).first
                ?? Apple.sh(["pgrep", "-x", viewer.isHub ? "DeviceHub" : "Simulator"], timeout: 10).1.lines.compactMap { pid_t($0.trimmed) }.first.flatMap { NSRunningApplication(processIdentifier: $0) }
        }
        var found = running()
        if found == nil || viewer.isHub {                         // Device Hub: brings the window to the front, and makes it again if it was closed
            let o = Apple.sh(SimulatorWindow.command(viewer, udid: d["udid"].s), timeout: 60)
            for _ in 0..<30 where found == nil { Thread.sleep(forTimeInterval: 0.5); found = running() }
            if found == nil {
                return ["result": "blocked", "summary": J("the app runs in Simulator \(d["name"].s) but \((viewer.path as NSString).lastPathComponent) did not open"
                                                        + (o.0 == 0 ? "" : ": \(o.1.trimmed.cut(200))") + "; open it, then call ui_launch again")]
            }
        }
        guard let sim = found else { return ["result": "fail", "summary": "the app that shows the simulator is not running"] }
        sim.activate()
        StoredProcess.remember(sim.processIdentifier, in: &s)
        if viewer.isHub { s["window"] = J(SimulatorWindow.title(d)) }
        return nil
    }

    /// The app under test while it runs, else 0.
    static func pid(_ project: String) -> pid_t { StoredProcess.running(session(project)) ?? 0 }
    static func alive(_ project: String) -> Bool { pid(project) > 0 }

    /// What `quit` found: no session, the app gone, or the app still running 5 s after the quit request (a modal sheet, a hang).
    public enum QuitResult: Equatable { case nothing, quit, stillRunning(pid_t) }

    /// Quit the app the studio launched (never the one that shows the simulator; the simulated app is terminated instead). An app still
    /// running after 5 s keeps its session, so ui_view and ui_quit still reach it.
    static var quitGrace = 5.0                                   // tests shorten it

    @discardableResult
    public static func quit(_ project: String) -> QuitResult { end(project) }

    /// `keepDriver`: the app is launched again at once, and a driver that runs needs no ten seconds to start.
    @discardableResult
    private static func end(_ project: String, keepDriver: Bool = false) -> QuitResult {
        let s = session(project)
        if s["platform"].s == "ios-sim", let p = try? DB.project(project) {
            // with a driver the session knows the app itself: when it is gone, one that runs now belongs to a test
            if !s["driver"].truthy || alive(project) { _ = Apple.sh(["xcrun", "simctl", "terminate", s["udid"].s, firstNonEmpty(s["bundle"].s, p["bundle_id"].s)], timeout: 60) }
            if s["driver"].truthy, !keepDriver { SimulatorDriver.stop(s["udid"].s) }
        } else if s["own"].truthy, alive(project) {
            let p = pid(project), end = now() + quitGrace
            NSRunningApplication(processIdentifier: p)?.terminate()
            while kill(p, 0) == 0, now() < end { usleep(100_000) }
            if kill(p, 0) == 0 { return .stillRunning(p) }
        }
        try? FileManager.default.removeItem(atPath: sessionPath(project))
        if project == "game-producer" { qaSession = nil }
        return s.obj.isEmpty ? .nothing : .quit
    }

    // ------------------------------------------------------------------ look
    static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    static func str(_ e: AXUIElement, _ name: String) -> String {
        guard let v = attr(e, name) else { return "" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return ""
    }
    static func frame(_ e: AXUIElement) -> CGRect {
        var p = CGPoint.zero, sz = CGSize.zero
        if let v = attr(e, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &sz) }
        return CGRect(origin: p, size: sz)
    }
    static let actionable: Set<String> = ["AXButton", "AXTextField", "AXTextArea", "AXSecureTextField", "AXCheckBox", "AXRadioButton",
        "AXSlider", "AXPopUpButton", "AXMenuButton", "AXLink", "AXTabGroup", "AXCell", "AXSwitch", "AXIncrementor", "AXComboBox", "AXSearchField",
        "AXMenuItem", "AXDisclosureTriangle", "AXSegmentedControl"]
    static let simChrome: Set<String> = ["Home", "Lock", "Rotate Left", "Rotate Right", "Volume Up", "Volume Down", "Save Screen", "Action"]

    /// An element of the accessibility tree, for the search for the simulated screen.
    private struct Node: ScreenPart {
        let ax: AXUIElement
        var role: String { str(ax, kAXRoleAttribute) }
        var subrole: String { str(ax, kAXSubroleAttribute) }
        var title: String { str(ax, kAXTitleAttribute) }
        var children: [Node] { ((attr(ax, kAXChildrenAttribute) as? [AXUIElement]) ?? []).map(Node.init) }
    }

    /// The window of Device Hub that shows this app's simulator.
    private static func hubWindow(_ project: String) -> Node? {
        let p = pid(project), title = session(project)["window"].s
        guard p > 0, !title.isEmpty else { return nil }
        return Node(ax: AXUIElementCreateApplication(p)).children.first { $0.role == "AXWindow" && $0.title == title }
    }

    /// The simulated screen in that window; nil without the window. Device Hub fills it in only while it is the active app, and never in a
    /// window that was already open when the simulator started: that one is closed and opened again, once for each launch.
    private static func hubScreen(_ project: String, _ app: AXUIElement) -> AXUIElement? {
        let title = session(project)["window"].s
        func screen(tries: Int) -> AXUIElement? {
            for n in 0..<tries {
                if n > 0 { Thread.sleep(forTimeInterval: 0.25) }
                if let s = SimulatorWindow.screen(Node(ax: app), title: title), !s.children.isEmpty { return s.ax }
            }
            return nil
        }
        if let s = screen(tries: 1) { return s }
        activate(project)
        if let s = screen(tries: 12) { return s }
        var s = session(project)
        if !s["reopened"].truthy {
            s["reopened"] = true
            try? Files.write(sessionPath(project), s.dump())
            if let w = hubWindow(project), let close = attr(w.ax, kAXCloseButtonAttribute) {
                AXUIElementPerformAction(close as! AXUIElement, kAXPressAction as CFString)
                Thread.sleep(forTimeInterval: 0.5)
            }
            _ = Apple.sh(SimulatorWindow.command(SimulatorWindow.app(), udid: s["udid"].s), timeout: 60)
            if let s = screen(tries: 24) { return s }
        }
        return SimulatorWindow.screen(Node(ax: app), title: title)?.ax
    }

    /// What a person would call an element of a Mac window. An empty field often has nothing but the grey text in it.
    static func name(_ get: (String) -> String) -> String {
        firstNonEmpty(get(kAXTitleAttribute), get(kAXDescriptionAttribute), get("AXLabel"), get(kAXPlaceholderValueAttribute), get(kAXHelpAttribute))
    }

    /// Where a scroll without a target begins in a Mac app: in the largest part of the window that scrolls, else in its middle. The first
    /// element is mostly a title or a toolbar, and nothing scrolls there.
    private static func middle(_ project: String) -> CGPoint? {
        guard session(project)["platform"].s != "ios-sim" else { return nil }
        let app = AXUIElementCreateApplication(pid(project))
        guard let w = attr(app, kAXFocusedWindowAttribute) ?? attr(app, kAXMainWindowAttribute) ?? (attr(app, kAXWindowsAttribute) as? [AXUIElement])?.first else { return nil }
        let window = frame(w as! AXUIElement)
        var best = CGRect.zero, seen = 0
        func walk(_ e: AXUIElement, _ depth: Int) {
            seen += 1
            guard depth < 20, seen < 1000 else { return }
            if str(e, kAXRoleAttribute) == "AXScrollArea" {
                let f = frame(e).intersection(window)
                if !f.isNull, f.width * f.height > best.width * best.height { best = f }
                return
            }
            for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(c, depth + 1) }
        }
        walk(w as! AXUIElement, 0)
        let f = best.isEmpty ? window : best
        return f.isEmpty ? nil : CGPoint(x: f.midX, y: f.midY)
    }

    /// Visible elements worth reporting (actionable, or carrying text), in reading order. Capped for token cost.
    static func elements(_ project: String, cap: Int = 200) -> [El] {
        let p = pid(project)
        guard p > 0 else { return [] }
        let app = AXUIElementCreateApplication(p)
        AXUIElementSetMessagingTimeout(app, 3)
        var out: [El] = [], seen = 0
        func walk(_ e: AXUIElement, _ depth: Int) {
            guard depth < 40, out.count < cap, seen < 5000 else { return }
            seen += 1
            let role = str(e, kAXRoleAttribute)
            let label = name { str(e, $0) }
            let value = str(e, kAXValueAttribute), f = frame(e)
            if f.width > 0, f.height > 0, !["AXApplication", "AXWindow", "AXMenuBar", "AXMenuBarItem"].contains(role),
               actionable.contains(role) || !label.isEmpty || (!value.isEmpty && role == "AXStaticText"),
               !(session(project)["platform"].s == "ios-sim" && simChrome.contains(label)) {
                out.append(El(ax: e, role: role, label: label, value: value, frame: f))
            }
            if role == "AXMenuBar" { return }
            for c in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(c, depth + 1) }
        }
        if session(project)["window"].s.isEmpty { walk(app, 0) } else if let screen = hubScreen(project, app) { walk(screen, 0) }
        return out
    }

    static func line(_ i: Int, _ e: El) -> String {
        var s = "\(i) \(e.role.replacingOccurrences(of: "AX", with: ""))"
        if !e.label.isEmpty { s += " \"\(e.label.cut(60))\"" }
        if !e.value.isEmpty, e.value != e.label { s += " = \"\(e.value.cut(60))\"" }
        return s + " @\(Int(e.spot.x)),\(Int(e.spot.y))"
    }

    /// Screenshot of the app (simulator screen, or the app's front window). Returns the PNG path or an error.
    public static func screenshot(_ project: String, _ workId: Int?) -> (String, String) {
        let s = session(project), path = Files.join(Config.artifacts(project, workId), "ui-\(fmtTime(now(), "HHmmss"))-\(Int.random(in: 100...999)).png")
        if s["platform"].s == "ios-sim" {
            let r = Apple.sh(["xcrun", "simctl", "io", s["udid"].s, "screenshot", "--type=png", path], timeout: 60)
            return r.0 == 0 ? (path, "") : ("", r.1.trimmed.tail(200))
        }
        let wins = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        guard let w = wins.first(where: { ($0[kCGWindowOwnerPID as String] as? Int) == Int(pid(project)) && ($0[kCGWindowLayer as String] as? Int) == 0 }),
              let wid = w[kCGWindowNumber as String] as? Int else { return ("", "no visible window") }
        let r = Apple.sh(["screencapture", "-x", "-o", "-l\(wid)", path], timeout: 30)
        if r.0 != 0 || !Files.exists(path) {
            return ("", "screenshot failed; the owner may need to allow Screen Recording for Game Studio in System Settings > Privacy & Security")
        }
        _ = Apple.sh(["sips", "-Z", "1200", path], timeout: 30)          // bound image tokens
        return (path, "")
    }

    /// One look with another appearance (light, dark) or text size (normal, largest).
    static func shown<T>(_ project: String, appearance: String, textSize: String, wait: Double = 1.5, _ look: () throws -> T) throws -> T {
        guard !appearance.isEmpty || !textSize.isEmpty else { return try look() }
        let s = session(project)
        guard s["platform"].s == "ios-sim" else { throw StudioError.value("appearance and text_size work only for an app that runs in the iOS Simulator") }
        return try SimulatorDisplay.shown(s["udid"].s, appearance: appearance, textSize: textSize, wait: wait, look)
    }

    /// Text view of the screen: numbered elements with their centre in screen points. query filters by label/value/role.
    public static func view(_ project: String, query: String = "", max: Int = 60) -> (Bool, String) {
        guard alive(project) else { return (false, "no app running; call ui_launch first") }
        let q = query.lowercased()
        func matches(_ e: El) -> Bool { q.isEmpty || "\(e.role) \(e.label) \(e.value)".lowercased().contains(q) }
        func list(_ all: [El]) -> String {
            listed[project] = all
            let els = all.enumerated().filter { matches($0.element) }, lines = els.prefix(max).map { line($0.offset, $0.element) }
            return (lines.isEmpty ? ["(no matching elements)"] : lines).joined(separator: "\n") + (els.count > max ? "\n... \(els.count - max) more (use query)" : "")
        }
        if let d = driver(project) {
            do {
                let s = try d.look(), below = s.hidden.filter(matches).map { "\"\(firstNonEmpty($0.label, $0.value).cut(40))\"" }
                return (true, (s.note.isEmpty ? "" : "(\(s.note))\n") + list(s.els) + (below.isEmpty ? "" : "\nNot in sight, ui_scroll first: "
                    + below.prefix(12).joined(separator: ", ") + (below.count > 12 ? " and \(below.count - 12) more" : "")))
            } catch { return (false, "\(error)") }
        }
        if locked() {
            return session(project)["platform"].s == "ios-sim" ? (true, lockedScreen + ". The screenshot, and ui_view with appearance or text_size, still work") : (false, lockedScreen)
        }
        guard trusted() else { return (false, needAX) }
        return (true, list(elements(project)))
    }

    // ------------------------------------------------------------------ act
    /// What each app showed at the last look: an id means the element that had this number then, wherever it is now.
    static var listed: [String: [El]] = [:]

    static func target(_ project: String, _ id: Int?, _ label: String) throws -> El { try pick(project, elements(project), id, label) }

    static func pick(_ project: String, _ els: [El], hidden: [El] = [], _ id: Int?, _ label: String) throws -> El {
        guard id != nil || !label.isEmpty else { throw StudioError.value("name the element by id or label") }
        if let i = id {
            guard let old = listed[project] else { guard i >= 0, i < els.count else { throw StudioError.value("no element \(i); call ui_view again") }; return els[i] }
            guard i >= 0, i < old.count else { throw StudioError.value("no element \(i); call ui_view again") }
            let was = old[i], same = els.filter { $0.role == was.role && $0.label == was.label }
            func far(_ e: El) -> CGFloat { abs(e.frame.midX - was.frame.midX) + abs(e.frame.midY - was.frame.midY) }
            guard let now = same.min(by: { far($0) < far($1) }) else {
                throw StudioError.value("the screen has changed: \(was.role) \"\(was.label)\", element \(i) of the last look, is not there any more; call ui_view again")
            }
            return now
        }
        let l = label.lowercased()
        func named(_ e: El) -> Bool { e.label.lowercased() == l }
        func like(_ e: El) -> Bool { e.label.lowercased().contains(l) || e.value.lowercased().contains(l) }
        if let e = els.first(where: named) { return e }
        if !hidden.contains(where: named), let e = els.first(where: like) { return e }                  // "Delete" out of sight is not "Delete all data"
        throw StudioError.value(hidden.contains(where: like) ? "'\(label)' is outside the screen or under the keyboard: ui_scroll brings it into sight" : "no element labelled '\(label)'")
    }

    static func activate(_ project: String) {
        if let w = hubWindow(project) { AXUIElementPerformAction(w.ax, kAXRaiseAction as CFString) }    // typed keys go to the window in front
        NSRunningApplication(processIdentifier: pid(project))?.activate()
        Thread.sleep(forTimeInterval: 0.2)
    }

    /// To one process, or to this Mac like the keyboard and the mouse. Tests replace these three.
    nonisolated(unsafe) static var emit: (CGEvent, pid_t?) -> Void = { e, pid in if let pid { e.postToPid(pid) } else { e.post(tap: .cghidEventTap) } }
    nonisolated(unsafe) static var frontPause = 0.15
    nonisolated(unsafe) static var inFront: (pid_t) -> Bool = { (attr(AXUIElementCreateApplication($0), kAXFrontmostAttribute) as? Bool) == true }

    /// Keys, clicks and the wheel go to the app in front, and that may be a letter that the owner is writing: macOS does not always let another
    /// app come to the front when it is asked to. So this looks, and refuses.
    static func front(_ project: String) throws {
        let p = pid(project)
        activate(project)
        for n in 0..<12 where !inFront(p) {
            if n % 4 == 0 { AXUIElementSetAttributeValue(AXUIElementCreateApplication(p), kAXFrontmostAttribute as CFString, kCFBooleanTrue) }
            Thread.sleep(forTimeInterval: frontPause)
        }
        guard inFront(p) else { throw StudioError.value("the app did not come to the front, so nothing was sent: it would have reached another app. Try again when nobody uses this Mac") }
    }

    static func click(_ project: String, _ pt: CGPoint) throws {
        try front(project)
        let src = CGEventSource(stateID: .hidSystemState)
        for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            if let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: pt, mouseButton: .left) { emit(e, nil) }
            usleep(40_000)
        }
    }

    /// Where keys go: into the Mac app itself, also when the owner clicks elsewhere meanwhile. A simulator's window takes them only from the keyboard.
    private static func keyboard(_ project: String) -> pid_t? { session(project)["platform"].s == "macos" ? pid(project) : nil }

    static func press(_ project: String, _ k: (code: CGKeyCode, text: String?, flags: CGEventFlags)) throws {
        try front(project)
        post(k.code, text: k.text, flags: k.flags, held: session(project)["platform"].s == "ios-sim", to: keyboard(project))
    }

    static func write(_ project: String, _ text: String) throws {
        try front(project)
        for ch in text { post(0, text: String(ch), to: keyboard(project)) }
    }

    static func wheel(_ project: String, _ dy: Int, at pt: CGPoint) throws {
        try front(project)
        if let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) { emit(e, nil) }
        let steps = scrollSteps(dy)
        for _ in 0..<steps.count {
            if let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: steps.wheel, wheel2: 0, wheel3: 0) { emit(e, nil) }
            usleep(20_000)
        }
    }

    static func ready(_ project: String) throws {
        guard alive(project) else { throw StudioError.value("no app running; call ui_launch first") }
        if driver(project) != nil {                                  // uses neither the screen nor the mouse of this Mac
            if let why = Privacy.stopped() { throw StudioError.value(why) }
            return
        }
        guard !locked() else { throw StudioError.value(lockedScreen) }
        guard trusted() else { throw StudioError.value(needAX) }
        try Privacy.use("app", project)                              // shows the "screen in use" frame; refuses after the owner's Stop
    }

    /// Tap an element (by id from ui_view, or label), or a screen point. Prefers the accessibility press action.
    public static func tap(_ project: String, id: Int?, label: String, x: Int?, y: Int?) throws -> String {
        try ready(project)
        if let d = driver(project) {
            if id == nil, label.isEmpty, let x, let y { return try d.tap(x: x, y: y) }
            return try d.tap { try pick(project, $0.els, hidden: $0.hidden, id, label) }
        }
        activate(project)
        if id == nil, label.isEmpty, let x, let y {
            if !session(project)["window"].s.isEmpty {
                try SimulatorWindow.check(CGPoint(x: x, y: y), in: hubScreen(project, AXUIElementCreateApplication(pid(project))).map(frame))
            }
            try click(project, CGPoint(x: x, y: y)); settle(); return "clicked at \(x),\(y)" }
        let e = try target(project, id, label)
        guard let ax = e.ax else { throw StudioError.value("no element labelled '\(label)'") }
        let acts = (attr(ax, "AXActionNames") as? [String]) ?? {
            var a: CFArray?; AXUIElementCopyActionNames(ax, &a); return (a as? [String]) ?? []
        }()
        if acts.contains(kAXPressAction), AXUIElementPerformAction(ax, kAXPressAction as CFString) == .success {
            settle(); return "pressed \(e.role) \"\(e.label)\""
        }
        try click(project, CGPoint(x: e.frame.midX, y: e.frame.midY))
        settle()
        return "clicked \(e.role) \"\(e.label)\" at \(Int(e.frame.midX)),\(Int(e.frame.midY))"
    }

    static let keys: [String: CGKeyCode] = ["return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53,
                                            "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121]

    static let modifiers: [(flag: CGEventFlags, code: CGKeyCode)] = [(.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59)]

    /// `held` presses the modifiers as keys of their own, for a simulator: it is told which keys are down, and ignores the flags of a key.
    static func post(_ code: CGKeyCode, text: String? = nil, flags: CGEventFlags = [], held: Bool = false, to pid: pid_t? = nil) {
        let src = CGEventSource(stateID: .hidSystemState), mods = held ? modifiers.filter { flags.contains($0.flag) } : []
        func modifier(_ m: (flag: CGEventFlags, code: CGKeyCode), down: Bool) {
            guard let ev = CGEvent(keyboardEventSource: src, virtualKey: m.code, keyDown: down) else { return }
            ev.flags = down ? flags : []
            emit(ev, pid)
            usleep(15_000)
        }
        for m in mods { modifier(m, down: true) }
        defer { for m in mods.reversed() { modifier(m, down: false) } }
        for down in [true, false] {
            guard let ev = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
            ev.flags = flags
            if let t = text { let u = Array(t.utf16); ev.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            emit(ev, pid)
            usleep(15_000)
        }
    }

    /// Type text, optionally into an element first (sets its value directly when it allows that, else focuses and types).
    public static func type(_ project: String, _ text: String, id: Int?, label: String) throws -> String {
        try checkTyped(text)
        try ready(project)
        let named = id != nil || !label.isEmpty
        if let d = driver(project) { return try d.type(text, named ? { try pick(project, $0.els, hidden: $0.hidden, id, label) } : nil) }
        activate(project)
        if named {
            let e = try target(project, id, label)
            var settable: DarwinBoolean = false
            if session(project)["platform"].s == "macos", let ax = e.ax, fill(ax, text) { settle(); return "set \(e.role) \"\(e.label)\" to \"\(text.cut(60))\"" }
            if session(project)["platform"].s == "macos", let ax = e.ax, AXUIElementIsAttributeSettable(ax, kAXValueAttribute as CFString, &settable) == .success,
               settable.boolValue, AXUIElementSetAttributeValue(ax, kAXValueAttribute as CFString, text as CFString) == .success {
                settle(); return "set \(e.role) \"\(e.label)\" to \"\(text.cut(60))\""
            }
            if session(project)["platform"].s == "ios-sim" { return try typeInSimulator(project, text, e) }
            try click(project, CGPoint(x: e.frame.midX, y: e.frame.midY))
            usleep(300_000)
        }
        if session(project)["platform"].s == "ios-sim" { return try typeInSimulator(project, text, nil) }
        try write(project, text)
        settle()
        return "typed \(text.count) characters"
    }

    /// Puts the text in the place of what a field of a Mac app holds, as typing would. A value that is set from outside shows in the field, but
    /// SwiftUI does not hear of it: the app saved an empty name, and the reviewer saw one in the field.
    private static func fill(_ ax: AXUIElement, _ text: String) -> Bool {
        let before = str(ax, kAXValueAttribute)
        guard ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"].contains(str(ax, kAXRoleAttribute)),
              AXUIElementSetAttributeValue(ax, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else { return false }
        Thread.sleep(forTimeInterval: 0.2)
        var all = CFRange(location: 0, length: before.utf16.count)
        guard let range = AXValueCreate(.cfRange, &all), AXUIElementSetAttributeValue(ax, kAXSelectedTextRangeAttribute as CFString, range) == .success,
              AXUIElementSetAttributeValue(ax, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        Thread.sleep(forTimeInterval: 0.2)
        return before == text || str(ax, kAXValueAttribute) != before
    }

    /// Whether a field that looks the same after typing did not get the text. Return can send it off and empty the field again.
    static func missed(_ text: String, role: String, before: String, after: String) -> Bool {
        !text.isEmpty && !text.contains(where: \.isNewline) && ["AXTextField", "AXTextArea"].contains(role) && before == after
    }

    /// Type with the keys that carry the text, or paste what has none. A field that stays as it was is an error, not a success.
    private static func typeInSimulator(_ project: String, _ text: String, _ field: El?) throws -> String {
        let ax = field?.ax, before = ax.map { str($0, kAXValueAttribute) }
        try front(project)
        if let field, let ax {
            for _ in 0..<2 where (attr(ax, kAXFocusedAttribute) as? Bool) != true {              // a field in a sheet that still moves misses a click
                try click(project, CGPoint(x: field.frame.midX, y: field.frame.midY))
                for _ in 0..<5 where (attr(ax, kAXFocusedAttribute) as? Bool) != true { Thread.sleep(forTimeInterval: 0.2) }
            }
        }
        if let keys = SimulatorWindow.strokes(text) {
            for k in keys { post(k.code, flags: k.shift ? .maskShift : [], held: true) }
        } else {
            let r = Sh.run(["xcrun", "simctl", "pbcopy", session(project)["udid"].s], input: text, timeout: 30)
            guard r.ok else { throw StudioError.value("this text has characters without a key, and pasting it failed: \(r.text.trimmed.cut(200))") }
            post(9, flags: .maskCommand, held: true)                                                       // cmd+v, from the simulator's own clipboard
        }
        settle()
        if let field, let ax, let before, missed(text, role: field.role, before: before, after: str(ax, kAXValueAttribute)) {
            throw StudioError.value("the text did not reach \(field.role) \"\(firstNonEmpty(field.label, before))\": tap it, look with ui_view, then type again")
        }
        return "typed \(text.count) characters"
    }

    /// Press a named key (return, tab, escape, delete, arrows…), optionally with cmd/shift/option/ctrl, e.g. "cmd+s".
    public static func key(_ project: String, _ combo: String) throws -> String {
        let c = parts(combo), home = session(project)["platform"].s == "ios-sim" && ((c.name == "home" && c.held.isEmpty) || (c.name == "h" && Set(c.held) == ["cmd", "shift"]))
        let k = try chord(home ? "cmd+shift+h" : combo)                               // as the Simulator's own menu has it
        try ready(project)
        if let d = driver(project) {
            if home {
                try d.home()
                return "on the Home Screen"
            }
            let more = try d.key(c.name, held: c.held)
            return "pressed \(combo)" + more
        }
        try press(project, k)
        settle()
        return "pressed \(combo)"
    }

    /// "Command+Shift+z" is the key "z" with "cmd" and "shift" held.
    static func parts(_ combo: String) -> (name: String, held: [String]) {
        let short = ["cmd": "cmd", "command": "cmd", "shift": "shift", "opt": "opt", "option": "opt", "alt": "opt", "ctrl": "ctrl", "control": "ctrl"]
        let all = combo.lowercased().split(separator: "+").map(String.init)
        return (all.last { short[$0] == nil } ?? "", all.compactMap { short[$0] })
    }

    /// The key a combination names. A character that needs a modifier but has no key of its own is refused: its code would be that of "a".
    static func chord(_ combo: String) throws -> (code: CGKeyCode, text: String?, flags: CGEventFlags) {
        let (name, held) = parts(combo), all: [String: CGEventFlags] = ["cmd": .maskCommand, "shift": .maskShift, "opt": .maskAlternate, "ctrl": .maskControl]
        let flags = held.reduce(into: CGEventFlags()) { $0.formUnion(all[$1] ?? []) }
        if let code = keys[name] { return (code, nil, flags) }
        if flags.isEmpty, name.count == 1 { return (letterCode[name] ?? 0, name, []) }             // typed as text, whatever the key
        guard let code = letterCode[name] else { throw StudioError.value("unknown key '\(name)'") }
        return (code, nil, flags)
    }
    static let letterCode: [String: CGKeyCode] = {
        let ks = "asdfhgzxcv.bqweryt123465=97-80]ou[ip.lj'k;\\,/nm."
        var m: [String: CGKeyCode] = [".": 47, "`": 50]                                            // a "." in the row above has no key
        for (i, c) in ks.enumerated() where m[String(c)] == nil && c != "." { m[String(c)] = CGKeyCode(i) }
        return m
    }()

    /// Scroll over an element (or the app's centre): dy > 0 scrolls content up (reveals what is below).
    public static func scroll(_ project: String, dy: Int, id: Int?, label: String) throws -> String {
        try ready(project)
        if let d = driver(project) { return try d.scroll(dy, id != nil || !label.isEmpty ? { try pick(project, $0.els, hidden: $0.hidden, id, label) } : nil) }
        activate(project)
        let els = elements(project, cap: 50)
        let pt: CGPoint
        if id != nil || !label.isEmpty { let e = try target(project, id, label); pt = CGPoint(x: e.frame.midX, y: e.frame.midY) }
        else if let m = middle(project) { pt = m }
        else if let e = els.first { pt = CGPoint(x: e.frame.midX, y: e.frame.midY) } else { throw StudioError.value("nothing on screen") }
        try wheel(project, dy, at: pt)
        settle()
        return scrolled(dy)
    }

    /// The reply of both scroll tools: the distance the wheel events actually covered (dy > 0 reveals content below), not dy.
    static func scrolled(_ dy: Int) -> String {
        let s = scrollSteps(dy), distance = s.count * (s.wheel < 0 ? 40 : -40)
        return "scrolled \(distance)" + (dy > 10_000 || dy < -10_000 ? " (at most 10000 points per call)" : "")
    }

    /// 40-point wheel events for a scroll of `dy` points, capped at ±10 000 points (250 events, ~5 s): a huge or Int.min
    /// dy must neither trap in abs() nor keep posting real scroll events long after the run ends.
    static func scrollSteps(_ dy: Int) -> (count: Int, wheel: Int32) {
        let d = min(max(dy, -10_000), 10_000)
        return (max(1, abs(d) / 40), d > 0 ? -40 : 40)
    }

    /// Typing posts two key events and waits 30 ms per character: text over 1 000 characters (~30 s) is refused before any key
    /// is sent, so a huge text cannot keep typing into the app or the owner's desktop long after the run ends.
    static let maxTyped = 1_000
    static func checkTyped(_ text: String) throws {
        if text.count > maxTyped { throw StudioError.value("text is \(text.count) characters; type at most \(maxTyped) characters at a time") }
    }

    static func settle() { Thread.sleep(forTimeInterval: 0.6) }
}
