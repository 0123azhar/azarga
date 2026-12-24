// The Xcode project of the simulator driver: one UI test without an app of its own. SimulatorDriver writes it out, builds it and talks to it.
@_spi(Internal) import SwilChainCore
import Foundation

enum SimulatorDriverProject {
    /// Another source or another Xcode needs another build.
    static func id(xcode: String) -> String { String(sha256Hex(source + project + scheme + xcode).prefix(16)) }

    static func write(to dir: String) throws {
        let p = Files.join(dir, "Driver.xcodeproj"), schemes = Files.join(p, "xcshareddata", "xcschemes")
        try Files.mkdir(schemes)
        try Files.write(Files.join(dir, "Driver.swift"), source)
        try Files.write(Files.join(p, "project.pbxproj"), project)
        try Files.write(Files.join(schemes, "Driver.xcscheme"), scheme)
    }

    static let source = #"""
    import XCTest

    /// Reads `ID.cmd` in the studio's folder, does it in the app like a person, and writes `ID.out`: what is on the screen, or what went wrong.
    final class Driver: XCTestCase {
        private var problem = "", shown = false, moved = false
        override func record(_ issue: XCTIssue) { problem = issue.compactDescription }        // an answer, not a failed test

        @MainActor func testServe() throws {
            continueAfterFailure = true
            guard let path = ProcessInfo.processInfo.environment["STUDIO_DRIVER_DIR"] else { return }
            Self.neverWaitForAnimations()
            let dir = URL(fileURLWithPath: path), files = FileManager.default
            var last = Date()
            while Date().timeIntervalSince(last) < 180, files.fileExists(atPath: path) {
                let next = ((try? files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "cmd" }
                guard let file = next.first else { pause(0.04); continue }
                let command = (files.contents(atPath: file.path).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
                try? files.removeItem(at: file)
                if command["do"] as? String == "quit" { return }
                problem = ""
                var out = answer(command)
                if !problem.isEmpty { out["error"] = problem }
                try JSONSerialization.data(withJSONObject: out).write(to: file.deletingPathExtension().appendingPathExtension("out"), options: .atomic)
                last = Date()
            }
        }

        private func pause(_ seconds: Double) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

        /// XCTest waits before each step until nothing moves, up to a minute, and a screen with an endless animation never comes to rest.
        /// It has no setting for this. Where these methods are gone, it waits as it always did.
        private static func neverWaitForAnimations() {
            guard let process: AnyClass = NSClassFromString("XCUIApplicationProcess") else { return }
            let one: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }, two: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
            for (name, block) in [("waitForQuiescenceIncludingAnimationsIdle:", one as Any), ("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:", two as Any)] {
                if let m = class_getInstanceMethod(process, NSSelectorFromString(name)) { method_setImplementation(m, imp_implementationWithBlock(block)) }
            }
        }

        @MainActor private func answer(_ c: [String: Any]) -> [String: Any] {
            let app = XCUIApplication(bundleIdentifier: c["app"] as? String ?? ""), home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let late = Date().addingTimeInterval(5)                                                          // on a busy Mac its start is noticed late
            while app.state.rawValue <= XCUIApplication.State.notRunning.rawValue {
                guard Date() < late else { return ["error": "the app is not running"] }
                pause(0.1)
            }
            if !shown, app.state != .runningForeground { app.activate(); pause(0.5) }                       // this test came to the front when it started
            shown = true
            let alert = home.alerts.firstMatch, asked = alert.exists, front = app.state == .runningForeground, top = asked || !front ? home : app
            func number(_ k: String) -> Double { (c[k] as? NSNumber)?.doubleValue ?? 0 }
            func at(_ y: String) -> XCUICoordinate { top.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: number("x"), dy: number(y))) }
            func under(_ q: XCUIElementQuery) -> XCUIElement? { q.allElementsBoundByIndex.first { $0.frame.contains(CGPoint(x: number("x"), y: number("y"))) } }
            let text = c["text"] as? String ?? ""
            var out: [String: Any] = ["done": true]
            switch c["do"] as? String {
            case "tap": at("y").tap()
            case "type": app.typeText(text)
            case "key":
                let typing = ["return", "enter"].contains(text) && keyboard(app).field
                press(app, text, c["held"] as? [String] ?? [])
                if typing, isLeftOver(app) { away(app); app.activate(); pause(1); out["left_over"] = true }
            case "home": away(app)
            case "drag": at("y").press(forDuration: 0.05, thenDragTo: at("to"), withVelocity: XCUIGestureVelocity(number("speed")), thenHoldForDuration: 0)
            case "wheel": if let w = under(app.pickerWheels) { w.adjust(toPickerWheelValue: text) } else { return ["error": "the picker wheel is gone"] }
            case "slide":
                guard let s = under(app.sliders) else { return ["error": "the slider is gone"] }
                let goal = number("to")
                s.adjust(toNormalizedSliderPosition: goal)                                                    // ends up to a tenth beside it, and does not move for less
                for n in 0..<4 {
                    pause(0.3)
                    let at = Double(s.normalizedSliderPosition), way = Double(s.frame.width) - 36             // the thumb is about 36 points wide, and iOS takes the first 10 for a tap
                    out["at"] = at
                    if abs(goal - at) < 0.01 || n == 3 { break }
                    let thumb = s.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 18 + at * way, dy: Double(s.frame.height) / 2))
                    thumb.press(forDuration: 0.1, thenDragTo: thumb.withOffset(CGVector(dx: (goal - at) * way + (goal > at ? 10 : -10), dy: 0)), withVelocity: 60, thenHoldForDuration: 0.2)
                }
            default:
                let seen = screen(asked ? alert : top, size: top.frame.size, asked: asked, front: front)
                guard asked, seen["error"] != nil, !alert.exists else { return seen }                        // the question went away meanwhile
                let now = app.state == .runningForeground
                return screen(now ? app : home, size: home.frame.size, asked: false, front: now)
            }
            pause(0.3)                                                                                       // for what the step started
            moved = true
            return out
        }

        @MainActor private func screen(_ part: XCUIElement, size: CGSize, asked: Bool, front: Bool) -> [String: Any] {
            var elements: [[String: Any]] = [], frames: [CGRect] = []
            let end = Date().addingTimeInterval(2)
            func walk(_ s: XCUIElementSnapshot, _ depth: Int) {
                let f = s.frame
                frames.append(f.isInfinite || f.isNull ? .zero : f.integral)
                elements.append(["t": s.elementType.rawValue, "l": s.label, "p": s.placeholderValue ?? "", "i": s.identifier, "v": s.value.map { "\($0)" } ?? "", "d": depth,
                                 "f": [f.origin.x, f.origin.y, f.width, f.height].map { $0.isFinite ? Double($0) : 0 }])
                if s.elementType != .keyboard { for part in s.children { walk(part, depth + 1) } }
            }
            do {
                walk(try part.snapshot(), 0)
                while moved, Date() < end {                                                                  // a list still glides, and a tap would only stop it
                    let before = frames
                    pause(0.1)
                    (elements, frames) = ([], [])
                    walk(try part.snapshot(), 0)
                    moved = frames != before
                }
                moved = false
            } catch { return ["error": "\(error)"] }
            return ["asked": asked, "front": front, "w": size.width, "h": size.height, "elements": elements]
        }

        /// To the Home Screen. A look at an app that is just leaving searches for it for 90 seconds.
        @MainActor private func away(_ app: XCUIApplication) {
            XCUIDevice.shared.press(.home)
            let end = Date().addingTimeInterval(8)
            repeat { pause(0.5) } while app.state == .runningForeground && Date() < end
            pause(0.5)
        }

        /// Whether the keyboard is on the screen, and whether a field has it. XCTest knows the second, but has no name for it in public.
        @MainActor private func keyboard(_ app: XCUIApplication) -> (shown: Bool, field: Bool) {
            var found = (shown: false, field: false)
            func walk(_ s: XCUIElementSnapshot) {
                if s.elementType == .keyboard { found.shown = true; return }
                if let o = s as? NSObject, o.responds(to: NSSelectorFromString("hasKeyboardFocus")), o.value(forKey: "hasKeyboardFocus") as? Bool == true { found.field = true }
                s.children.forEach(walk)
            }
            if let s = try? app.snapshot() { walk(s) }
            return found
        }

        /// In the first minutes of a new simulator on a busy Mac, iOS sometimes leaves its keyboard on the screen when the field has let it go.
        /// Nothing that a person could tap closes it, and it covers half of the app. It is gone when the app comes back from the Home Screen.
        @MainActor private func isLeftOver(_ app: XCUIApplication) -> Bool {
            let end = Date().addingTimeInterval(2)
            while Date() < end {
                pause(0.3)
                guard app.state == .runningForeground else { return false }                                  // Return opened a link: see `away`
                let now = keyboard(app)
                if !now.shown || now.field { return false }
            }
            return true
        }

        @MainActor private func press(_ app: XCUIApplication, _ name: String, _ held: [String]) {
            let named: [String: XCUIKeyboardKey] = ["return": .return, "enter": .return, "tab": .tab, "space": .space, "delete": .delete, "backspace": .delete, "escape": .escape, "left": .leftArrow,
                                                    "right": .rightArrow, "up": .upArrow, "down": .downArrow, "home": .home, "end": .end, "pageup": .pageUp, "pagedown": .pageDown]
            var flags: XCUIElement.KeyModifierFlags = []
            for (word, flag) in [("cmd", XCUIElement.KeyModifierFlags.command), ("shift", .shift), ("opt", .option), ("ctrl", .control)] where held.contains(word) { flags.insert(flag) }
            if flags.isEmpty, let typed = ["return": "\n", "enter": "\n", "tab": "\t", "space": " ", "delete": XCUIKeyboardKey.delete.rawValue, "backspace": XCUIKeyboardKey.delete.rawValue][name] {
                app.typeText(typed)                                                                          // a field is sent off only by the return key of its own keyboard
                guard problem.contains("keyboard focus") else { return }
                problem = ""
            }
            if let key = named[name] { app.typeKey(key, modifierFlags: flags) } else { app.typeKey(name, modifierFlags: flags) }
        }
    }
    """#

    private static let target = "D00000000000000000000001"
    static let project = """
    // !$*UTF8*$!
    {
        archiveVersion = 1; classes = {}; objectVersion = 56;
        objects = {
            D00000000000000000000002 = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = Driver.swift; sourceTree = "<group>"; };
            D00000000000000000000003 = {isa = PBXBuildFile; fileRef = D00000000000000000000002; };
            D00000000000000000000004 = {isa = PBXFileReference; explicitFileType = wrapper.cfbundle; includeInIndex = 0; path = Driver.xctest; sourceTree = BUILT_PRODUCTS_DIR; };
            D00000000000000000000005 = {isa = PBXGroup; children = (D00000000000000000000004); name = Products; sourceTree = "<group>"; };
            D00000000000000000000006 = {isa = PBXGroup; children = (D00000000000000000000002, D00000000000000000000005); sourceTree = "<group>"; };
            D00000000000000000000007 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (D00000000000000000000003); runOnlyForDeploymentPostprocessing = 0; };
            \(target) = {isa = PBXNativeTarget; buildConfigurationList = D0000000000000000000000B; buildPhases = (D00000000000000000000007); buildRules = (); dependencies = (); name = Driver; productName = Driver;
                productReference = D00000000000000000000004; productType = "com.apple.product-type.bundle.ui-testing"; };
            D00000000000000000000008 = {isa = XCBuildConfiguration; buildSettings = { SDKROOT = iphoneos; ONLY_ACTIVE_ARCH = YES; ALWAYS_SEARCH_USER_PATHS = NO; }; name = Debug; };
            D00000000000000000000009 = {isa = XCBuildConfiguration; buildSettings = { PRODUCT_NAME = Driver; PRODUCT_BUNDLE_IDENTIFIER = "local.game-studio.driver"; GENERATE_INFOPLIST_FILE = YES;
                IPHONEOS_DEPLOYMENT_TARGET = 17.0; SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = "1,2"; USES_XCTRUNNER = YES; CODE_SIGNING_ALLOWED = NO; }; name = Debug; };
            D0000000000000000000000A = {isa = XCConfigurationList; buildConfigurations = (D00000000000000000000008); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
            D0000000000000000000000B = {isa = XCConfigurationList; buildConfigurations = (D00000000000000000000009); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
            D0000000000000000000000C = {isa = PBXProject; attributes = {}; buildConfigurationList = D0000000000000000000000A; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0;
                knownRegions = (en, Base); mainGroup = D00000000000000000000006; productRefGroup = D00000000000000000000005; projectDirPath = ""; projectRoot = ""; targets = (\(target)); };
        };
        rootObject = D0000000000000000000000C;
    }
    """

    /// No film and no pictures of each step are kept: the studio takes its own.
    private static let reference = #"<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="\#(target)" BuildableName="Driver.xctest" BlueprintName="Driver" ReferencedContainer="container:Driver.xcodeproj"/>"#
    static let scheme = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Scheme LastUpgradeVersion="1600" version="1.7">
      <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
        <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">\(reference)</BuildActionEntry>
      </BuildActionEntries></BuildAction>
      <TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.PosixSpawn" shouldUseLaunchSchemeArgsEnv="YES"
        systemAttachmentLifetime="keepNever" preferredScreenCaptureFormat="screenshots">
        <Testables><TestableReference skipped="NO">\(reference)</TestableReference></Testables>
      </TestAction>
    </Scheme>
    """
}
