// Live capture inspection: a minimal, opt-in HTTP route on 127.0.0.1 inside the process that shows the session (the Mac app),
// so a developer or a script can query the same capture the Diagnostics window shows while it is still recording.
// Off by default. On when the app starts with STUDIO_CAPTURE_LIVE=<port> (0 = any free port) or `capture.live_port` > 0.
// The port and a random bearer token are written to captures/live.json (0600); every request needs `Authorization: Bearer <token>`.
//   POST /capture/fixture/begin?hold=1   start a fresh build-log fixture run (hold: stop A's second attempt in the tool body)
//   GET  /capture/state                  the fixture run's state + every capture recording now (work items too)
//   GET  /capture/why?event=N[&key=K]    why event N happened, from the live session (K: work-<id>/step-<step>; default the fixture)
//   GET  /capture/cost?event=N[&key=K]   its cost
//   POST /capture/release                open the fixture's gates
//   POST /capture/finish                 finalize, save, and return the artifact path and selected event ids
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainHTTP
import Foundation

public enum CaptureLive {
    public static func infoPath() -> String { Files.join(Captures.dir(), "live.json") }

    /// The requested port when the route is on, nil when off.
    public static func requestedPort() -> UInt16? {
        if let e = ProcessInfo.processInfo.environment["STUDIO_CAPTURE_LIVE"], let p = UInt16(e) { return p }
        let p = Config.get("capture.live_port").int
        return p > 0 && p < 65536 ? UInt16(p) : nil
    }

    /// Starts the route on 127.0.0.1 and writes captures/live.json. Returns the listener and its port.
    public static func start(port: UInt16, lab: CaptureLab = .shared) throws -> (listener: HTTPListener, port: UInt16, token: String) {
        let token = randomHex(16)
        let listener = try HTTPServer.listen(port: port, queue: DispatchQueue(label: "studio.capture-live", attributes: .concurrent)) { handle($0, token: token, lab: lab) }
        let bound = listener.port ?? port
        try Files.mkdir(Captures.dir())
        try Files.write(infoPath(), JSON.object(["port": J(Int(bound)), "token": J(token), "pid": J(Int(getpid()))]).dump())
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: infoPath())
        return (listener, bound, token)
    }

    public static func handle(_ r: HTTPRequest, token: String, lab: CaptureLab = .shared) -> HTTPResponse {
        let auth = r.headers.first { $0.key.lowercased() == "authorization" }?.value
        guard auth == "Bearer \(token)" else { return .json(["error": "unauthorized"], 401) }
        let event = Int(r.query["event"] ?? "")
        do {
            switch (r.method, r.path) {
            case ("POST", "/capture/fixture/begin"): return .json(try lab.begin(hold: r.query["hold"] == "1"))
            case ("GET", "/capture/state"): return .json(["fixture": lab.state(), "active": .array(Captures.active())])
            case ("GET", "/capture/why"), ("GET", "/capture/cost"):
                guard let event else { return .json(["error": "event=N is required"], 400) }
                let answer: JSON?
                if let key = r.query["key"] { answer = Captures.session(key).map { CaptureInspect.explain($0.snapshot(), event) } }
                else { answer = lab.explain(event) }
                guard let a = answer else { return .json(["error": "no capture is recording under that key"], 404) }
                return .json(r.path.hasSuffix("cost") ? a["cost"].merging(["subject": a["subject"]]) : a)
            case ("POST", "/capture/release"): lab.release(); return .json(["released": true])
            case ("POST", "/capture/finish"): return .json(try lab.finish())
            default: return .json(["error": "unknown route \(r.method) \(r.path)"], 404)
            }
        } catch { return .json(["error": J("\(error)")], 409) }
    }
}
