// The appearance and text size of a simulator, changed for one look and then put back, so that no test runs with the reviewer's settings.
// The simulator's own are stored before the change: a look that is stopped midway (its process ends) is put right by the next look or test.
@_spi(Internal) import SwilChainCore
import Foundation

enum SimulatorDisplay {
    static let textSizes = ["normal": "large", "largest": "accessibility-extra-extra-extra-large"]
    static var sh: ([String]) -> (Int32, String) = { Apple.sh($0, timeout: 20) }                  // tests replace it
    private static func ui(_ udid: String, _ args: String...) -> (Int32, String) { sh(["xcrun", "simctl", "ui", udid] + args) }
    private static func key(_ udid: String) -> String { "simulator_display.\(udid)" }

    static func shown<T>(_ udid: String, appearance: String, textSize: String, wait: Double, _ look: () throws -> T) throws -> T {
        guard ["", "light", "dark"].contains(appearance) else { throw StudioError.value("appearance must be light or dark") }
        guard textSize.isEmpty || textSizes[textSize] != nil else { throw StudioError.value("text_size must be normal or largest") }
        try restore(udid)
        var own: [String: String] = [:], new: [String: String] = [:]
        for (option, value) in [("appearance", appearance), ("content_size", textSizes[textSize] ?? "")] where !value.isEmpty {
            let r = ui(udid, option), was = r.1.trimmed
            guard r.0 == 0, !["", "unsupported", "unknown"].contains(was) else { throw StudioError.value("this simulator cannot change its \(option): \(was.cut(200))") }
            if was != value { (own[option], new[option]) = (was, value) }
        }
        guard !own.isEmpty else { return try look() }
        try DB.kvSet(key(udid), J(own))
        let seen = Result {
            for (option, value) in new {
                let r = ui(udid, option, value)
                guard r.0 == 0 else { throw StudioError.value("the simulator did not change its \(option): \(r.1.trimmed.cut(200))") }
            }
            Thread.sleep(forTimeInterval: wait)                          // the app draws itself again
            return try look()
        }
        try restore(udid)
        return try seen.get()
    }

    /// The commands after which apps in this simulator tell what is on their screen. A new simulator has this off, and Apple's test tool switches it
    /// off at the end of a UI test: an app's own tests that read its screen then find nothing on it.
    static func readable(_ udid: String) -> [[String]] {
        ["ApplicationAccessibilityEnabled", "AccessibilityEnabled"].map { ["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.Accessibility", $0, "-bool", "true"] }
    }

    /// Make a simulator ready for the tests of an app: it looks the same each time, and no driver runs in it, which would take the screen from
    /// them, until the result is released.
    static func prepare(_ udid: String) throws -> SimulatorDriver.Hold {
        let hold = try SimulatorDriver.Hold(udid)
        SimulatorDriver.stop(udid)
        try restore(udid)
        for c in readable(udid) { _ = sh(c) }
        return hold
    }

    /// Give the simulator its own settings back, if a look has changed them.
    static func restore(_ udid: String) throws {
        let own = try DB.kvGet(key(udid)).obj
        guard !own.isEmpty else { return }
        for (option, value) in own {
            let r = ui(udid, option, value.s)
            guard r.0 == 0 else { throw StudioError.value("the simulator did not get its \(option) (\(value.s)) back: \(r.1.trimmed.cut(200))") }
        }
        try DB.kvChange(key(udid)) { if $0.obj == own { $0 = .null } }          // not what another look has stored meanwhile
    }
}
