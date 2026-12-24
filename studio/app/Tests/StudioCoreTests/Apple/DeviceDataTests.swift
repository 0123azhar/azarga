// The owner's data in an app outlives the tests that run inside it on their iPhone or iPad.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class DeviceDataTests: GitEnvBase {
    /// A device as devicectl shows it: a folder for the app's container, and settings that the system remembers until the app is installed again.
    private final class Device {
        let container: String, tmp: String
        var installed = true, locked = false, cutOff = false, remembered: String?, calls: [String] = [], tests: (() -> Void)?
        var prefs: String { Files.join(container, "Library/Preferences/app.plist") }
        /// What the app would read now.
        var seen: String? { remembered ?? Files.read(prefs) }

        init(_ tmp: String) throws {
            (self.tmp, container) = (tmp, Files.join(tmp, "container"))
            for (path, text) in [("Library/Preferences/app.plist", "alarm 07:00"), ("Documents/notes/a.m4a", "my voice"), ("Library/Caches/x", "cache"), ("Library/Application Support/db", "rows")] {
                try Files.write(Files.join(container, path), text)
            }
            try FileManager.default.createDirectory(atPath: Files.join(container, "Library/Sounds"), withIntermediateDirectories: true)
        }
        /// Tests inside the app: they write settings, record into an empty folder, delete a note and add a folder of their own.
        func runTests() {
            installed = true
            try? Files.write(prefs, "test alarm"); remembered = "test alarm"
            try? Files.write(Files.join(container, "Library/Sounds/test.caf"), "t"); try? Files.write(Files.join(container, "Library/New/x"), "x")
            try? FileManager.default.removeItem(atPath: Files.join(container, "Documents/notes/a.m4a"))
        }
        func ctl(_ args: [String]) -> (Int32, String) {
            calls.append(args.prefix(2).joined(separator: " "))
            func value(_ name: String) -> String { args.firstIndex(of: name).map { args[$0 + 1] } ?? "" }
            let fm = FileManager.default, there = { (p: String) in Files.join(self.container, p) }
            func answer(_ j: JSON) -> (Int32, String) { try? Files.write(value("--json-output"), (["result": j] as JSON).dump()); return (0, "") }
            switch args.prefix(2).joined(separator: " ") {
            case "info apps": return answer(["apps": installed ? [["bundleIdentifier": "com.example.app"]] : []])
            case "info files":
                if locked { return (1, "locked") }
                let all = (fm.enumerator(atPath: container)?.allObjects as? [String]) ?? []
                return answer(["files": .array(all.map { p in
                    var dir: ObjCBool = false
                    fm.fileExists(atPath: there(p), isDirectory: &dir)
                    return ["relativePath": J(p), "metadata": ["size": .int((try? fm.attributesOfItem(atPath: there(p))[.size] as? Int) ?? 0)], "resources": ["isDirectory": .bool(dir.boolValue)]]
                })])
            case "copy from":
                if locked || ((try? fm.contentsOfDirectory(atPath: there(value("--source")))) ?? ["file"]).isEmpty { return (1, "no such file") }
                do { try fm.copyItem(atPath: there(value("--source")), toPath: value("--destination")); return (0, "") } catch { return (1, "\(error)") }
            case "copy to":
                if locked { return (1, "locked") }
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
            case "install app": installed = true; remembered = nil; return (0, "")
            case "uninstall app": installed = false; try? fm.removeItem(atPath: container); return (0, "")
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

    func testABuildThatFailedTouchesNothing() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.calls = []
        XCTAssertNil(kept.putBack(ran: false))
        XCTAssertFalse(device.calls.contains("copy to") || device.calls.contains("install app"), "\(device.calls)"); XCTAssertFalse(Files.exists(kept.folder))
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
            XCTAssertEqual((e as? DeviceData.Refused)?.tooLarge, false); XCTAssertTrue("\(e)".contains("Unlock My iPad"), "\(e)")
        }
        device.locked = false
        try Config.set("proof.device_data_mb", .double(0.00001))
        XCTAssertThrowsError(try DeviceData.keep(ipad, "com.example.app", "demo")) { XCTAssertEqual(($0 as? DeviceData.Refused)?.tooLarge, true) }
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

    /// Long after a run that was cut off the owner may have entered new data: the old copy must not replace it.
    func testAnOldCopyIsSetAside() throws {
        let kept = try DeviceData.keep(ipad, "com.example.app", "demo")
        device.runTests()
        let info = Files.join(kept.folder, "kept.json")
        var j = try XCTUnwrap(JSON.parse(Files.read(info) ?? ""))
        (j["ts"], j["pid"]) = (.double(now() - 2 * 3600), 0)               // the process of that run is gone
        try Files.write(info, j.dump())
        DeviceData.resume("0001", "com.example.app")
        XCTAssertEqual(device.seen, "test alarm"); XCTAssertFalse(Files.exists(kept.folder))
        let note = try XCTUnwrap(DB.one("SELECT body FROM notifications ORDER BY id DESC LIMIT 1"))["body"].s
        XCTAssertTrue(note.contains("My iPad") && note.contains("device-data"), note)
        let again = try DeviceData.keep(ipad, "com.example.app", "demo")
        XCTAssertEqual(Files.read(Files.join(again.folder, "data/Library/Preferences/app.plist")), "test alarm")
    }
}
