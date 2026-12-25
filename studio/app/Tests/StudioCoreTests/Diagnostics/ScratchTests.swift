// A scratch studio is made from the owner's data, so these tests are about what must not reach the owner: folders, keys, simulators.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class ScratchTests: Base {
    private var ctl: [[String]] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let (studio, runner, real) = (Scratch.studio, Simulator.runner, TrialSimulator.ctl)
        addTeardownBlock { (Scratch.studio, Simulator.runner, TrialSimulator.ctl) = (studio, runner, real) }
        Scratch.studio = { [unowned self] home, args in inHome(home) { let r = CLI.main(args); return ShResult(code: r.code, out: r.out, err: "") } }
    }

    private func inHome<T>(_ home: String, _ body: () throws -> T) rethrows -> T {
        let own = Config.gsHome()
        setenv("GAME_STUDIO_HOME", home, 1)
        defer { setenv("GAME_STUDIO_HOME", own, 1) }
        return try body()
    }

    /// Two simulators of the owner, and those that a trial makes.
    private func simulators() {
        var made: [JSON] = []
        func all() -> String {
            let own: [JSON] = [["name": "iPhone 17", "udid": "A0B1C2D3-E4F5-6789-ABCD-000000000001", "state": "Booted", "isAvailable": true, "deviceTypeIdentifier": "type.iPhone-17"],
                               ["name": "iPad Air", "udid": "A0B1C2D3-E4F5-6789-ABCD-000000000002", "state": "Shutdown", "isAvailable": true, "deviceTypeIdentifier": "type.iPad-Air"]]
            return (["devices": ["com.apple.CoreSimulator.SimRuntime.iOS-27-2": .array(own + made)]] as JSON).dump()
        }
        Simulator.runner = { _, _ in ShResult(code: 0, out: all(), err: "") }
        TrialSimulator.ctl = { [unowned self] a in
            ctl.append(a)
            if a[0] == "create" {
                made.append(["name": J(a[1]), "udid": "A0B1C2D3-E4F5-6789-ABCD-000000000009", "state": "Shutdown", "isAvailable": true, "deviceTypeIdentifier": J(a[2])])
                return ShResult(code: 0, out: "A0B1C2D3-E4F5-6789-ABCD-000000000009\n", err: "")
            }
            if a[0] == "delete" { made.removeAll { $0["udid"].s == a[1] } }
            return ShResult(code: 0, out: a[0] == "list" ? all() : "", err: "")
        }
    }

    func testACopyTouchesNothingOfTheOwner() throws {
        let repo = try gitRepo("shop"), other = try gitRepo("other")
        _ = try project("shop", workdir: repo)
        _ = try project("other", workdir: other)
        let w = try Projects.enqueue("shop", "feature", "Sell")
        try Config.set("notify.channels", ["popup"])
        try Config.set("remote.smtp_password", "hunter2-hunter2")
        try DB.kvSet(Remote.key, ["pid": .int(Int(getpid())), "tokens": ["secret": 1]])
        for pool in ["claude_sub", "codex_sub"] { try fresh(pool, 96) }

        let r = CLI.main(["scratch", "new", "shop", "--name", "Try One"])
        XCTAssertEqual(r.code, 0, r.out)
        let home = Files.join(Scratch.dir(), "try-one")
        XCTAssertTrue(r.out.contains("export GAME_STUDIO_HOME='\(home)'"), r.out)
        try inHome(home) {
            let p = try XCTUnwrap(try DB.project("shop"))
            XCTAssertEqual(p["workdir"].s, "\(home)/apps/shop")
            XCTAssertEqual(Sh.run(["git", "-C", p["workdir"].s, "remote"]).out, "")
            XCTAssertEqual(try DB.project("other")?["workdir"].s, "\(home)/apps/other")
            XCTAssertEqual(try DB.work(w)?["state"].s, "paused")
            XCTAssertEqual(Config.get("notify.channels"), ["sim"])
            XCTAssertTrue(Config.get("providers.claude.sim").truthy)
            XCTAssertEqual(Config.get("proof.device"), false, "nothing goes onto the owner's iPhone")
            XCTAssertTrue(try DB.kvGet(Remote.key).isNull, "the owner's running server is not this studio's")
            XCTAssertEqual(try DB.q("SELECT DISTINCT used_pct FROM quota").map { $0["used_pct"].dbl }, [10])
            XCTAssertTrue(try DB.kvGet("paused_all").truthy)
            XCTAssertEqual(try DB.project("other")?["state"].s, "paused")
            XCTAssertFalse((Files.read(Files.join(home, "studio", "config.json")) ?? "hunter2").contains("hunter2"))
            XCTAssertThrowsError(try Scratch.new(nil), "no scratch studio in a scratch studio")
        }
        XCTAssertEqual(try DB.project("shop")?["workdir"].s, repo)
        XCTAssertEqual(try DB.work(w)?["state"].s, "queued")
        XCTAssertEqual(Config.get("notify.channels"), ["popup"])

        XCTAssertTrue(CLI.main(["scratch"]).out.contains("try-one  shop  since"))
        XCTAssertEqual(CLI.main(["scratch", "remove", "try-one"]).out, "OK: scratch studio try-one removed\n")
        XCTAssertFalse(Files.exists(home))
        XCTAssertTrue(Files.isDir(repo))
    }

    func testASampleAppWithASimulatorOfItsOwn() throws {
        simulators()
        let r = CLI.main(["scratch", "new", "--name", "ui", "--simulator", "ipad"])
        XCTAssertEqual(r.code, 0, r.out)
        let home = Files.join(Scratch.dir(), "ui")
        XCTAssertEqual(ctl.first { $0[0] == "create" }, ["create", "Studio Trial ui", "type.iPad-Air", "com.apple.CoreSimulator.SimRuntime.iOS-27-2"])
        try inHome(home) {
            XCTAssertEqual(Config.get("apple.simulator").s, "A0B1C2D3-E4F5-6789-ABCD-000000000009")
            let p = try XCTUnwrap(try DB.project(Scratch.sample))
            XCTAssertTrue((Files.read(Files.join(p["workdir"].s, "App", "ContentView.swift")) ?? "").contains("struct ContentView"))
            XCTAssertEqual(Sh.run(["git", "-C", p["workdir"].s, "status", "--short"]).out, "")
        }
        XCTAssertEqual(CLI.main(["scratch", "remove", "ui"]).out, "OK: scratch studio ui removed, with its simulator\n")
        XCTAssertEqual(ctl.suffix(2).map { $0 }, [["shutdown", "A0B1C2D3-E4F5-6789-ABCD-000000000009"], ["delete", "A0B1C2D3-E4F5-6789-ABCD-000000000009"]])
    }

    /// The sample could not be compiled for the Mac, so work in a scratch studio never passed its checks.
    func testTheSampleCompilesForTheMac() throws {
        let file = Files.join(tmp, "ContentView.swift")
        try Files.write(file, Scratch.playground)
        let r = Sh.run(["xcrun", "swiftc", "-typecheck", "-parse-as-library", "-swift-version", "6", file], timeout: 120)
        XCTAssertEqual(r.code, 0, r.out + r.err)
    }

    /// A driver that outlived its studio made the folder again, and the name could not be used any more.
    func testRemovingEndsTheDriverFirst() throws {
        simulators()
        XCTAssertEqual(CLI.main(["scratch", "new", "--name", "ui", "--simulator", "iphone"]).code, 0)
        let p = Process()                                           // like the driver: runs until it is told to quit, and then writes its result
        try inHome(Files.join(Scratch.dir(), "ui")) {
            let dir = Files.join(SimulatorDriver.home, "io")
            try Files.mkdir(dir)
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "until ls \"$0\"/*.cmd; do sleep 0.1; done >/dev/null 2>&1; mkdir -p \"$0/run.xcresult\"", dir]
            try p.run()
            var r: JSON = ["dir": J(dir), "tests": "x"]
            StoredProcess.remember(p.processIdentifier, in: &r)
            try Files.write(Files.join(SimulatorDriver.home, "run-A0B1C2D3-E4F5-6789-ABCD-000000000009.json"), r.dump())
        }
        defer { p.terminate() }
        XCTAssertEqual(CLI.main(["scratch", "remove", "ui"]).out, "OK: scratch studio ui removed, with its simulator\n")
        XCTAssertFalse(p.isRunning)
        XCTAssertFalse(Files.exists(Files.join(Scratch.dir(), "ui")))
        XCTAssertEqual(CLI.main(["scratch", "end"]).code, 1, "only a scratch studio has something to end")
    }

    func testAFailedStartLeavesNothing() throws {
        simulators()
        Scratch.studio = { _, _ in ShResult(code: 1, out: "FAIL: no room\n", err: "") }
        let r = CLI.main(["scratch", "new", "--name", "x", "--simulator", "iphone"])
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.out.contains("no room"), r.out)
        XCTAssertEqual(ctl.last?.first, "delete")
        XCTAssertEqual(Scratch.list().count, 0)
        XCTAssertFalse(Files.exists(Files.join(Scratch.dir(), "x")))
        for bad in [["scratch", "new", "nope"], ["scratch", "remove", "nope"], ["scratch", "remove"], ["scratch", "dance"], ["scratch", "settle"], ["scratch", "new", "--simulator", "watch"]] {
            XCTAssertEqual(CLI.main(bad).code, 1, "\(bad)")
        }
    }

    func testAScratchStudioStaysWhileItsSimulatorCannotBeDeleted() throws {
        simulators()
        XCTAssertEqual(CLI.main(["scratch", "new", "--name", "ui", "--simulator", "iphone"]).code, 0)
        TrialSimulator.ctl = { _ in ShResult(code: 124, out: "", err: "timeout") }
        let r = CLI.main(["scratch", "remove", "ui"])
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.out.contains("does not answer"), r.out)
        XCTAssertEqual(Scratch.list().count, 1)
    }

    func testOnlyATrialSimulatorIsDeletedAndNobodyElseGetsIt() throws {
        simulators()
        XCTAssertThrowsError(try TrialSimulator.delete("A0B1C2D3-E4F5-6789-ABCD-000000000001"))
        XCTAssertNoThrow(try TrialSimulator.delete("gone already"))
        XCTAssertFalse(ctl.contains { $0[0] == "delete" })
        let trial: JSON = ["name": "Studio Trial iPhone", "udid": "T"], own: JSON = ["name": "iPhone 17", "udid": "A"]
        XCTAssertEqual(Apple.preferredSimulator([trial, own])?["udid"].s, "A")
        XCTAssertEqual(Apple.preferredSimulator([trial, own], "iphone")?["udid"].s, "A")
        XCTAssertEqual(Apple.preferredSimulator([trial, own], "T")?["udid"].s, "T")
        XCTAssertNil(Apple.preferredSimulator([trial]))
    }
}
