// A simulator that belongs to one scratch studio: a trial neither meets the app that an agent is testing nor changes the owner's simulators.
@_spi(Internal) import SwilChainCore
import Foundation

enum TrialSimulator {
    static let prefix = "Studio Trial "
    static func isOne(_ name: String) -> Bool { name.hasPrefix(prefix) }
    /// Replaced by tests.
    nonisolated(unsafe) static var ctl: ([String]) -> ShResult = { Sh.run(["xcrun", "simctl"] + $0, timeout: 180) }

    /// A new one, of the model and system that the studio would pick by itself. It starts when an app is launched on it. Returns its UDID.
    static func create(_ name: String, _ kind: String) throws -> String {
        guard ["iphone", "ipad"].contains(kind) else { throw StudioError.value("--simulator takes iphone or ipad") }
        let ready = Simulator.readiness()
        guard let like = Apple.preferredSimulator(ready["devices"].arr, kind == "ipad" ? "ipad" : "")?["udid"].s else {
            throw StudioError.value(ready["state"].s == "ready" ? "no \(kind) simulator to take the model from; add one in Xcode > Window > Devices and Simulators" : ready["detail"].s)
        }
        let all = JSON.parse(ctl(["list", "devices", "-j"]).out)?["devices"].obj ?? [:]
        guard let (runtime, list) = all.first(where: { $0.value.arr.contains { $0["udid"].s == like } }),
              let type = list.arr.first(where: { $0["udid"].s == like })?["deviceTypeIdentifier"].str else { throw StudioError.value("the simulator service does not say what model \(like) is") }
        let r = ctl(["create", prefix + name, type, runtime]), udid = r.out.trimmed
        guard r.ok, !udid.isEmpty else { throw StudioError.value("creating a simulator failed: \(r.text.trimmed.cut(300))") }
        return udid
    }

    /// Ends and deletes the simulator with this UDID, if it is a trial's. Any other one is left alone.
    static func delete(_ udid: String) throws {
        let r = ctl(["list", "devices", "-j"])
        guard r.ok, let list = JSON.parse(r.out), case .object = list["devices"] else { throw StudioError.value("the simulator service does not answer: \(r.text.trimmed.cut(200)); try again") }
        let all = list["devices"].obj.values.flatMap(\.arr)
        guard let d = all.first(where: { $0["udid"].s == udid }) else { return }
        guard isOne(d["name"].s) else { throw StudioError.value("\(d["name"].s) is not a trial simulator; it stays") }
        _ = ctl(["shutdown", udid])
        let gone = ctl(["delete", udid])
        guard gone.ok else { throw StudioError.value("the simulator \(d["name"].s) could not be deleted: \(gone.text.trimmed.cut(300))") }
    }
}
