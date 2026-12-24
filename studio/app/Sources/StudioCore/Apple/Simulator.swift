// Narrow, deterministic adapter for the iOS Simulator.  It deliberately exposes
// readiness and booting only: agent-facing tools must not receive arbitrary
// `simctl` command execution.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Simulator {
    typealias Runner = ([String], Double) -> ShResult

    /// Test seam. Production calls remain restricted by `isAllowed(_:)` below.
    static let systemRunner: Runner = { args, timeout in Sh.run(args, timeout: timeout) }
    static var runner: Runner = systemRunner

    /// Installs the newest iOS runtime (Apple: "Downloading and installing additional Xcode components"). About 9 GB, so only the owner runs it.
    static let download = "xcodebuild -downloadPlatform iOS"

    private enum Command {
        case list
        case boot(String)
        case bootStatus(String)

        var args: [String] {
            switch self {
            case .list: return ["xcrun", "simctl", "list", "devices", "available", "-j"]
            case .boot(let udid): return ["xcrun", "simctl", "boot", udid]
            case .bootStatus(let udid): return ["xcrun", "simctl", "bootstatus", udid, "-b"]
            }
        }

        var timeout: Double {
            switch self {
            case .list: return 60
            case .boot, .bootStatus: return 180
            }
        }
    }

    /// Simulator state for callers to display or use as a workflow precondition.
    /// `unavailable` means the command worked but there is no usable iOS runtime/device;
    /// `blocked` means the host's simulator service needs attention.
    public static func readiness() -> JSON {
        let r = run(.list)
        guard r.ok else { return failure("listing available iOS Simulators", r) }
        guard let data = parse(r.text) else {
            return ["state": "blocked", "reason": "invalid-simctl-output",
                    "detail": "Simulator returned unreadable device data. Open Xcode or Simulator once, then try again.", "devices": []]
        }
        let devices = data["devices"].obj.flatMap { runtime, values -> [JSON] in
            let name = runtime.split(separator: ".").last.map(String.init) ?? runtime
            guard name.hasPrefix("iOS") else { return [] }
            return values.arr.compactMap { d in
                guard d["isAvailable"].isNull || d["isAvailable"].truthy, !d["udid"].s.isEmpty else { return nil }
                return ["name": d["name"], "udid": d["udid"], "runtime": J(name), "state": d["state"]]
            }
        }.sorted { a, b in
            let order = (a["runtime"].s as NSString).compare(b["runtime"].s, options: .numeric)      // the newest first: iOS-9-3 < iOS-26-0 < iOS-27-10
            return order == .orderedSame ? a["name"].s < b["name"].s : order == .orderedDescending
        }
        guard !devices.isEmpty else {
            return ["state": "unavailable", "reason": "no-ios-runtime",
                    "detail": J("No available iOS Simulator runtime or device is installed. Run `\(download)` in Terminal (about 9 GB), or add one in "
                              + "Xcode > Settings > Components."), "devices": []]
        }
        return ["state": "ready", "reason": "ready", "detail": "\(devices.count) available iOS Simulator device\(devices.count == 1 ? "" : "s").",
                "devices": .array(devices)]
    }

    /// Which Simulator an app is checked on when neither the caller nor `apple.simulator` names one: an app for the iPad alone does not belong
    /// on an iPhone, which is what any other app gets ("").
    static func wanted(_ p: JSON, _ named: String = "") -> String {
        let systems = p["platforms"].strings
        guard named.trimmed.isEmpty, ["", "auto", "off"].contains(Config.get("apple.simulator").s), systems.contains("ipados"), !systems.contains("ios") else { return named }
        return "ipad"
    }

    /// Boot one previously discovered Simulator and wait until it is ready. This is
    /// intentionally not a generic simctl wrapper; UDIDs are validated and only the
    /// `boot` and `bootstatus -b` commands are ever issued.
    public static func boot(_ udid: String) -> JSON {
        guard validUDID(udid) else {
            return ["state": "blocked", "reason": "invalid-device", "detail": "Simulator device identifier is invalid.", "devices": []]
        }
        let started = run(.boot(udid))
        if !started.ok && !alreadyBooted(started.text) { return failure("booting Simulator", started, udid: udid) }
        let ready = run(.bootStatus(udid))
        guard ready.ok else { return failure("waiting for Simulator to boot", ready, udid: udid) }
        return ["state": "ready", "reason": "ready", "detail": "Simulator is booted and ready.", "udid": J(udid)]
    }

    /// Defense in depth for the test seam and future callers. There is no public
    /// raw-command API: these are the only command forms this adapter can execute.
    static func isAllowed(_ args: [String]) -> Bool {
        guard args.count >= 3, args[0] == "xcrun", args[1] == "simctl" else { return false }
        let rest = Array(args.dropFirst(2))
        if rest == ["list", "devices", "available", "-j"] { return true }
        if rest.count == 2, rest[0] == "boot" { return validUDID(rest[1]) }
        return rest.count == 3 && rest[0] == "bootstatus" && validUDID(rest[1]) && rest[2] == "-b"
    }

    private static func run(_ command: Command) -> ShResult {
        let args = command.args
        guard isAllowed(args) else { return ShResult(code: 126, out: "", err: "refused simulator command") }
        return runner(args, command.timeout)
    }

    private static func validUDID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        return value.unicodeScalars.allSatisfy {
            switch $0.value {
            case 45, 48...57, 65...70, 97...102: return true
            default: return false
            }
        }
    }

    private static func parse(_ text: String) -> JSON? {
        if let j = JSON.parse(text) { return j }
        guard let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}"), first <= last else { return nil }
        return JSON.parse(String(text[first...last]))
    }

    private static func alreadyBooted(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("already booted") || lower.contains("current state: booted")
    }

    private static func serviceUnavailable(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["coresimulatorservice", "simdiskimaged", "connection refused", "connection became invalid", "unable to locate device set",
                "cannot talk to the service", "launchd job is not registered", "service is not available"].contains { lower.contains($0) }
    }

    private static func failure(_ operation: String, _ r: ShResult, udid: String = "") -> JSON {
        let output = r.text.trimmed.tail(400)
        let service = serviceUnavailable(r.text)
        let detail: String
        if service {
            detail = "CoreSimulator service is unavailable. Quit and reopen Xcode or Simulator, then try again."
        } else if r.code == 127 {
            detail = "Xcode's simctl tool is unavailable. Install or select a full Xcode installation, then try again."
        } else {
            detail = "Simulator \(operation) failed" + (output.isEmpty ? "." : ": " + output)
        }
        var out: JSON = ["state": "blocked", "reason": J(service ? "core-simulator-unavailable" : "simctl-failed"), "detail": J(detail), "devices": []]
        if !udid.isEmpty { out["udid"] = J(udid) }
        return out
    }
}
