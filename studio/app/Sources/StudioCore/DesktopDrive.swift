// Owner-enabled whole-desktop computer use for engineer and QA agents: bounded screenshots plus audited mouse/keyboard actions.
@_spi(Internal) import SwilChainCore
import Foundation
import ApplicationServices
import AppKit

public enum DesktopDrive {
    static let needAX = "Accessibility permission missing: allow Game Studio (or the terminal running studio) in System Settings > Privacy & Security > Accessibility"

    static func ready() throws {
        guard Privacy.desktopEnabled() else {
            throw StudioError.value("desktop control is off; the owner can enable it on Studio's Privacy & Security page")
        }
        guard UIDrive.trusted() else { throw StudioError.value(needAX) }
        try Privacy.use("desktop")
    }

    public static func accessibilityGranted() -> Bool { UIDrive.trusted() }
    public static func screenRecordingGranted() -> Bool { CGPreflightScreenCaptureAccess() }
    @discardableResult public static func requestAccessibility() -> Bool { UIDrive.trusted(prompt: true) }
    @discardableResult public static func requestScreenRecording() -> Bool { CGRequestScreenCaptureAccess() }

    static func point(_ x: Int?, _ y: Int?) throws -> CGPoint {
        guard let x, let y else { throw StudioError.value("x and y are required") }
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &displays, &count)
        let p = CGPoint(x: x, y: y)
        guard displays.contains(where: { CGDisplayBounds($0).contains(p) }) else { throw StudioError.value("point \(x),\(y) is outside every active display") }
        return p
    }

    /// Whole-desktop screenshot, resized to bound image tokens.
    public static func screenshot(_ project: String, _ workId: Int?) -> (String, String) {
        guard Privacy.desktopEnabled() else { return ("", "desktop control is off") }
        do { try Privacy.use("desktop", project) } catch { return ("", "\(error)") }
        let path = Files.join(Config.artifacts(project, workId), "desktop-\(fmtTime(now(), "HHmmss"))-\(Int.random(in: 100...999)).png")
        let r = Sh.run(["/usr/sbin/screencapture", "-x", path], timeout: 30)
        guard r.ok, Files.exists(path) else {
            return ("", "screenshot failed; allow Screen Recording for Game Studio in System Settings > Privacy & Security")
        }
        _ = Sh.run(["/usr/bin/sips", "-Z", "1600", path], timeout: 30)
        return (path, "")
    }

    public static func mouse(_ action: String, x: Int?, y: Int?, toX: Int?, toY: Int?) throws -> String {
        try ready()
        let p = try point(x, y), src = CGEventSource(stateID: .hidSystemState)
        func event(_ type: CGEventType, _ at: CGPoint, _ button: CGMouseButton = .left) {
            CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: at, mouseButton: button)?.post(tap: .cghidEventTap)
            usleep(50_000)
        }
        switch action {
        case "move": event(.mouseMoved, p)
        case "click", "double_click":
            event(.mouseMoved, p)
            let n = action == "double_click" ? 2 : 1
            for i in 1...n {
                let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)
                down?.setIntegerValueField(.mouseEventClickState, value: Int64(i)); down?.post(tap: .cghidEventTap)
                event(.leftMouseUp, p)
            }
        case "right_click": event(.mouseMoved, p); event(.rightMouseDown, p, .right); event(.rightMouseUp, p, .right)
        case "drag":
            let q = try point(toX, toY)
            event(.mouseMoved, p); event(.leftMouseDown, p); event(.leftMouseDragged, q); event(.leftMouseUp, q)
        default: throw StudioError.value("action must be move, click, double_click, right_click or drag")
        }
        UIDrive.settle()
        return action == "drag" ? "dragged from \(Int(p.x)),\(Int(p.y)) to \(toX ?? 0),\(toY ?? 0)" : "\(action) at \(Int(p.x)),\(Int(p.y))"
    }

    public static func type(_ text: String) throws -> String {
        try UIDrive.checkTyped(text)
        try ready()
        guard !text.isEmpty else { throw StudioError.value("text is empty") }
        for ch in text { UIDrive.post(0, text: String(ch)) }
        UIDrive.settle()
        return "typed \(text.count) characters"
    }

    public static func key(_ combo: String) throws -> String {
        try ready()
        var flags: CGEventFlags = [], name = ""
        for part in combo.lowercased().split(separator: "+").map(String.init) {
            switch part {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: name = part
            }
        }
        if let code = UIDrive.keys[name] { UIDrive.post(code, flags: flags) }
        else if name.count == 1 { UIDrive.post(UIDrive.letterCode[name] ?? 0, text: flags.isEmpty ? name : nil, flags: flags) }
        else { throw StudioError.value("unknown key '\(name)'") }
        UIDrive.settle()
        return "pressed \(combo)"
    }

    public static func scroll(dy: Int, x: Int?, y: Int?) throws -> String {
        try ready()
        let p = try point(x, y)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        let steps = UIDrive.scrollSteps(dy)
        for _ in 0..<steps.count {
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: steps.wheel, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
        UIDrive.settle()
        return UIDrive.scrolled(dy) + " at \(Int(p.x)),\(Int(p.y))"
    }
}
