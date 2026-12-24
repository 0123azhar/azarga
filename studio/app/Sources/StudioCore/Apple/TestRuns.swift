// Test runs took 40% of the agents' time in a small app (67 of 167 minutes), and most of that was no testing. xcodebuild collected diagnostics
// for 20 seconds after each run in a simulator (43 seconds instead of 22), an agent ran 190 tests to see one, one test that hung cost ten
// minutes, and the studio repeated on the same code what the agent had run a minute before.
@_spi(Internal) import SwilChainCore
import Foundation

enum TestRuns {
    /// No diagnostics: the result bundle has the failures. A test that hangs is ended after two minutes and named, and the others go on.
    static let quick = ["-collect-test-diagnostics", "never", "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "120"]
    /// The kind of evidence that a run of some tests makes. It is not among `Proof.checkKinds`, so it proves nothing about a change.
    static let some = "some-tests"
    /// A Mac with less memory checks one platform after the other.
    static let roomy: UInt64 = 16 << 30

    /// The arguments for some tests: "TimerTests, ListTests/testAdd", with or without the target in front.
    static func only(_ names: String, _ root: String, _ project: String) -> [String] {
        let wanted = names.components(separatedBy: ",").map(\.trimmed).filter { !$0.isEmpty }
        if wanted.isEmpty { return [] }
        let targets = testTargets(Files.read(Files.join(root, project, "project.pbxproj")) ?? "")
        return wanted.flatMap { name in
            (targets.isEmpty || targets.contains(String(name.prefix { $0 != "/" })) ? [name] : targets.map { "\($0)/\(name)" }).map { "-only-testing:" + $0 }
        }
    }
    private static func testTargets(_ project: String) -> [String] {
        project.components(separatedBy: "isa = PBXNativeTarget;").dropFirst().compactMap { part in
            let target = part.components(separatedBy: "\n\t\t};")[0]
            guard Rx("productType = \"com\\.apple\\.product-type\\.bundle\\.(unit-test|ui-testing)\"").test(target) else { return nil }
            return Rx("\\bname = \"?([^\";]+)\"?;").first(target)?[1]
        }
    }

    /// The last run of all tests, or the last build, in this run of the item, if it has passed on exactly the code that is there now.
    static func known(_ project: String, _ workId: Int?, _ platform: String, _ action: String) throws -> JSON? {
        guard let workId, let kind = ["macos": "mac", "ios-sim": "simulator", "ios-build": "build-only"][platform], let p = try DB.project(project),
              let since = try DB.one("SELECT MAX(started) t FROM spans WHERE work_id=? AND kind='work'", workId)?["t"].optDbl,
              let last = try DB.one("SELECT * FROM evidence WHERE work_id=? AND kind=? AND check_name=? AND ts>=? ORDER BY id DESC LIMIT 1", workId, kind, action, since),
              last["result"].s == "pass" else { return nil }
        let made = JSON.parse(last["detail"].str) ?? [:]
        guard made["code"].truthy, made["code"].s == (try? Git.tree(p["workdir"].s)), try made["xcode"].s == Apple.toolchain()["xcode"].s else { return nil }
        return last
    }

    /// The studio's check, taken over from such a run and recorded for the commit that is there now.
    static func takeOver(_ project: String, _ workId: Int, _ platform: String, _ action: String) throws -> JSON? {
        guard let e = try known(project, workId, platform, action) else { return nil }
        let id = try Apple.record(project, workId, e["kind"].s, action, e["target"].s, "pass", e["summary"].s, logPath: e["log_path"].s, sdk: e["sdk"].s, os: e["os"].s, device: e["device"].s,
                                  detail: JSON.parse(e["detail"].str) ?? [:])
        Activity.append(workId, "✓ \(e["target"].s): \(e["summary"].s.cut(120)) on exactly this code already, not repeated")
        return ["result": "pass", "summary": e["summary"], "errors": [], "blocker": "", "evidence_id": .int(id), "kind": e["kind"], "target": e["target"], "log": e["log_path"]]
    }
}
