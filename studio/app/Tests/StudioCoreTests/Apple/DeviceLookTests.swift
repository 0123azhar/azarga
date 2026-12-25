// `studio device`: what is on the connected iPhones and iPads.
@_spi(Internal) import SwilChainCore
import AVFoundation
import XCTest
@testable import StudioCore

final class DeviceLookTests: WorkflowBase {
    private var asked: [[String]] = []
    private var sound = Data()

    override func setUpWithError() throws {
        try super.setUpWithError()
        let (ctl, viewers) = (DeviceData.ctl, DeviceLook.viewers)
        addTeardownBlock { (DeviceData.ctl, DeviceLook.viewers) = (ctl, viewers) }
        DeviceLook.viewers = { ["Device Hub"] }
        func device(_ name: String, _ type: String, _ ready: Bool = true) -> JSON {
            ["name": J(name), "udid": J("id-" + name), "type": J(type), "model": J(type), "os": "27.2", "transport": "wired", "paired": true, "available": .bool(ready), "dev_mode": true, "state": J(ready ? "connected" : "disconnected")]
        }
        let phone = device("Phone", "iPhone").merging(["displays": [["name": "Wireless"]]])
        try DB.kvSet("sim_devices", .array([phone, device("Pad", "iPad"), device("Old", "iPhone", false)]))
        DeviceData.ctl = { [unowned self] args in
            asked.append(args)
            func after(_ k: String) -> String { args.firstIndex(of: k).map { args[$0 + 1] } ?? "" }
            guard after("--device") == "id-Phone" else { return (1, "ERROR: locked") }
            if args.starts(with: ["info", "apps"]) {
                try? Files.write(after("--json-output"), (["result": ["apps": [["bundleIdentifier": "com.example.shop", "url": "file:///private/var/containers/Bundle/Application/1/Shop.app/"]]]] as JSON).dump())
                return (0, "")
            }
            if args.contains("systemCrashLogs"), args.starts(with: ["info", "files"]) {
                let files: [JSON] = ["Shop-2026-01-01-000000.ips", "Other-2026-01-01-000000.ips"].map { ["name": J($0), "relativePath": J($0), "metadata": ["lastModDate": J(ISO8601DateFormatter().string(from: Date()))]] }
                try? Files.write(after("--json-output"), (["result": ["files": .array(files)]] as JSON).dump())
                return (0, "")
            }
            if args.starts(with: ["info", "files"]) {
                let files: [JSON] = [("Library/Sounds/old.m4a", 10, "01"), ("Library/Sounds/new.m4a", 28, "02"), ("Library/Caches/x", 5, "03")].map {
                    ["relativePath": J($0.0), "metadata": ["size": .int($0.1), "lastModDate": J("2026-01-\($0.2)T00:00:00.000Z")], "resources": [:]]
                }
                try? Files.write(after("--json-output"), (["result": ["files": .array(files)]] as JSON).dump())
                return (0, "")
            }
            guard args.starts(with: ["copy", "from"]), after("--source") == "Library/Sounds/new.m4a" else { return (1, "ERROR: no such file") }
            try? sound.write(to: URL(fileURLWithPath: after("--destination")))
            return (0, "")
        }
    }
    private func run(_ args: String...) -> (code: Int32, out: String) { let r = CLI.main(["device"] + args); return (r.code, r.out) }

    func testAloneItSaysHowTheDevicesStand() {
        let r = run().out
        XCTAssertTrue(r.contains("Phone: iPhone, OS 27.2, wired, ready\n  its screen is shown on a Mac (open on this one: Device Hub): apps on it record silence"), r)
        XCTAssertTrue(r.contains("Pad: iPad, OS 27.2, wired, ready\nOld: "), r)
        XCTAssertTrue(r.contains("not ready: Unlock Old"), r)
    }

    // A feature was planned around Apple's language model, and none of the owner's devices has it.
    func testItSaysWhichDevicesHaveNoLanguageModel() throws {
        for (product, has) in [("iPhone14,2", false), ("iPhone15,4", false), ("iPhone16,1", true), ("iPhone17,3", true), ("iPad13,18", false), ("iPad13,16", true),
                               ("iPad14,1", false), ("iPad14,3", true), ("iPad15,7", false), ("iPad16,1", true)] {
            XCTAssertEqual(DeviceLook.languageModel(product), has, product)
        }
        for unknown in ["", "iPad", "Watch7,1", "iPhone99999999999999999999,1"] { XCTAssertNil(DeviceLook.languageModel(unknown), unknown) }
        let old = try DB.kvGet("sim_devices").arr[1].merging(["product": "iPad13,18"])
        try DB.kvSet("sim_devices", .array([old]))
        XCTAssertTrue(run().out.contains("Pad: iPad, OS 27.2, wired, ready\n  cannot run Apple's on-device language model"), run().out)
    }

    func testFilesOfAnAppNewestFirst() {
        let r = run("files", "com.example.app")
        XCTAssertEqual(r.code, 0)
        XCTAssertTrue(r.out.contains("Phone: 2 files"), r.out)
        XCTAssertTrue(r.out.contains("Pad: the app's files cannot be read"), r.out)
        let new = r.out.range(of: "new.m4a  28 bytes"), old = r.out.range(of: "old.m4a")
        XCTAssertTrue(new != nil && old != nil && new!.lowerBound < old!.lowerBound, r.out)
        XCTAssertFalse(run("files", "com.example.app", "NEW", "--device", "phone").out.contains("old.m4a"))
        XCTAssertEqual(run("files", "com.example.app", "--device", "Old").code, 1, "it is not ready")
        XCTAssertEqual(run("files", "unknown").code, 1)
        XCTAssertEqual(run("files").code, 1)
        XCTAssertFalse(asked.contains { $0.contains("terminate") || $0.contains("to") }, "nothing is changed on a device")
    }

    // A take of silence is a file with a length, too; the finding that took an hour was 22 ms of nothing.
    func testAFetchedSoundSaysHowLongAndLoudItIs() throws {
        for (level, says) in [(Float(0.5), "sound, 0.50 s, loudest -6 dB"), (0, "sound, 0.50 s, silent")] {
            let f = Files.join(tmp, "a.wav"), format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!, b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4000)!
            b.frameLength = 4000
            for i in 0..<4000 { b.floatChannelData![0][i] = i % 2 == 0 ? level : -level }
            try { try AVAudioFile(forWriting: URL(fileURLWithPath: f), settings: format.settings).write(from: b) }()
            XCTAssertTrue(DeviceLook.sound(f).hasPrefix(says), DeviceLook.sound(f))
        }
        sound = Data(repeating: 0, count: 28)
        let r = run("fetch", "com.example.app", "Library/Sounds/new.m4a", "--device", "Phone", "--save", tmp)
        XCTAssertTrue(r.out.contains("no sound that can be opened"), r.out)
        XCTAssertEqual(run("fetch", "com.example.app", "Library/Sounds/new.m4a", "--save", tmp).code, 1, "two devices are ready: which one?")
        XCTAssertEqual(run("fetch", "com.example.app", "Library/gone", "--device", "Phone", "--save", tmp).code, 1)
    }

    /// A crash report has the name of the program, not of the bundle; and "none" is only for who could look.
    func testCrashReports() {
        let phone = run("crashes", "com.example.shop", "--device", "Phone"), all = run("crashes", "com.example.shop")
        XCTAssertEqual(phone.code, 0, phone.out)
        XCTAssertTrue(phone.out.contains("Phone: crash report Shop-2026"), phone.out)
        XCTAssertEqual(all.code, 1, all.out)
        XCTAssertTrue(all.out.contains("Pad: nobody can tell"), all.out)
    }

    func testASecretIsHiddenByItsName() throws {
        let plist = Files.join(tmp, "s.plist"), text = Files.join(tmp, "s.json"), cut = Files.join(tmp, "s.txt")
        (["password": "hunter2", "account": ["refreshToken": "8f3c11", "name": "Ann"], "box": Data("{\"apiKey\": \"zz9\"}".utf8), "on": true, "volume": 0.5] as NSDictionary).write(toFile: plist, atomically: true)
        let said = DeviceLook.describe(plist).joined(separator: "\n")
        for secret in ["hunter2", "8f3c11", "zz9"] { XCTAssertFalse(said.contains(secret), said) }
        for kept in ["Ann", "on = true", "volume = 0.5"] { XCTAssertTrue(said.contains(kept), said) }
        try Files.write(text, "{\"password\": \"hunter2\", \"n\": 1}")
        XCTAssertFalse(DeviceLook.describe(text).joined().contains("hunter2"))
        try Files.write(cut, String(repeating: "a", count: 3999) + "ü and more")
        XCTAssertEqual(DeviceLook.describe(cut).first, "4010 bytes", "the cut falls into a letter")
    }

    func testOtherFiles() throws {
        let plist = Files.join(tmp, "a.plist"), text = Files.join(tmp, "a.json")
        (["alarms": Data("[{\"on\": true}]".utf8), "count": 2] as NSDictionary).write(toFile: plist, atomically: true)
        XCTAssertEqual(DeviceLook.describe(plist), ["alarms = [{\"on\":true}]", "count = 2"])
        try Files.write(text, "{\n}")
        XCTAssertEqual(DeviceLook.describe(text), ["3 bytes", "{", "}"])
    }
}
