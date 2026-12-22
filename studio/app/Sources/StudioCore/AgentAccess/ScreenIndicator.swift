// The "screen in use" indicator: a coloured frame around every display plus a banner with a Stop button, shown for as long as an
// agent is viewing or controlling the screen (Privacy.session). Runs as its own small process (`studio screen-indicator`) so it
// shows whether or not the Mac app is open. It cannot be switched off, floats above full-screen apps, and is left out of screenshots.
@_spi(Internal) import SwilChainCore
import AppKit
import SwiftUI

public enum ScreenIndicator {
    static let tint = NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.1, alpha: 1)

    /// Show the indicator until the screen session ends. One instance at a time (file lock).
    public static func run() -> Never {
        let fd = open(Privacy.lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0, Privacy.session() != nil else { exit(0) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let c = Controller()
        c.start()
        withExtendedLifetime(c) { app.run() }
        exit(0)
    }

    final class Model: ObservableObject {
        @Published var text = ""
        @Published var pulse = false
    }

    final class Frame: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: 3, dy: 3))
            path.lineWidth = 6
            ScreenIndicator.tint.setStroke()
            path.stroke()
        }
    }

    struct Banner: View {
        @ObservedObject var model: Model
        let stop: () -> Void

        var body: some View {
            HStack(spacing: 10) {
                Circle().fill(Color(nsColor: ScreenIndicator.tint)).frame(width: 10, height: 10).opacity(model.pulse ? 1 : 0.35)
                    .accessibilityHidden(true)
                Text(model.text).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Button(action: stop) {
                    Text("Stop").font(.system(size: 12, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 4)
                        .background(Capsule().fill(Color.red))
                }
                .buttonStyle(.plain).help("Stop screen access now (Control-Option-Command-Period)")
                .accessibilityLabel("Stop screen access")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Capsule().fill(Color.black.opacity(0.85)))
            .overlay(Capsule().stroke(Color(nsColor: ScreenIndicator.tint), lineWidth: 1.5))
            .fixedSize()
            .accessibilityElement(children: .contain)
        }
    }

    final class Controller: NSObject {
        let model = Model()
        var frames: [NSWindow] = [], banner: NSPanel?, monitors: [Any] = []

        func start() {
            tick()                                               // sets the text, so the banner is sized and centred for it
            build()
            NotificationCenter.default.addObserver(self, selector: #selector(build), name: NSApplication.didChangeScreenParametersNotification, object: nil)
            // Control-Option-Command-Period stops from anywhere (global monitors need the Accessibility permission agents already use).
            let hot: (NSEvent) -> Bool = { e in
                e.keyCode == 47 && e.modifierFlags.intersection(.deviceIndependentFlagsMask).isSuperset(of: [.control, .option, .command])
            }
            if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in if hot(e) { self?.stop() } }) { monitors.append(m) }
            if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in if hot(e) { self?.stop(); return nil }; return e }) { monitors.append(m) }
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            tick()
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: model.text + ". Press Control Option Command Period to stop.", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }

        func tick() {
            guard let s = Privacy.session() else { NSApp.terminate(nil); return }
            let who = s["who"].s.isEmpty ? "An agent" : "Game Studio (\(s["who"].s))"
            model.text = s["mode"].s == "desktop" ? "\(who) is viewing and controlling this screen"
                : "\(who) is testing \(firstNonEmpty(s["project"].s, "an app")) with the mouse and keyboard"
            model.pulse.toggle()
        }

        @objc func build() {
            frames.forEach { $0.close() }
            frames = NSScreen.screens.map { screen in
                let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
                w.contentView = Frame()
                w.ignoresMouseEvents = true
                configure(w)
                w.setFrame(screen.frame, display: true)
                w.orderFrontRegardless()
                return w
            }
            banner?.close()
            let host = NSHostingView(rootView: Banner(model: model) { [weak self] in self?.stop() })
            let size = host.fittingSize
            let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.contentView = host
            p.isMovableByWindowBackground = true                 // the owner can drag it out of the way
            configure(p)
            if let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
                p.setFrame(NSRect(x: v.midX - size.width / 2, y: v.maxY - size.height - 8, width: size.width, height: size.height), display: true)
            }
            p.orderFrontRegardless()
            banner = p
        }

        func configure(_ w: NSWindow) {
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.sharingType = .none                                // agents never see (or click) the indicator in their screenshots
            w.isReleasedWhenClosed = false
        }

        func stop() {
            do { try Privacy.stop() } catch {                    // the banner stays: agents may still use the screen
                let a = NSAlert()
                a.messageText = "Screen access could not be stopped"
                a.informativeText = "\(error)"
                a.runModal()
                return
            }
            NSApp.terminate(nil)
        }
    }
}
