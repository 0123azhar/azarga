// Test runs took 40% of the agents' time in a small app (67 of 167 minutes), and most of that was no testing. xcodebuild collected diagnostics
// for 20 seconds after each run in a simulator (43 seconds instead of 22), an agent ran 190 tests to see one, one test that hung cost ten
// minutes, and the studio repeated on the same code what the agent had run a minute before.
@_spi(Internal) import SwilChainCore
import Foundation

enum TestRuns {
    /// No diagnostics: the result bundle has the failures. A test that hangs is ended after `xcode_test_s` seconds (config, default 120, 0 = never)
    /// and named, and the others go on.
    static var quick: [String] {
        let limit = Config.get("xcode_test_s").optDbl ?? 120
        return ["-collect-test-diagnostics", "never"] + (limit > 0 ? ["-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "\(Int(limit))"] : [])
    }
    /// The kind of evidence that a run of some tests makes. It is not among `Proof.checkKinds`, so it proves nothing about a change.
    static let some = "some-tests"
    /// A Mac with less memory checks one platform after the other.
    static let roomy: UInt64 = 16 << 30

    /// The arguments for some tests: "TimerTests, ListTests/testAdd", with or without the target in front.
    static func only(_ names: String, _ root: String, _ project: String, _ scheme: String) -> [String] {
        // Xcode finds a function of Swift Testing only with its parentheses, and a method of XCTest also with them. A type begins with a capital.
        let wanted = names.components(separatedBy: ",").map(\.trimmed).filter { !$0.isEmpty }.map { name in
            name.contains("/") && !name.contains("(") && name.components(separatedBy: "/").last?.first?.isLowercase == true ? name + "()" : name
        }
        if wanted.isEmpty { return [] }
        let tested = schemeTargets(root, project, scheme), targets = tested.isEmpty ? testTargets(Files.read(Files.join(root, project, "project.pbxproj")) ?? "") : tested
        return wanted.flatMap { name in
            let parts = name.components(separatedBy: "/"), named = targets.contains(parts[0]), whole = named && parts.count != 2       // a class can have the name of its target
            return ((targets.isEmpty || named ? [name] : []) + (whole ? [] : targets.map { "\($0)/\(name)" })).map { "-only-testing:" + $0 }
        }
    }
    /// The targets that a shared scheme tests, itself or by its test plans. xcodebuild refuses any other, and then runs none of the tests.
    private static func schemeTargets(_ root: String, _ project: String, _ scheme: String) -> [String] {
        let text = Files.read(Files.join(root, project, "xcshareddata", "xcschemes", scheme + ".xcscheme")) ?? ""
        let listed = text.components(separatedBy: "<TestableReference").dropFirst().compactMap { part -> String? in
            let one = part.components(separatedBy: "</TestableReference>")[0]
            return Rx("^[^>]*skipped\\s*=\\s*\"YES\"").test(one) ? nil : Rx("BlueprintName\\s*=\\s*\"([^\"]+)\"").first(one)?[1]
        }
        let plans = Rx("<TestPlanReference[^>]*reference\\s*=\\s*\"container:([^\"]+)\"").all(text).flatMap { plan in
            (JSON.parse(Files.read(Files.join(root, (project as NSString).deletingLastPathComponent, plan[1])) ?? "") ?? [:])["testTargets"].arr.filter { $0["enabled"] != .bool(false) }.map { $0["target"]["name"].s }
        }
        return Set(listed + plans).sorted()
    }
    private static func testTargets(_ project: String) -> [String] {
        project.components(separatedBy: "isa = PBXNativeTarget;").dropFirst().compactMap { part in
            let target = part.components(separatedBy: "\n\t\t};")[0]
            guard Rx("productType = \"com\\.apple\\.product-type\\.bundle\\.(unit-test|ui-testing)\"").test(target) else { return nil }
            return Rx("\\bname = \"?([^\";]+)\"?;").first(target)?[1]
        }
    }

    /// The apps that the built tests run in or open. The folder of the products can also hold one from before the app got another name.
    static func apps(_ derivedData: String) -> [String] {
        let dir = Files.join(derivedData, "Build", "Products")
        let built = { (f: String) in (try? FileManager.default.attributesOfItem(atPath: f)[.modificationDate] as? Date) ?? .distantPast }
        guard let last = Files.ls(dir).filter({ $0.hasSuffix(".xctestrun") }).map({ Files.join(dir, $0) }).max(by: { built($0) < built($1) }),
              let data = FileManager.default.contents(atPath: last), let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return [] }
        func paths(_ any: Any) -> [String] {
            if let list = any as? [Any] { return list.flatMap(paths) }
            guard let d = any as? [String: Any] else { return [] }
            return ["TestHostPath", "UITargetAppPath"].compactMap { d[$0] as? String } + d.values.flatMap(paths)
        }
        return Set(paths(plist)).filter { $0.hasSuffix(".app") && !$0.hasSuffix("-Runner.app") }.map { $0.replacingOccurrences(of: "__TESTROOT__", with: dir) }.sorted()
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
