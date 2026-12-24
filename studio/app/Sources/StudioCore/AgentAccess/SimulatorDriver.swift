// Operates an app in the simulator from inside it. Apple's test tool runs a small UI test of the studio's own (SimulatorDriverProject), which
// takes its steps from a folder of the Mac: a process in the simulator reads the same disk. So it needs no window, no permission and not the
// owner's mouse, it can answer the questions of the system too, and it works while the Mac is locked. Where it does not start, UIDrive uses
// the window of the simulator.
@_spi(Internal) import SwilChainCore
import Foundation

struct SimulatorDriver {
    let udid: String, bundle: String

    /// What a person sees, in reading order. `hidden` is what they would have to scroll to: outside the screen, or under the keyboard.
    struct Screen { var els: [UIDrive.El] = [], hidden: [UIDrive.El] = [], size = CGSize.zero, keyboard = CGRect.null, note = "" }

    // ------------------------------------------------------------------ the running test
    static var home: String { Files.join(Config.home(), "simulator-driver") }
    private static func record(_ udid: String) -> String { Files.join(home, "run-\(udid).json") }
    /// {pid, pid_started, dir, tests} of the test that runs in this simulator, else nil.
    private static func running(_ udid: String) -> JSON? {
        guard let r = JSON.parse(Files.read(record(udid)) ?? ""), StoredProcess.running(r) != nil else { return nil }
        return r
    }

    private static func lock(_ name: String) throws -> Int32 {
        try Files.mkdir(home)
        let fd = open(Files.join(home, name + ".lock"), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StudioError.value("cannot write in \(home)") }
        return fd
    }

    private static func wait(_ fd: Int32, _ how: Int32) throws {
        while flock(fd, how) != 0 { guard errno == EINTR else { throw StudioError.value("cannot lock a file in \(home)") } }
    }

    /// One process at a time: the studio's window, its scheduler and the tools of each agent are processes of their own.
    private static func alone<T>(_ udid: String, _ body: () throws -> T) throws -> T {
        let fd = try lock("run-\(udid)")
        defer { close(fd) }
        try wait(fd, LOCK_EX)
        return try body()
    }

    /// Held while the tests of an app run in a simulator: no driver starts there. Several may be held at once, also by other processes.
    final class Hold {
        private var fd: Int32
        init(_ udid: String) throws { fd = try lock("tests-\(udid)"); try wait(fd, LOCK_SH) }
        func release() { if fd >= 0 { close(fd); fd = -1 } }
        deinit { release() }
    }

    static let busy = "the tests of an app run in this simulator, and would lose the screen; try again when they have ended"
    /// Whether no tests run in this simulator. Waits for their end, but not for ever.
    static func free(_ udid: String, wait seconds: Double = 120) -> Bool {
        guard let fd = try? lock("tests-\(udid)") else { return true }
        defer { close(fd) }
        let end = now() + seconds
        while flock(fd, LOCK_EX | LOCK_NB) != 0 { guard now() < end else { return false }; usleep(200_000) }
        return true
    }

    /// The test, built once for each Xcode. It is built beside its place and then moved there, so a build that was stopped is never used.
    private static func built(_ udid: String) throws -> String {
        let id = SimulatorDriverProject.id(xcode: try Apple.toolchain()["xcode_build"].s), place = Files.join(home, id)
        func run(_ dir: String) -> String? { Files.ls(dir).first { $0.hasSuffix(".xctestrun") }.map { Files.join(dir, $0) } }
        if let ready = run(place) { return ready }
        let work = Files.join(home, "build-\(randomHex(6))")
        defer { try? FileManager.default.removeItem(atPath: work) }
        try SimulatorDriverProject.write(to: work)
        let b = Apple.sh(["xcodebuild", "build-for-testing", "-project", Files.join(work, "Driver.xcodeproj"), "-scheme", "Driver", "-destination", "platform=iOS Simulator,id=\(udid)",
                          "-derivedDataPath", Files.join(work, "dd")], timeout: 300)
        let products = Files.join(work, "dd", "Build", "Products")
        guard b.0 == 0, run(products) != nil else { throw StudioError.value("the simulator driver did not build: \(why(b.1))") }
        try? FileManager.default.moveItem(atPath: products, toPath: place)                                      // another simulator's may be there already
        for old in Files.ls(home) where old.count == id.count && old != id && now() - Files.mtime(Files.join(home, old)) > 86_400 { try? FileManager.default.removeItem(atPath: Files.join(home, old)) }
        guard let ready = run(place) else { throw StudioError.value("the simulator driver could not be stored in \(place)") }
        return ready
    }

    private static func why(_ log: String) -> String { firstNonEmpty(Apple.errorsOf(log, cap: 2).joined(separator: " | "), String(log.trimmed.suffix(300)), "no output") }

    /// Start the test unless it runs. It is ready about ten seconds later, and `ask` waits for it: meanwhile an app can be built.
    func start(wait: Double = 120) throws {
        guard Self.free(udid, wait: wait) else { throw StudioError.value(Self.busy) }
        _ = try Self.begin(self)
    }

    /// The running test, started if there is none; tests replace it.
    static var begin: (SimulatorDriver) throws -> JSON = { try $0.started() }

    /// At its first key press a new simulator asks whether to set up the Mac's keyboard. The question covers the app, and when it went away by
    /// itself, iOS left its own keyboard open over the lower half of the screen. It does not ask about a kind of keyboard that it has seen
    /// (the country code that a keyboard reports), so it has seen all.
    static func knowsKeyboards(_ udid: String) -> [String] {
        ["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.keyboard.preferences", "KeyboardHardwareKeyboardsSeen", "-array"] + (0...40).flatMap { ["-int", "\($0)"] }
    }

    private func started() throws -> JSON {
        try Self.alone(udid) {
            let tests = try Self.built(udid)
            if let r = Self.running(udid) {
                if r["tests"].s == tests { return r }
                Self.end(r)                                             // the studio was updated: that one is of the older version
            }
            let dir = Files.join(Self.home, "io-\(udid)-\(randomHex(4))"), log = Files.join(dir, "xcodebuild.log")
            for old in Files.ls(Self.home) where old.hasPrefix("io-\(udid)") { try? FileManager.default.removeItem(atPath: Files.join(Self.home, old)) }
            try Files.mkdir(dir)
            try Files.write(log, "")
            let p = Process()                                           // the shell stays until the test has ended, however it ends
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "/usr/bin/xcodebuild \"$@\"; " + SimulatorDisplay.readable(udid).map { $0.joined(separator: " ") }.joined(separator: "; "), "driver",
                           "test-without-building", "-xctestrun", tests, "-destination", "platform=iOS Simulator,id=\(udid)", "-resultBundlePath", Files.join(dir, "run.xcresult")]
            p.environment = environment().merging(["TEST_RUNNER_STUDIO_DRIVER_DIR": dir]) { $1 }
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle(forWritingAtPath: log)
            p.standardError = p.standardOutput
            guard Self.free(udid, wait: 0) else { throw StudioError.value(Self.busy) }                             // since `start` waited
            _ = Sh.run(Self.knowsKeyboards(udid), timeout: 30)
            try p.run()
            var r: JSON = ["dir": J(dir), "tests": J(tests)]
            StoredProcess.remember(p.processIdentifier, in: &r)
            try Files.write(Self.record(udid), r.dump())
            return r
        }
    }

    /// End the test, for example because the app's own tests need the simulator.
    static func stop(_ udid: String) {
        try? alone(udid) {                                          // also waits for one that is about to start
            if let r = running(udid) { end(r) }
            try? FileManager.default.removeItem(atPath: record(udid))
        }
    }

    private static func end(_ r: JSON, hung: Bool = false) {
        if !hung {
            _ = try? put(["do": "quit"], in: r["dir"].s)
            let end = now() + 10
            while StoredProcess.running(r) != nil, now() < end { usleep(100_000) }
        }
        guard let shell = StoredProcess.running(r) else { return }
        _ = Apple.sh(["pkill", "-P", "\(shell)"], timeout: 10)
        for _ in 0..<50 where StoredProcess.running(r) != nil { usleep(100_000) }
    }

    /// The path of the command without its ending. The test must not read half a command: it looks only for names that end in ".cmd".
    private static func put(_ command: JSON, in dir: String) throws -> String {
        guard dir.hasPrefix("/") else { throw StudioError.value("the record of the simulator driver names no folder") }          // else the command lands in the current one
        let name = Files.join(dir, randomHex(6))
        try Files.write(name + ".tmp", command.dump())
        try FileManager.default.moveItem(atPath: name + ".tmp", toPath: name + ".cmd")
        return name
    }

    /// How long a step may take, the start of the test included; tests shorten it.
    static var patience = 90.0
    /// The answer of the test in the simulator to one step; tests replace it.
    static var ask: (SimulatorDriver, JSON) throws -> JSON = { d, command in
        var r: JSON = [:]
        for _ in 0..<2 {                                               // it ends by itself after three idle minutes: perhaps just now
            guard free(d.udid) else { throw StudioError.value(busy) }
            r = try begin(d)
            let step = try put(command, in: r["dir"].s), end = now() + patience
            func answer() -> JSON? {
                guard let text = Files.read(step + ".out"), let a = JSON.parse(text) else { return nil }
                try? FileManager.default.removeItem(atPath: step + ".out")
                return a
            }
            while now() < end, StoredProcess.running(r) != nil {
                if let a = answer() { return a }
                usleep(20_000)
            }
            if let a = answer() { return a }
            let waiting = (try? FileManager.default.removeItem(atPath: step + ".cmd")) != nil                // nobody may do it later, when it has been sent again
            if StoredProcess.running(r) != nil { Self.end(r, hung: true); break }
            if !waiting, command["do"].s != "look" { throw StudioError.value("the simulator driver ended during this step, which may have been done: look with ui_view first") }
        }
        throw StudioError.value("the simulator driver did not answer: \(why(Files.read(Files.join(r["dir"].s, "xcodebuild.log")) ?? ""))")
    }

    private static let noField = "no field has the keyboard: tap one first, or name it by id or label"

    @discardableResult
    private func send(_ step: JSON) throws -> JSON {
        var command = step
        command["app"] = J(bundle)
        let r = try Self.ask(self, command), e = r["error"].s
        if e.contains("keyboard focus") { throw StudioError.value(Self.noField) }
        if !e.isEmpty { throw StudioError.value(e.cut(300)) }
        return r
    }

    // ------------------------------------------------------------------ what is on the screen
    /// The XCUIElement.ElementType values that say something here, under the names that the elements of a Mac have.
    private static let roles = [7: "AXAlert", 9: "AXButton", 10: "AXRadioButton", 12: "AXCheckBox", 14: "AXPopUpButton", 16: "AXMenuButton", 33: "AXSlider", 34: "AXPageIndicator", 35: "AXProgressIndicator", 36: "AXBusyIndicator", 37: "AXSegmentedControl", 39: "AXPickerWheel",
                                40: "AXSwitch", 41: "AXSwitch", 42: "AXLink", 43: "AXImage", 44: "AXIcon", 45: "AXSearchField", 48: "AXStaticText", 49: "AXTextField", 50: "AXSecureTextField",
                                51: "AXDateTimeArea", 52: "AXTextArea", 54: "AXMenuItem", 75: "AXCell", 79: "AXIncrementor", 80: "AXTab"]
    /// What only holds other parts: the app, a window, the keyboard, bars, lists, a picker, a menu. Anything else that has a label is a "Group".
    private static let holders: Set = [0, 2, 4, 19, 20, 21, 22, 23, 24, 25, 26, 32, 38, 46, 47, 53]
    private static let usable = UIDrive.actionable.union(["AXPickerWheel", "AXTab", "AXIcon"])

    func look() throws -> Screen { Self.screen(try send(["do": "look"])) }

    /// The keyboard with the row above and below it: the outermost part around it that does not fill the screen. nil while there is none.
    private static func keyboard(_ all: [JSON], _ whole: CGRect) -> (parts: Range<Int>, keys: CGRect, block: CGRect)? {
        guard let keys = all.firstIndex(where: { $0["t"].int == 19 }) else { return nil }
        var top = keys, depth = all[keys]["d"].int
        for i in stride(from: keys - 1, through: 0, by: -1) where all[i]["d"].int < depth {
            depth = all[i]["d"].int
            guard frame(all[i]).height < whole.height else { break }
            top = i
        }
        let end = all[(top + 1)...].firstIndex { $0["d"].int <= all[top]["d"].int } ?? all.count
        return (top..<end, frame(all[keys]).intersection(whole), frame(all[top]).intersection(whole))
    }

    private static func frame(_ e: JSON) -> CGRect { CGRect(x: e["f"][0].dbl, y: e["f"][1].dbl, width: e["f"][2].dbl, height: e["f"][3].dbl) }

    /// The text and the picture in a button say what its label says, and are left out. So are the keys of the keyboard, but not what an app
    /// or iOS shows above them.
    static func screen(_ r: JSON) -> Screen {
        var s = Screen(size: CGSize(width: r["w"].dbl, height: r["h"].dbl)), inside: Int?, button: (depth: Int, frame: CGRect)?, row: (depth: Int, at: Int)?, picker: (depth: Int, label: String)?
        if r["asked"].truthy { s.note = "a question of the system covers the app: answer it first" }
        else if !r["front"].truthy { s.note = "the app is in the background: this is what the screen shows instead" }
        let all = r["elements"].arr, whole = CGRect(origin: .zero, size: s.size), keyboard = keyboard(all, whole)
        s.keyboard = keyboard?.block ?? .null
        for (i, e) in all.enumerated() {
            let depth = e["d"].int, type = e["t"].int, role = roles[type] ?? (holders.contains(type) || e["l"].s.trimmed.isEmpty ? "" : "AXGroup"), value = e["v"].s
            if let d = inside, depth <= d { inside = nil }
            if let d = button?.depth, depth <= d { button = nil }
            if let d = row?.depth, depth <= d { row = nil }
            if let d = picker?.depth, depth <= d { picker = nil }
            let label = firstNonEmpty(e["l"].s.trimmed, e["p"].s, e["i"].s, type == 39 ? picker?.label ?? "" : "")
            if type == 38 { picker = (depth, label) }
            if role == "AXGroup", Rx("\\bscroll bar\\b", ci: true).test(label) { continue }                       // of a list: iOS gives it no type of its own
            let f = frame(e).intersection(whole), middle = CGPoint(x: f.midX, y: f.midY), ofKeyboard = keyboard?.parts.contains(i) ?? false
            let seen = !f.isNull && f.width >= 1 && f.height >= 1 && (ofKeyboard || !s.keyboard.contains(middle)), use = usable.contains(role)
            if ofKeyboard, !seen || !use || label.isEmpty || middle.y >= keyboard?.keys.minY ?? 0 { continue }
            if role == "AXButton" {                                                    // a menu is a named button around one without a name: VoiceOver reads one
                let own = frame(e)
                if label.isEmpty, let b = button?.frame, own.midX > b.minX + b.width / 4, own.midX < b.maxX - b.width / 4, own.width > b.width / 2 { continue }
                if !label.isEmpty, button == nil { button = (depth, own) }
            }
            if role == "AXSwitch", label.isEmpty, let row {                            // the switch at the end of a row: the middle of the row does nothing
                if seen { s.els[row.at].touch = middle }
                continue
            }
            guard use ? role != "AXCell" || !label.isEmpty : !role.isEmpty && inside == nil && !(label + value).isEmpty else { continue }
            if inside == nil, use, !label.isEmpty { inside = depth }
            let el = UIDrive.El(ax: nil, role: role, label: label, value: value, frame: seen ? f : frame(e))
            guard seen else { s.hidden.append(el); continue }
            s.els.append(el)
            if role == "AXSwitch" { row = (depth, s.els.count - 1) }
        }
        // iOS lists a toolbar now before and now after the rest: the numbers go by the place, or a tap would mean another element than the look
        func ordered(_ els: [UIDrive.El]) -> [UIDrive.El] {
            els.enumerated().sorted { a, b in
                let (f, g) = (a.element.frame, b.element.frame)
                return (Int(f.midY), Int(f.minX), a.offset) < (Int(g.midY), Int(g.minX), b.offset)
            }.map(\.element)
        }
        (s.els, s.hidden) = (ordered(s.els), ordered(s.hidden))
        return s
    }

    // ------------------------------------------------------------------ what a person would do
    typealias Pick = (Screen) throws -> UIDrive.El
    @discardableResult
    private func at(_ p: CGPoint, _ step: String, _ more: JSON = [:]) throws -> JSON {
        var c = more
        c["do"] = J(step); c["x"] = .double(p.x); c["y"] = .double(p.y)
        return try send(c)
    }

    func tap(_ pick: Pick) throws -> String {
        let e = try pick(try look())
        try at(e.spot, "tap")
        return "tapped \(e.role) \"\(e.label)\" at \(Int(e.spot.x)),\(Int(e.spot.y))"
    }

    func tap(x: Int, y: Int) throws -> String {
        let size = try look().size
        guard x >= 0, y >= 0, x < Int(size.width), y < Int(size.height) else {
            throw StudioError.value("\(x),\(y) is outside the simulated screen of \(Int(size.width)) x \(Int(size.height)) points; call ui_view and use a position that it lists")
        }
        try at(CGPoint(x: x, y: y), "tap")
        return "tapped at \(x),\(y)"
    }

    /// Type into a field. A picker wheel and a slider take the value that they shall show.
    func type(_ text: String, _ pick: Pick?) throws -> String {
        guard let pick else { try send(["do": "type", "text": J(text)]); return "typed \(text.count) characters" }
        let s = try look(), e = try pick(s)
        switch e.role {
        case "AXPickerWheel": try at(e.spot, "wheel", ["text": J(text)])
        case "AXSlider":
            guard let percent = Double(text.replacingOccurrences(of: "%", with: "").trimmed), (0...100).contains(percent) else { throw StudioError.value("a slider takes a number from 0 to 100") }
            if let now = try at(e.spot, "slide", ["to": .double(percent / 100)])["at"].optDbl.map({ $0 * 100 }), abs(now - percent) > 1.5 {
                return "moved \(e.role) \"\(e.label)\" towards \(text.cut(60)): it is at \(Int(now.rounded()))% now"
            }
        default:
            try at(e.spot, "tap")
            do { try send(["do": "type", "text": J(text)]) } catch StudioError.value(Self.noField) {      // on a busy Mac the first tap opens the keyboard, but the field does not get it
                try at(e.spot, "tap")
                try send(["do": "type", "text": J(text)])
            }
            func values(_ s: Screen) -> String { J((s.els + s.hidden).filter { $0.role == e.role && $0.label == e.label }.map(\.value)).dump() }        // the keyboard may have moved them
            if UIDrive.missed(text, role: e.role, before: values(s), after: values(try look())) {
                throw StudioError.value("the text did not reach \(e.role) \"\(firstNonEmpty(e.label, e.value))\": tap it, look with ui_view, then type again")
            }
            return "typed \(text.count) characters"
        }
        return "set \(e.role) \"\(e.label)\" to \(text.cut(60))"
    }

    /// Returns what an agent has to know beyond "pressed", mostly nothing.
    func key(_ name: String, held: [String]) throws -> String {
        let r = try send(held.isEmpty && name.count == 1 ? ["do": "type", "text": J(name)] : ["do": "key", "text": J(name), "held": J(held)])
        return r["left_over"].truthy ? "; iOS had left its keyboard open, so the app went to the Home Screen and back for a moment" : ""
    }

    func home() throws { try send(["do": "home"]) }

    /// Drag with a finger, at most half of the free screen at a time. dy > 0 shows what is below.
    func scroll(_ dy: Int, _ pick: Pick?) throws -> String {
        let want = CGFloat(max(-10_000, min(10_000, dy)))
        var left = want, from: UIDrive.El?
        while abs(left) >= 1 {
            let s = try look()
            if let pick, from == nil { from = try pick(s) }
            let d = Self.drag(left, from, s)
            guard d.start != d.end else { throw StudioError.value("nothing on screen") }
            let way = d.start - d.end
            // iOS takes the first 10 points for a tap. From 400 points a second on a list glides further, and a wheel on a busy Mac from less.
            try at(CGPoint(x: d.x, y: d.start), "drag", ["to": .double(d.end - (way > 0 ? 10 : -10)), "speed": .int(from?.role == "AXPickerWheel" ? 100 : 250)])
            left -= way
        }
        return "scrolled \(Int(want))" + (CGFloat(dy) == want ? "" : " (at most 10000 points per call)")
    }

    /// One drag of at most `left` points. It does not begin on a wheel or a slider, which would turn instead, unless that is what to scroll.
    static func drag(_ left: CGFloat, _ from: UIDrive.El?, _ s: Screen) -> (x: CGFloat, start: CGFloat, end: CGFloat) {
        let turns: Set = ["AXPickerWheel", "AXSlider"]
        let free = s.keyboard.isNull ? s.size.height : s.keyboard.minY, step = max(-free / 2, min(free / 2, left)), x = from?.frame.midX ?? s.size.width / 2
        if let w = from, w.role == "AXPickerWheel" {                                   // it follows the finger beyond its edge, and stops at a row after each drag
            let edge = min(8, w.frame.height / 4), top = max(w.frame.minY + edge, 0), end = min(w.frame.maxY - edge, s.size.height)
            let y = step > 0 ? min(end, max(w.frame.midY, step + 11)) : max(top, min(w.frame.midY, s.size.height + step - 11))
            return (x, y, y - (step > 0 ? max(0, min(step, y - 11)) : min(0, max(step, y - s.size.height + 11))))
        }
        let low = free * 0.2 + max(step, 0), high = free * 0.85 + min(step, 0), wish = min(max(from?.frame.midY ?? free / 2, low), high)
        let places = [wish] + stride(from: low, through: high, by: 10)
        func turning(_ x: CGFloat, _ y: CGFloat) -> Bool { s.els.contains { turns.contains($0.role) && $0.frame.insetBy(dx: -4, dy: -4).contains(CGPoint(x: x, y: y)) } }
        if let y = places.first(where: { !turning(x, $0) }) { return (x, y, y - step) }
        return (s.size.width - 6, wish, wish - step)                                      // beside it, at the edge of the list
    }
}
