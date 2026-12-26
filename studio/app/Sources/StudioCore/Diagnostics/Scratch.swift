// A throwaway studio to try things in (`studio scratch`): its own home, database and app folder, so that a trial never touches the owner's work.
// With an app it starts from a copy of the studio's data and a clone of that app, without one from a sample app that has every kind of control.
@_spi(Internal) import SwilChainCore
import Foundation

enum Scratch {
    static let mark = "scratch.json", sample = "trial"
    static func dir() -> String { Files.join(Config.gsHome(), "scratch") }

    /// Runs the studio's own command line in another home. Replaced by tests.
    nonisolated(unsafe) static var studio: (_ home: String, _ args: [String]) -> ShResult = { home, args in
        var env = ProcessInfo.processInfo.environment
        env["GAME_STUDIO_HOME"] = home
        return Sh.run([Diag.cli()] + args, env: env, timeout: 600)
    }

    static func command(_ a: CLI.Args, _ o: inout CLI.Out) throws {
        switch a.pos.first ?? "list" {
        case "new": o.set(true, "scratch studio ready", try new(a.pos.count > 1 ? Projects.slug(of: a.pos[1]) : nil, name: a["name"], simulator: a["simulator"]))
        case "remove":
            guard a.pos.count > 1 else { throw StudioError.value("say which one: studio scratch remove NAME") }
            o.set(true, try remove(a.pos[1]))
        case "list":
            let all = list()
            o.set(true, all.isEmpty ? "no scratch studios" : "\(all.count) scratch studio\(all.count == 1 ? "" : "s") in \(dir())", all.map {
                "\($0["name"].s)  \($0["app"].s)  since \(CLI.when($0["at"]))\($0["simulator"].s.isEmpty ? "" : "  simulator \($0["simulator"].s)")"
            })
        case "settle": o.set(true, try settle())                    // the second half of `new`, run in the new home
        case "end": o.set(true, try end())                          // the first half of `remove`, run in the home that goes
        default: throw StudioError.value("scratch takes new, list or remove")
        }
    }

    static func new(_ app: String?, name: String? = nil, simulator: String? = nil) throws -> [String] {
        guard !Files.exists(Files.join(Config.gsHome(), mark)) else { throw StudioError.value("this is a scratch studio already") }
        if let app, try DB.project(app) == nil { throw StudioError.value("unknown app \(app)") }
        let name = Projects.slugify(name ?? "\(app ?? sample)-\(fmtTime(now(), "MMdd-HHmmss"))"), home = Files.join(dir(), name)
        guard !Files.exists(home) else { throw StudioError.value("there is a scratch studio \(name) already") }
        try Files.mkdir(Files.join(home, "studio"))
        var meta: JSON = ["name": J(name), "app": J(app ?? sample), "copy": .bool(app != nil), "at": .double(now())]
        do {
            if let simulator { meta["simulator"] = J(try TrialSimulator.create(name, simulator)) }
            try Files.write(Files.join(home, mark), meta.dump(indent: 1))
            if app != nil {
                try DB.x("VACUUM INTO ?", Files.join(home, "studio", "studio.db"))
                // The settings without keys, tokens and passwords: a scratch studio talks to nobody.
                if let c = JSON.parse(Files.read(Files.join(Config.home(), "config.json"))) { try Files.write(Files.join(home, "studio", "config.json"), Diag.clean(c).dump(indent: 1)) }
            }
            let r = studio(home, ["scratch", "settle"])
            guard r.ok else { throw StudioError.value("the scratch studio could not be set up: \(CLI.reason(r.text).cut(400))") }
            return [r.out.lines.first.map { String($0.dropFirst(4)) } ?? "", "use it:    export GAME_STUDIO_HOME='\(home)'",
                    "try:       studio call app_ui '{\"app\": \"\(meta["app"].s)\", \"action\": \"launch\", \"platform\": \"ios-sim\"}' --save \(home)/pictures",
                    meta["simulator"].s.isEmpty ? "simulator: the studio's usual one, which agents may be using; --simulator iphone|ipad makes one for this studio alone"
                                               : "simulator: \(TrialSimulator.prefix)\(name) (\(meta["simulator"].s)), used by this studio alone",
                    "work:      everything is paused and every model simulated; studio resume --all, then studio run --drain",
                    "remove it: studio scratch remove \(name)   (without GAME_STUDIO_HOME)"]
        } catch {
            if !meta["simulator"].s.isEmpty { try? TrialSimulator.delete(meta["simulator"].s) }
            try? FileManager.default.removeItem(atPath: home)
            throw error
        }
    }

    static func list() -> [JSON] { Files.ls(dir()).sorted().compactMap { JSON.parse(Files.read(Files.join(dir(), $0, mark))) } }

    static func remove(_ name: String) throws -> String {
        guard let meta = list().first(where: { $0["name"].s == name }) else { throw StudioError.value("no scratch studio \(name); studio scratch list shows them") }
        let home = Files.join(dir(), name)
        if !meta["simulator"].s.isEmpty {
            _ = studio(home, ["scratch", "end"])                    // a driver that still runs would make its folder again
            try TrialSimulator.delete(meta["simulator"].s)
        }
        try FileManager.default.removeItem(atPath: home)
        return "scratch studio \(name) removed" + (meta["simulator"].s.isEmpty ? "" : ", with its simulator")
    }

    /// Ends the driver of this scratch studio's simulator, whose record is in this home.
    static func end() throws -> String {
        guard let meta = JSON.parse(Files.read(Files.join(Config.gsHome(), mark))) else { throw StudioError.value("this is not a scratch studio") }
        SimulatorDriver.stop(meta["simulator"].s)
        return "nothing of this scratch studio runs"
    }

    /// Makes this home, which `new` has just filled, safe to play with. Refuses any home without the mark.
    static func settle() throws -> String {
        let home = Config.gsHome()
        guard let meta = JSON.parse(Files.read(Files.join(home, mark))) else { throw StudioError.value("this is not a scratch studio") }
        try Replay.simulate(home)
        try Config.set("proof.device", false)                   // what is made here never goes onto the owner's iPhone or iPad
        try Config.set("proof.device_tests", false)
        if !meta["simulator"].s.isEmpty { try Config.set("apple.simulator", meta["simulator"]) }
        let app = meta["app"].s
        var what = "a sample app “\(app)” with every kind of control"
        if meta["copy"].truthy {
            guard let p = try DB.project(app) else { throw StudioError.value("app \(app) is not in the copy") }
            let (clone, note) = try Replay.clone(p, into: home)
            try DB.tx {
                // The other apps stay in the lists, but their folders are not the owner's any more.
                for q in try DB.q("SELECT slug FROM projects WHERE slug<>?", app) {
                    let away = Files.join(home, "apps", q["slug"].s)
                    try DB.x("UPDATE projects SET state=CASE state WHEN 'active' THEN 'paused' ELSE state END, repo=?, workdir=? WHERE slug=?", away, away, q["slug"].s)
                }
                try DB.x("UPDATE projects SET repo=?, workdir=? WHERE slug=?", clone, clone, app)
                try DB.x("UPDATE work SET state='paused' WHERE state IN ('running','queued','waiting_quota')")
                try DB.x("UPDATE approvals SET state='expired' WHERE state='pending'")
                try DB.x("DELETE FROM leases")
                try DB.x("DELETE FROM kv WHERE key IN ('throttle','quota_room','quota_factor','approval_hmac_key','popup_seen','keychain') OR key=? OR key LIKE 'device_attempt:%'", Remote.key)
            }
            what = "a copy of the studio's data; " + note
        } else {
            let p = try Projects.new(sample, platforms: ["ios", "ipados"], parent: Files.join(home, "apps"))
            try Files.write(Files.join(p["workdir"].s, "App", "ContentView.swift"), playground)
            try Git.check(p["workdir"].s, "-c", "user.name=studio", "-c", "user.email=studio@localhost", "commit", "-q", "-am", "feat: one of each control")
        }
        try Replay.freshQuota()
        try Projects.pauseAll()
        return what
    }

    /// One of each control that an agent has to use, and a line that says what happened. Tests/Live has steps through it.
    static let playground = #"""
    import SwiftUI
    import UserNotifications

    struct ContentView: View {
        @State private var name = ""
        @State private var hour = 7
        @State private var volume = 0.5
        @State private var snooze = false
        @State private var sheet = false
        @State private var alert = false
        @State private var spins = false
        @State private var note = "nothing yet"
        @FocusState private var typing: Bool

        var body: some View {
            NavigationStack {
                Form {
                    Section("Result") { Text(note).accessibilityIdentifier("result") }
                    TextField("Name", text: $name).focused($typing).onSubmit { note = "sent \(name)"; typing = false }
                    Toggle("Snooze", isOn: $snooze)
                    Slider(value: $volume) { Text("Volume") }
                    Text("Volume is \(Int((volume * 100).rounded()))")
                    Picker("Hour", selection: $hour) { ForEach(0..<24) { Text("\($0) h").tag($0) } }.wheel().frame(height: 110)
                    Text("Hour is \(hour)")
                    Button("Open sheet") { sheet = true }
                    Button("Ask me") { alert = true }
                    Button("Allow notifications") {
                        Task { note = "notifications \((try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) ?? false)" }
                    }
                    Button("Endless") { withAnimation(.linear(duration: 1).repeatForever(autoreverses: true)) { spins.toggle() } }
                    if spins { Circle().frame(width: 40, height: 40).scaleEffect(spins ? 1 : 0.2) }
                    Menu { Button("Bell") { note = "bell" }; Button("Voice") { note = "voice" } } label: { HStack { Text("Sound"); Spacer(); Text("Built-in tone") } }
                        .accessibilityLabel("Sound").accessibilityValue("Built-in tone")
                    Picker("Tone", selection: $hour) { Text("Low").tag(1); Text("Seven").tag(7) }.pickerStyle(.menu)
                    ForEach(1..<30) { n in Button("Row \(n)") { note = "row \(n)" } }
                }
                .navigationTitle("Trial")
                .toolbar { Button { note = "plus" } label: { Image(systemName: "plus") }.accessibilityLabel("Add") }
                .sheet(isPresented: $sheet) { VStack { Text("The sheet"); Button("Close") { sheet = false; note = "closed" } }.presentationDetents([.medium]) }
                .alert("Sure?", isPresented: $alert) { Button("Yes") { note = "yes" }; Button("No", role: .cancel) { note = "no" } }
            }
        }
    }

    extension View {
        /// The Mac has no wheel, and the app's tests run there, too.
        @ViewBuilder func wheel() -> some View {
            #if os(macOS)
            self
            #else
            pickerStyle(.wheel)
            #endif
        }
    }
    """#
}
