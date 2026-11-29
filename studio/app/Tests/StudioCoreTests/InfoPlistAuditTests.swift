// The build check fails when the built Info.plist lacks a declared INFOPLIST_KEY_ key (Xcode dropped it) or a key the code needs.
@_spi(Internal) import SwilChainCore
@testable import StudioCore
import XCTest

final class InfoPlistAuditTests: Base {
    let config = """
    // INFOPLIST_KEY_NSCommentedUsageDescription = no
    INFOPLIST_KEY_NSAlarmKitUsageDescription = Wakes you.
    INFOPLIST_KEY_UILaunchScreen_Generation = YES
    INFOPLIST_KEY_UISupportedInterfaceOrientations_iPad = UIInterfaceOrientationPortrait
    INFOPLIST_KEY_NSCameraUsageDescription[sdk=macosx*] = Mac only
    INFOPLIST_KEY_LSApplicationCategoryType =
    """

    func testDeclaredMapsGeneratedNamesAndPlatforms() {
        let ios = InfoPlistAudit.declared(config, file: "Config/Base.xcconfig", platform: "ios-device").map(\.0)
        XCTAssertEqual(ios, ["NSAlarmKitUsageDescription", "UILaunchScreen", "UISupportedInterfaceOrientations~ipad"])
        let mac = InfoPlistAudit.declared(config, file: "Config/Base.xcconfig", platform: "macos").map(\.0)
        XCTAssertEqual(mac, ["NSAlarmKitUsageDescription", "NSCameraUsageDescription"])
        let pbx = InfoPlistAudit.declared("\t\t\t\tINFOPLIST_KEY_CFBundleDisplayName = Ext;\n\t\t\t\tINFOPLIST_KEY_NSMicrophoneUsageDescription = \"Rec\";",
                                          file: "App.xcodeproj/project.pbxproj", platform: "ios-build").map(\.0)
        XCTAssertEqual(pbx, ["NSMicrophoneUsageDescription"])
    }

    func testRequiredFollowsCodeAndPlatform() {
        let src = [("App/A.swift", "import AlarmKit\nlet r = AVAudioRecorder()\n// CLLocationManager in a comment")]
        XCTAssertEqual(InfoPlistAudit.required(src, platform: "ios-device").map(\.1), ["AlarmKit", "microphone"])
        XCTAssertEqual(InfoPlistAudit.required(src, platform: "macos").map(\.1), ["microphone"])
    }

    func testDroppedKeyIsReportedOnceWithTheFix() {
        let p = InfoPlistAudit.problems(declared: [("NSAlarmKitUsageDescription", "Config/Base.xcconfig")],
                                        required: [(["NSAlarmKitUsageDescription"], "AlarmKit", "App/A.swift"),
                                                   (["NSMicrophoneUsageDescription"], "microphone", "App/A.swift")],
                                        built: ["NSMicrophoneUsageDescription"])
        XCTAssertEqual(p.count, 1)
        XCTAssertTrue(p[0].contains("silently drops") && p[0].contains("INFOPLIST_FILE"))
        let missing = InfoPlistAudit.problems(declared: [], required: [(["NSLocationWhenInUseUsageDescription", "NSLocationUsageDescription"], "location", "App/L.swift")],
                                              built: [])
        XCTAssertTrue(missing.first?.contains("App/L.swift uses location") == true)
    }

    func testAuditReadsRepoAndBuiltApp() throws {
        let root = Files.join(tmp, "repo")
        try Files.write(Files.join(root, "Config", "Base.xcconfig"), "INFOPLIST_KEY_NSAlarmKitUsageDescription = Wakes you.\n")
        try Files.write(Files.join(root, "Config", "Tests.xcconfig"), "INFOPLIST_KEY_NSTestOnlyUsageDescription = x\n")
        try Files.write(Files.join(root, "App", "A.swift"), "let m = AlarmManager.shared\n")
        try Files.write(Files.join(root, "Tests", "T.swift"), "let r = AVAudioRecorder()\n")
        let app = Files.join(root, "Build", "A.app")
        let plist = { (keys: [String]) in
            try Files.write(Files.join(app, "Info.plist"), "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict>"
                            + keys.map { "<key>\($0)</key><string>x</string>" }.joined() + "</dict></plist>")
        }
        try plist(["CFBundleIdentifier"])
        let bad = InfoPlistAudit.audit(workdir: root, app: app, platform: "ios-device")
        XCTAssertEqual(bad.count, 1, bad.joined(separator: "\n"))
        XCTAssertTrue(bad[0].contains("NSAlarmKitUsageDescription") && bad[0].contains("Config/Base.xcconfig"))
        try plist(["CFBundleIdentifier", "NSAlarmKitUsageDescription"])
        XCTAssertEqual(InfoPlistAudit.audit(workdir: root, app: app, platform: "ios-device"), [])
        XCTAssertEqual(InfoPlistAudit.audit(workdir: root, app: "", platform: "ios-device"), [])
    }
}
