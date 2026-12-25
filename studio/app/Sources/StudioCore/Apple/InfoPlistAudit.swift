// Info.plist audit run after every successful Xcode build: the built app must contain every key the project declares and every
// key its code needs. Catches keys Xcode silently drops (an INFOPLIST_KEY_ setting it does not know, e.g. NSAlarmKitUsageDescription)
// and forgotten privacy keys; both build fine but fail at run time. Problems fail the check, so the debug loop fixes them.
@_spi(Internal) import SwilChainCore
import Foundation

public enum InfoPlistAudit {
    static let fix = "Fix: put the key in a plist file (Config/Info.plist) and set INFOPLIST_FILE = Config/Info.plist in the app "
        + "target's xcconfig; Xcode merges it with the generated keys."

    /// Code that needs a key: any of `keys` satisfies it. `ios`: only for iOS/iPadOS builds.
    struct Need { let rx: Rx; let api: String; let keys: [String]; let ios: Bool }
    static let needs: [Need] = [
        Need(rx: Rx("\\bAlarmManager\\b|\\bimport AlarmKit\\b"), api: "AlarmKit", keys: ["NSAlarmKitUsageDescription"], ios: true),
        Need(rx: Rx("\\bAVAudioRecorder\\b|requestRecordPermission|\\bSFSpeechAudioBufferRecognitionRequest\\b"), api: "microphone",
             keys: ["NSMicrophoneUsageDescription"], ios: false),
        Need(rx: Rx("\\bAVCaptureSession\\b|AVCaptureDevice\\.requestAccess|\\bDataScannerViewController\\b"), api: "camera",
             keys: ["NSCameraUsageDescription"], ios: false),
        Need(rx: Rx("\\bCLLocationManager\\b|\\bCLLocationUpdate\\b|\\bCLServiceSession\\b"), api: "location",
             keys: ["NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription", "NSLocationUsageDescription"], ios: false),
        Need(rx: Rx("\\bCNContactStore\\b"), api: "Contacts", keys: ["NSContactsUsageDescription"], ios: false),
        Need(rx: Rx("PHPhotoLibrary\\.(requestAuthorization|shared)"), api: "photo library",
             keys: ["NSPhotoLibraryUsageDescription", "NSPhotoLibraryAddUsageDescription"], ios: false),
        Need(rx: Rx("\\bEKEventStore\\b"), api: "EventKit", keys: ["NSCalendarsFullAccessUsageDescription", "NSCalendarsWriteOnlyAccessUsageDescription",
                                                                  "NSRemindersFullAccessUsageDescription"], ios: false),
        Need(rx: Rx("\\bHKHealthStore\\b"), api: "HealthKit", keys: ["NSHealthShareUsageDescription", "NSHealthUpdateUsageDescription"], ios: false),
        Need(rx: Rx("\\bCMMotionActivityManager\\b|\\bCMPedometer\\b"), api: "Core Motion", keys: ["NSMotionUsageDescription"], ios: true),
        Need(rx: Rx("\\bCBCentralManager\\b|\\bCBPeripheralManager\\b"), api: "Bluetooth", keys: ["NSBluetoothAlwaysUsageDescription"], ios: false),
        Need(rx: Rx("\\bSFSpeechRecognizer\\b"), api: "speech recognition", keys: ["NSSpeechRecognitionUsageDescription"], ios: false),
        Need(rx: Rx("\\bATTrackingManager\\b"), api: "App Tracking Transparency", keys: ["NSUserTrackingUsageDescription"], ios: false),
        Need(rx: Rx("\\.deviceOwnerAuthenticationWithBiometrics\\b"), api: "Face ID", keys: ["NSFaceIDUsageDescription"], ios: true),
        Need(rx: Rx("\\bNFCNDEFReaderSession\\b|\\bNFCTagReaderSession\\b"), api: "NFC", keys: ["NFCReaderUsageDescription"], ios: true),
        Need(rx: Rx("\\bMPMediaLibrary\\b|\\bMusicAuthorization\\b"), api: "Apple Music", keys: ["NSAppleMusicUsageDescription"], ios: false),
        Need(rx: Rx("\\bNWBrowser\\b|\\bNWListener\\b|\\bNetServiceBrowser\\b"), api: "local network", keys: ["NSLocalNetworkUsageDescription"], ios: true),
        Need(rx: Rx("\\bActivity<[^>]+>\\.request\\(|\\bActivity\\.request\\("), api: "Live Activities", keys: ["NSSupportsLiveActivities"], ios: true),
    ]

    static let line = Rx("^\\s*INFOPLIST_KEY_([A-Za-z0-9_]+)((?:\\[[^\\]]*\\])*)\\s*=\\s*([^;]*)")

    /// `INFOPLIST_KEY_` settings in one xcconfig/pbxproj text → (Info.plist key, file) for this platform.
    /// pbxproj files hold every target (tests, extensions), so only privacy keys are taken from them.
    static func declared(_ text: String, file: String, platform: String) -> [(String, String)] {
        let mac = platform == "macos", pbx = file.hasSuffix(".pbxproj")
        var out: [(String, String)] = []
        for l in text.lines where !l.trimmed.hasPrefix("//") {
            guard let m = line.first(l), !m[3].trimmed.isEmpty else { continue }
            let cond = m[2]
            if (cond.contains("sdk=macosx") && !mac) || (cond.contains("sdk=iphone") && mac) { continue }
            var key = m[1]
            if key.hasSuffix("_Generation") { key = String(key.dropLast("_Generation".count)) }
            else if key.hasSuffix("_iPad") { key = String(key.dropLast(5)) + "~ipad" }
            else if key.hasSuffix("_iPhone") { key = String(key.dropLast(7)) + "~iphone" }
            if mac, key.hasPrefix("UI") || key == "LSRequiresIPhoneOS" { continue }
            if pbx, !(key.hasSuffix("UsageDescription") || key == "NSSupportsLiveActivities") { continue }
            if !out.contains(where: { $0.0 == key }) { out.append((key, file)) }
        }
        return out
    }

    /// Keys the code needs on this platform → (any-of keys, api, file). Comment lines are ignored.
    static func required(_ sources: [(String, String)], platform: String) -> [([String], String, String)] {
        var out: [([String], String, String)] = []
        for n in needs where !(n.ios && platform == "macos") {
            for (file, text) in sources {
                let code = text.lines.filter { !$0.trimmed.hasPrefix("//") }.joined(separator: "\n")
                if n.rx.test(code) { out.append((n.keys, n.api, file)); break }
            }
        }
        return out
    }

    /// Problems with the built app's Info.plist, each a self-contained instruction for the fixing agent.
    static func problems(declared: [(String, String)], required: [([String], String, String)], built: Set<String>) -> [String] {
        var out: [String] = [], reported = Set<String>()
        for (key, file) in declared where !built.contains(key) {
            reported.insert(key)
            out.append("Info.plist: \(key) is set as INFOPLIST_KEY_\(key) in \(file) but is missing from the built app (Xcode only "
                       + "generates keys it knows and silently drops the rest, so the app fails at run time). " + fix)
        }
        for (keys, api, file) in required where !keys.contains(where: { built.contains($0) || reported.contains($0) }) {
            out.append("Info.plist: \(file) uses \(api), which needs \(keys.joined(separator: " or ")), but the built app has no such key "
                       + "(the API is refused at run time; App Review rejects it). Add it with a user-facing reason. " + fix)
        }
        return out
    }

    static let skipDirs: Set<String> = ["DerivedData", "build", "Build", "Pods", "Carthage", "node_modules", "Tests", "UITests", "Packages"]

    /// Relative paths of project files under `root`: xcconfigs and pbxproj (not test configs) and Swift sources (not tests). Bounded walk.
    static func files(_ root: String, skip: Set<String> = skipDirs) -> (configs: [String], swift: [String]) {
        var configs: [String] = [], swift: [String] = [], seen = 0
        guard let e = FileManager.default.enumerator(atPath: root) else { return ([], []) }
        while let rel = e.nextObject() as? String, seen < 20000 {
            seen += 1
            let name = (rel as NSString).lastPathComponent
            if e.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                if name.hasPrefix(".") || skip.contains(name) || name.hasSuffix("Tests") || name.hasSuffix(".xcassets") { e.skipDescendants() }
                if name.hasSuffix(".xcodeproj") { configs.append(Files.join(rel, "project.pbxproj")); e.skipDescendants() }
                continue
            }
            if name.hasSuffix(".xcconfig"), !name.contains("Test") { configs.append(rel) }
            else if name.hasSuffix(".swift"), swift.count < 3000 { swift.append(rel) }
        }
        return (configs, swift)
    }

    /// Built Info.plist keys of an .app (iOS: top level, macOS: Contents/), or nil when it cannot be read.
    static func builtKeys(_ app: String) -> Set<String>? {
        for p in [Files.join(app, "Info.plist"), Files.join(app, "Contents", "Info.plist")] {
            if let d = FileManager.default.contents(atPath: p),
               let dict = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] { return Set(dict.keys) }
        }
        return nil
    }

    /// Audit one built app against its repository. Empty when everything is in place or the app cannot be found.
    public static func audit(workdir: String, app: String, platform: String) -> [String] {
        guard !app.isEmpty, let built = builtKeys(app) else { return [] }
        let (configs, swift) = files(workdir)
        let decl = configs.flatMap { declared(Files.read(Files.join(workdir, $0)) ?? "", file: $0, platform: platform) }
        let srcs = swift.compactMap { f in Files.read(Files.join(workdir, f)).map { (f, $0) } }
        return problems(declared: decl, required: required(srcs, platform: platform), built: built)
    }
}
