// The window that shows a simulator: Simulator.app, or Device Hub, which takes its place in Xcode 27. Device Hub also lists the owner's
// own devices and can show their screens, so the studio opens a window for the one simulator that it has started, and reads and
// touches nothing but the simulated screen in it.
@_spi(Internal) import SwilChainCore
import CoreGraphics
import Foundation

/// A part of a window, as the accessibility tree names it.
protocol ScreenPart {
    var role: String { get }
    var subrole: String { get }
    var title: String { get }
    var children: [Self] { get }
}

enum SimulatorWindow {
    static let bundles = ["com.apple.iphonesimulator", "com.apple.dt.Devices"]

    /// By path: `open -a Simulator` asks LaunchServices for the name, which fails ("Unable to find application named 'Simulator'")
    /// when Xcode's nested app was never registered. Falls back to the name.
    static func app(developer: String) -> (path: String, isHub: Bool) {
        let old = Files.join(developer, "Applications", "Simulator.app"), hub = Files.join((developer as NSString).deletingLastPathComponent, "Applications", "DeviceHub.app")
        if !Files.exists(old), Files.exists(hub) { return (hub, true) }
        return (Files.exists(old) ? old : "Simulator", false)
    }

    static func app() -> (path: String, isHub: Bool) {
        let dev = Apple.sh(["xcode-select", "-p"], timeout: 10).1.trimmed
        return app(developer: dev.isEmpty ? "/Applications/Xcode.app/Contents/Developer" : dev)
    }

    /// Device Hub ignores the arguments of Simulator.app. Its link opens a window for this simulator alone, once the simulator runs.
    static func command(_ app: (path: String, isHub: Bool), udid: String) -> [String] {
        ["open", "-a", app.path] + (app.isHub ? ["devices://device/open?id=\(udid)"] : ["--args", "-CurrentDeviceUDID", udid])
    }

    /// What Device Hub calls the window of a simulator: "iPhone 17 – iOS 27.3".
    static func title(_ device: JSON) -> String {
        let parts = device["runtime"].s.split(separator: "-")
        return "\(device["name"].s) – \(parts.first ?? "iOS") \(parts.dropFirst().joined(separator: "."))"
    }

    /// The simulated screen in the window with this title; nil when there is no such window. The other windows may show the owner's devices.
    static func screen<P: ScreenPart>(_ app: P, title: String) -> P? {
        func content(_ p: P, _ depth: Int) -> P? {
            if p.subrole == "iOSContentGroup" { return p }
            guard depth < 20 else { return nil }
            for c in p.children { if let found = content(c, depth + 1) { return found } }
            return nil
        }
        return app.children.first { $0.role == "AXWindow" && $0.title == title }.flatMap { content($0, 0) }
    }

    static func check(_ point: CGPoint, in screen: CGRect?) throws {
        guard let screen, screen.contains(point) else {
            throw StudioError.value("\(Int(point.x)),\(Int(point.y)) is outside the simulated screen; call ui_view and use a position that it lists")
        }
    }

    /// The keys of a US keyboard, which a simulator has, that type this text; nil when a character has none. A simulator is told the key, never
    /// the character, so text without a key arrives as the letter of key 0, an "a".
    static func strokes(_ text: String) -> [(code: CGKeyCode, shift: Bool)]? {
        var out: [(code: CGKeyCode, shift: Bool)] = []
        for c in text {
            let low = shifted[c] ?? Character(c.lowercased().count == 1 ? c.lowercased() : String(c))
            guard let code = [" ": 49, "\n": 36, "\t": 48][low] ?? UIDrive.letterCode[String(low)] else { return nil }
            out.append((code, low != c))
        }
        return out
    }
    private static let shifted = Dictionary(uniqueKeysWithValues: zip("!@#$%^&*()_+{}|:\"<>?~", "1234567890-=[]\\;',./`"))
}
