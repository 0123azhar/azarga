// The owner's data in an app outlives the tests that run inside it on their iPhone or iPad.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class DeviceDataTests: GitEnvBase {
    /// A device as devicectl shows it: a folder for the app's container, and settings that the system remembers until the app is installed again.
    private final class Device {
        static let bundle = "com.example.app", url = "file:///private/var/containers/Bundle/Application/1/App.app/"
        let container: String
        var installed = true, locked = false, cutOff = false, remembered: String?, calls: [String] = []
        /// From the App Store: listed only among all apps, and nobody gets its container.
        var store = false
        /// The app runs, and writes this when it is ended.
        var unsaved: String?
        /// The device goes away before a copy to it begins, or is away and answers nothing.
        var refuses = false, gone = false
        var installs = true
        /// Its tests change nothing but settings.
        var tidy = false
        /// What happens on the device before a command, once.
        var before: [String: () -> Void] = [:]
        var prefs: String { Files.join(container, "Library/Preferences/app.plist") }
        /// What the app would read now.
        var seen: String? { remembered ?? Files.read(prefs) }
        var wasChanged: Bool { !Set(calls).isDisjoint(with: ["copy to", "install app", "uninstall app"]) }

        init(_ tmp: String) throws {
            container = Files.join(tmp, "container")
            for (path, text) in [("Library/Preferences/app.plist", "alarm 07:00"), ("Documents/notes/a.m4a", "my voice"), ("Library/Caches/x", "cache"), ("Library/Application Support/db", "rows")] {
                try Files.write(Files.join(container, path), text)
            }
            try FileManager.default.createDirectory(atPath: Files.join(container, "Library/Sounds"), withIntermediateDirectories: true)
        }
        /// Tests inside the app: they write settings, record into an empty folder, delete a note and add a folder of their own.
        func runTests() {
            installed = true
            try? Files.write(prefs, "test alarm"); remembered = "test alarm"
            if tidy { return }
            try? Files.write(Files.join(container, "Library/Sounds/test.caf"), "t"); try? Files.write(Files.join(container, "Library/New/\(calls.count).txt"), "x")
            try? FileManager.default.removeItem(atPath: Files.join(container, "Documents/notes/a.m4a"))
        }
        /// The owner enters something in the app, some minutes later. The device tells the time of a change in whole seconds.
        func enter(_ text: String, after seconds: Double = 600) {
            try? Files.write(prefs, text); remembered = text
            try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: seconds)], ofItemAtPath: prefs)
        }
        func ctl(_ args: [String]) -> (Int32, String) {
            let command = args.prefix(2).joined(separator: " ")
            calls.append(command)
            before.removeValue(forKey: command)?()
            if gone { return (1, "no such device") }
            func value(_ name: String) -> String { args.firstIndex(of: name).map { args[$0 + 1] } ?? "" }
            let fm = FileManager.default, there = { (p: String) in Files.join(self.container, p) }
            func answer(_ j: JSON) -> (Int32, String) { try? Files.write(value("--json-output"), (["result": j] as JSON).dump()); return (0, "") }
            let mine = value("--domain-identifier") == Self.bundle && installed && !store
            switch command {
            case "info apps":
                let listed = installed && value("--bundle-id") == Self.bundle && (!store || args.contains("--include-all-apps"))
                return answer(["apps": listed ? [["bundleIdentifier": J(Self.bundle), "url": J(Self.url), "containerAccessible": .bool(!store)]] : []])
            case "info processes":
                return locked ? (1, "locked") : answer(["runningProcesses": unsaved == nil ? [] : [["executable": J(Self.url + "App"), "processIdentifier": 7]]])
            case "process terminate":
                if let text = unsaved, value("--pid") == "7" { try? Files.write(prefs, text); unsaved = nil }
                return (0, "")
            case "info files":
                if locked || !mine { return (1, "locked") }
                let all = (fm.enumerator(atPath: container)?.allObjects as? [String]) ?? [], dates = ISO8601DateFormatter()
                return answer(["files": .array(all.map { p in
                    var dir: ObjCBool = false
                    fm.fileExists(atPath: there(p), isDirectory: &dir)
                    let of = try? fm.attributesOfItem(atPath: there(p))
                    return ["relativePath": J(p), "metadata": ["size": .int((of?[.size] as? Int) ?? 0), "lastModDate": J(dates.string(from: of?[.modificationDate] as? Date ?? Date()))],
                            "resources": ["isDirectory": .bool(dir.boolValue)]]
                })])
            case "copy from":
                if locked || !mine || ((try? fm.contentsOfDirectory(atPath: there(value("--source")))) ?? ["file"]).isEmpty { return (1, "no such file") }
                do { try fm.copyItem(atPath: there(value("--source")), toPath: value("--destination")); return (0, "") } catch { return (1, "\(error)") }
            case "copy to":
                if locked || !mine || refuses { return (1, "locked") }
                let to = there(value("--destination")), from = value("--source")
                if value("--remove-existing-content") == "true" {               // as the real one: it empties the whole container, whatever the destination is
                    for entry in Files.ls(container) { try? fm.removeItem(atPath: there(entry)) }
                }
                if cutOff { return (1, "the connection was lost") }
                do {
                    try fm.createDirectory(atPath: to, withIntermediateDirectories: true)
                    for entry in Files.ls(from) { try? fm.removeItem(atPath: Files.join(to, entry)); try fm.copyItem(atPath: Files.join(from, entry), toPath: Files.join(to, entry)) }
                    return (0, "")
                } catch { return (1, "\(error)") }
            case "install app":
                if !installs { return (1, "no space left") }
                installed = true; remembered = nil; return (0, "")
            case "uninstall app":
                guard args.last == Self.bundle else { return (1, "no such app") }
                installed = false; try? fm.removeItem(atPath: container); return (0, "")
            default: return (1, "unknown \(args)")
            }
        }
    }
    private var device: Device!
    private let ipad: JSON = ["udid": "0001", "name": "My iPad"]

    override func setUpWithError() throws {
        try super.setUpWithError()
        device = try Device(Files.join(tmp, "device"))
        let real = (DeviceData.ctl, DeviceData.settle)
        DeviceData.ctl = { [device] in device!.ctl($0) }
        DeviceData.settle = 0
        try Files.write(Files.join(Config.artifacts("demo"), "DerivedData-ios-device/Build/Products/Debug-iphoneos/App.app/Info.plist"), "")
        addTeardownBlock { (DeviceData.ctl, DeviceData.settle) = real }
    }
    private func files() -> [String] { ((FileManager.default.enumerator(atPath: device.container)?.allObjects as? [String]) ?? []).filter { $0.contains(".") || $0.hasSuffix("/db") || $0.hasSuffix("/x") }.sorted() }

    func testTheDataIsBackAfterTheTestsAndTheAppReadsIt() throws {
        let before = files(), kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        XCTAssertNil(kept.putBack(ran: true))
        XCTAssertEqual(files(), before.filter { !$0.contains("Caches") }, "caches are the system's to make again"); XCTAssertTrue(Files.isDir(Files.join(device.container, "Library/Sounds")))
        XCTAssertEqual(Files.read(Files.join(device.container, "Documents/notes/a.m4a")), "my voice")
        XCTAssertEqual(device.seen, "alarm 07:00", "the system remembers the settings of the tests until the app is installed again")
        XCTAssertFalse(Files.exists(kept.folder), "nothing of it stays on the Mac")
    }

    /// The device was locked, or the app did not start: nothing goes back, and what the owner has entered in that time stays.
    func testWhereNoTestsRanNothingIsWritten() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        XCTAssertNil(kept.putBack(ran: false))
        XCTAssertFalse(device.wasChanged, "\(device.calls)"); XCTAssertFalse(Files.exists(kept.folder))
        let second = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.enter("alarm 08:00")
        XCTAssertNil(second.putBack(ran: false))
        XCTAssertEqual(device.seen, "alarm 08:00"); XCTAssertFalse(device.wasChanged, "\(device.calls)")
        XCTAssertEqual(aside("Library/Preferences/app.plist"), ["alarm 07:00"], "nobody knows who has changed it, so the copy stays, too")
    }

    /// Without the app there is no data. The tests bring theirs, and the owner would find it as their own.
    func testAnAppThatWasNotThereGoesAgain() throws {
        device.installed = false
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        XCTAssertNil(kept.putBack(ran: true)); XCTAssertFalse(device.installed)
    }

    func testNoTestsWithoutASafeCopy() throws {
        device.locked = true
        XCTAssertThrowsError(try DeviceData.keep(ipad, "com.example.app", "demo")) { e in
            XCTAssertEqual((e as? DeviceData.Refused)?.buildOnly, false); XCTAssertTrue("\(e)".contains("Unlock My iPad"), "\(e)")
        }
        device.locked = false
        try Config.set("proof.device_data_mb", .double(0.00001))
        XCTAssertThrowsError(try DeviceData.keep(ipad, "com.example.app", "demo")) { XCTAssertEqual(($0 as? DeviceData.Refused)?.buildOnly, true) }
        XCTAssertFalse(device.calls.contains("copy to"))
    }

    /// The device goes away before the data is back: the copy stays, and the next time that it is there the data goes back first.
    func testWhatCouldNotBePutBackIsPutBackLater() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        device.locked = true
        let why = try XCTUnwrap(kept.putBack(ran: true))
        XCTAssertTrue(why.contains("My iPad") && why.contains(kept.folder), why); XCTAssertTrue(Files.exists(kept.folder))
        device.locked = false
        XCTAssertNil(DeviceData.resume("0001", "com.example.app"))
        XCTAssertEqual(device.seen, "alarm 07:00"); XCTAssertFalse(Files.exists(kept.folder))
    }

    /// The device goes away in the middle: it is empty then, and the only copy is on the Mac.
    func testADeviceThatIsEmptyGetsItsDataBack() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        device.cutOff = true
        XCTAssertNotNil(kept.putBack(ran: true)); XCTAssertEqual(files(), [])
        device.cutOff = false
        XCTAssertNil(DeviceData.resume()); XCTAssertEqual(device.seen, "alarm 07:00")
    }

    /// A copy that has lost a file must not replace what is on the device.
    func testADamagedCopyReplacesNothing() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        try FileManager.default.removeItem(atPath: Files.join(kept.data, "Documents/notes/a.m4a"))
        XCTAssertNotNil(kept.putBack(ran: true)); XCTAssertFalse(device.calls.contains("copy to")); XCTAssertEqual(device.seen, "test alarm")
    }

    /// While tests run, nobody may put the data back under them, not even the scheduler of the same process.
    func testACopyInUseIsLeftAlone() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        XCTAssertTrue(try XCTUnwrap(DeviceData.resume()).contains("Other tests"))
        XCTAssertEqual(device.seen, "test alarm"); XCTAssertTrue(Files.exists(kept.folder))
        XCTAssertThrowsError(try DeviceData.keep(ipad, "com.example.app", "demo")) { XCTAssertTrue("\($0)".contains("Other tests"), "\($0)") }
        XCTAssertNil(kept.putBack(ran: true)); XCTAssertEqual(device.seen, "alarm 07:00")
    }

    func testTheOwnerHearsOfDataThatIsNotBack() throws {
        let (answer, problem) = try DeviceData.spared(ipad, "com.example.app", "demo", nil) { device.runTests(); return ("3 passed", ran: true) }
        XCTAssertEqual(answer, "3 passed"); XCTAssertNil(problem); XCTAssertEqual(device.seen, "alarm 07:00")
        XCTAssertNil(try DB.one("SELECT body FROM notifications"))
        let second = try DeviceData.spared(ipad, "com.example.app", "demo", nil) { device.runTests(); device.locked = true; return (0, ran: true) }
        XCTAssertTrue(try XCTUnwrap(second.problem).contains("Unlock My iPad"))
        XCTAssertEqual(try DB.one("SELECT body FROM notifications")?["body"].s, second.problem)
        XCTAssertThrowsError(try DeviceData.spared(ipad, "com.example.app", "demo", nil) { XCTFail("tests ran on data that is not the owner's"); return (0, ran: true) })
    }

    // -------------------------------------------------- later
    /// The process of the run is gone, and that was long ago.
    private func died(_ kept: DeviceData.Kept, _ ago: Double = 2 * 3600) throws {
        let info = Files.join(kept.folder, "kept.json")
        var j = try XCTUnwrap(JSON.parse(Files.read(info) ?? ""))
        j["ts"] = .double(now() - ago)
        try Files.write(info, j.dump())
        kept.hold = nil
    }
    /// After its tests a device is locked, is gone, takes no copy, or goes away the moment that the copy should begin.
    private static let away: [(Device, Bool) -> Void] = [{ $0.locked = $1 }, { $0.gone = $1 }, { $0.refuses = $1 }, { device, on in
        device.gone = false
        if on { device.before["copy to"] = { device.gone = true } }
    }]
    /// What the copies that were set aside have at this path.
    private func aside(_ path: String) -> [String] {
        Files.ls(DeviceData.home()).filter { $0.hasPrefix("aside-") }.compactMap { Files.read(Files.join(DeviceData.home(), $0, "data", path)) }
    }
    private func notes() throws -> String { try DB.q("SELECT body FROM notifications ORDER BY id").map { $0["body"].s }.joined(separator: "\n") }

    /// The device went away after the tests. When it is back, its owner has used the app: what they have entered is worth more than the copy.
    func testALateReturnSparesWhatTheOwnerHasEntered() throws {
        for (i, away) in (Self.away + Self.away).enumerated() {
            device.tidy = i >= Self.away.count
            let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
            device.runTests()
            away(device, true)
            XCTAssertNotNil(kept.putBack(ran: true))
            away(device, false)
            device.enter("alarm 08:0\(i)", after: 600 + Double(i) * 60)
            XCTAssertNil(DeviceData.resume("0001", "com.example.app"))
            XCTAssertEqual(device.seen, "alarm 08:0\(i)"); XCTAssertFalse(Files.exists(kept.folder))
        }
        XCTAssertEqual(aside("Library/Preferences/app.plist").sorted(), ["alarm 07:00"] + (0..<7).map { "alarm 08:0\($0)" }, "what the owner had before each run is still on the Mac")
        XCTAssertTrue(try notes().contains("aside-"))
    }

    /// Nobody has used the app since the tests, so its data goes back, no matter how late.
    func testALateReturnHasNoEndWhileNobodyUsesTheApp() throws {
        for away in Self.away {
            let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
            device.runTests()
            away(device, true)
            XCTAssertNotNil(kept.putBack(ran: true))
            away(device, false)
            try died(kept)
            XCTAssertNil(DeviceData.resume("0001", "com.example.app"))
            XCTAssertEqual(device.seen, "alarm 07:00"); XCTAssertFalse(Files.exists(kept.folder))
        }
    }

    /// A return that was cut off has emptied the app. An empty app is no choice of its owner's, so an old copy goes back, too.
    func testAnEmptiedAppGetsItsDataBackHoweverLate() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        device.cutOff = true
        XCTAssertNotNil(kept.putBack(ran: true)); XCTAssertEqual(files(), [])
        device.cutOff = false
        try died(kept, 7 * 86400)
        XCTAssertNil(DeviceData.resume()); XCTAssertEqual(device.seen, "alarm 07:00"); XCTAssertEqual(aside("Library/Preferences/app.plist"), [])
    }

    /// The owner has found the app empty and entered something. The copy goes back, and that is kept on the Mac.
    func testWhatWasEnteredInAnEmptiedAppIsNotLost() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        device.cutOff = true
        XCTAssertNotNil(kept.putBack(ran: true))
        device.cutOff = false
        device.enter("alarm 08:00")
        try died(kept)
        XCTAssertNil(DeviceData.resume()); XCTAssertEqual(device.seen, "alarm 07:00")
        XCTAssertEqual(aside("Library/Preferences/app.plist"), ["alarm 08:00"]); XCTAssertTrue(try notes().contains("aside-"))
    }

    /// The only copy is not thrown away because the studio cannot read what it had written about it.
    func testACopyThatNobodyCanReadIsKept() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        try Files.write(Files.join(kept.folder, "kept.json"), "{\"udid\": \"00")
        kept.hold = nil
        XCTAssertNil(DeviceData.resume())
        XCTAssertEqual(aside("Library/Preferences/app.plist"), ["alarm 07:00"]); XCTAssertEqual(device.seen, "test alarm")
        XCTAssertTrue(try notes().contains("aside-") && notes().contains("com.example.app"), "it is named by its folder")
    }

    /// The data is back, and only the app could not be installed again. From then on it is its owner's, and nothing is written over it.
    func testDataThatIsBackIsNotPutBackAgain() throws {
        for used in [false, true] {
            let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
            device.runTests()
            device.installs = false
            XCTAssertNotNil(kept.putBack(ran: true)); XCTAssertEqual(Files.read(device.prefs), "alarm 07:00")
            if used { device.enter("alarm 08:00") }
            device.calls = []
            if !used { XCTAssertNotNil(DeviceData.resume(), "the system still remembers the settings of the tests") }
            device.installs = true
            XCTAssertNil(DeviceData.resume())
            XCTAssertEqual(device.seen, used ? "alarm 08:00" : "alarm 07:00"); XCTAssertFalse(device.calls.contains("copy to")); XCTAssertFalse(Files.exists(kept.folder))
            XCTAssertEqual(aside("Library/Preferences/app.plist"), used ? ["alarm 07:00"] : [])
        }
    }

    /// The studio has ended in the middle of the tests. Nobody saw their end, so only what was written soon after their last line is theirs.
    func testARunThatWasCutOff() throws {
        let log = Files.join(tmp, "tests.log")
        for used in [false, true] {
            try Files.write(log, "Test Case '-[A testB]' started.\n")
            let kept = try DeviceData.keep(ipad, "com.example.app", "demo", log: log)
            device.runTests()
            if used { device.enter("alarm 08:00") }
            try died(kept)
            XCTAssertNil(DeviceData.resume("0001", "com.example.app"))
            XCTAssertEqual(device.seen, used ? "alarm 08:00" : "alarm 07:00"); XCTAssertFalse(Files.exists(kept.folder))
        }
    }

    /// xcodebuild outlives a studio that was killed. Data that goes back while its tests go on is overwritten, and then there is no copy left.
    func testNothingGoesBackWhileTestsOfAnEarlierRunGoOn() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo"), left = Process()
        left.executableURL = URL(fileURLWithPath: "/bin/sh")
        left.arguments = ["-c", "sleep 60; exit 0", "xcodebuild", "test-without-building", "-derivedDataPath", Files.join(Config.artifacts("demo"), "DerivedData-ios-device")]
        try left.run()
        defer { left.terminate() }
        device.runTests()
        try died(kept, 60)
        XCTAssertTrue(try XCTUnwrap(DeviceData.resume()).contains("Other tests")); XCTAssertEqual(device.seen, "test alarm")
        XCTAssertTrue(Files.exists(kept.folder))
    }

    // -------------------------------------------------- the copy
    /// The scheduler of another process looks for copies that were left just while this one is being made.
    func testNobodyTakesACopyThatIsBeingMade() throws {
        var other: String?
        device.before["copy from"] = { other = DeviceData.resume("0001", "com.example.app") }
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        XCTAssertTrue(try XCTUnwrap(other).contains("Other tests")); XCTAssertEqual(Files.read(Files.join(kept.data, "Library/Preferences/app.plist")), "alarm 07:00")
    }

    /// An app that runs has more than its files say.
    func testTheAppIsEndedBeforeItsDataIsCopied() throws {
        device.unsaved = "alarm 09:00"
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        XCTAssertNil(kept.putBack(ran: true)); XCTAssertEqual(device.seen, "alarm 09:00")
    }

    func testDataThatChangesWhileItIsCopiedIsCopiedAgain() throws {
        device.before["copy from"] = { [device] in device!.before["info files"] = { device!.enter("alarm 10:00") } }          // after all folders were copied
        XCTAssertEqual(Files.read(Files.join(try DeviceData.keep(ipad, "com.example.app", "demo").data, "Library/Preferences/app.plist")), "alarm 10:00")
    }

    /// Nobody can copy the data of an app from the App Store or TestFlight. It counted as absent, and was removed after the tests.
    func testAnAppFromTheStoreIsLeftAlone() throws {
        device.store = true
        XCTAssertThrowsError(try DeviceData.keep(ipad, "com.example.app", "demo")) { XCTAssertTrue("\($0)".contains("App Store") && "\($0)".contains("My iPad"), "\($0)") }
        XCTAssertFalse(device.wasChanged)
        (device.store, device.installed) = (false, false)
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        device.gone = true
        XCTAssertNotNil(kept.putBack(ran: true))
        (device.gone, device.store) = (false, true)              // the owner has it from the App Store by now
        XCTAssertNil(DeviceData.resume()); XCTAssertTrue(device.installed); XCTAssertFalse(Files.exists(kept.folder))
    }

    // -------------------------------------------------- the whole run
    /// Test the app `demo` on the device, with an xcodebuild that builds App.app with this id. Gives the result.
    private func test(building id: String = "com.example.app", during build: String = "") throws -> JSON {
        let root = try gitRepo(), work = try project(workdir: root), products = Files.join(Config.artifacts("demo"), "DerivedData-ios-device/Build/Products/Debug-iphoneos")
        try Files.write(Files.join(root, "App.xcodeproj/project.pbxproj"), "")
        try Files.write(Files.join(tmp, "Info.plist"), "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>\(id)</string></dict></plist>")
        try fakeXcode("""
            build() { \(build.isEmpty ? ":" : build); mkdir -p '\(products)/App.app'; cp '\(tmp)/Info.plist' '\(products)/App.app/'; }
            run() { printf 'test alarm' > '\(device.prefs)'; echo 'Testing started'; echo 'Executed 1 test, with 0 failures'; }
            case $1 in test) build; run;; test-without-building) run;; *) build;; esac
            """)
        return try Apple.xcode("demo", work, "ios-device", "test", device: ipad)
    }

    /// The build takes minutes, and its owner has the device in their hands.
    func testWhatIsEnteredDuringTheBuildStays() throws {
        let r = try test(during: "printf 'alarm 08:00' > '\(device.prefs)'")
        XCTAssertTrue(r["summary"].s.contains("1 passed"), r.dump()); XCTAssertEqual(device.seen, "alarm 08:00")
    }

    func testABuildThatFailsNeverReachesTheDevice() throws {
        let r = try test(during: "printf 'alarm 08:00' > '\(device.prefs)'; echo 'a.swift:1:1: error: no'; exit 65")
        XCTAssertEqual(r["result"].s, "fail"); XCTAssertTrue(r["errors"].dump().contains("a.swift"), r.dump())
        XCTAssertEqual(device.seen, "alarm 08:00"); XCTAssertEqual(device.calls, [])
        XCTAssertEqual(try DB.one("SELECT check_name c FROM evidence ORDER BY id DESC LIMIT 1")?["c"].s, "test", "the tests are what could not run")
    }

    /// The last build still had the app's earlier id.
    func testTheDataIsThatOfTheAppThatWasBuilt() throws {
        let last = Files.join(Config.artifacts("demo"), "DerivedData-ios-device/Build/Products/Debug-iphoneos/App.app/Info.plist")
        try Files.write(last, "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.example.old</string></dict></plist>")
        _ = try test(); XCTAssertEqual(device.seen, "alarm 07:00")
    }

    /// An app that got another name leaves the one with the old name beside it. The build says in which one the tests run.
    func testTheDataIsThatOfTheAppThatTheTestsRunIn() throws {
        let products = Files.join(Config.artifacts("demo"), "DerivedData-ios-device/Build/Products")
        try Files.write(Files.join(products, "Debug-iphoneos/Aaa.app/Info.plist"), "<plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>com.example.old</string></dict></plist>")
        try Files.write(Files.join(products, "App_iphoneos.xctestrun"), """
            <plist version="1.0"><dict><key>TestConfigurations</key><array><dict><key>TestTargets</key><array><dict>
            <key>TestHostPath</key><string>__TESTROOT__/Debug-iphoneos/App.app</string></dict></array></dict></array></dict></plist>
            """)
        _ = try test(); XCTAssertEqual(device.seen, "alarm 07:00")
    }
}
