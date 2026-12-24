// `studio red` takes a change out of the owner's files, so most of these tests are about getting every byte of it back.
@_spi(Internal) import SwilChainCore
import XCTest
@testable import StudioCore

final class RedTests: Base {
    private var repo = ""

    /// A repository whose check is `sh Tests/check.sh`: it wants "2" from src/value.sh.
    override func setUpWithError() throws {
        try super.setUpWithError()
        repo = Files.join(tmp, "repo with space")
        try Files.write(Files.join(repo, "src/value.sh"), "echo 1\n")
        try Files.write(Files.join(repo, "src/gone.sh"), "echo gone\n")
        try Files.write(Files.join(repo, "Tests/check.sh"), "true\n")
        checkedGit(repo, "init", "-q")
        checkedGit(repo, "add", ".")
        checkedGit(repo, "commit", "-qm", "one")
        try Files.write(Files.join(repo, "src/value.sh"), "echo 2\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Files.join(repo, "src/value.sh"))
        try FileManager.default.removeItem(atPath: Files.join(repo, "src/gone.sh"))
        try Files.write(Files.join(repo, "src/näw.sh"), "echo new\n")
        checkedGit(repo, "add", "-N", "src/näw.sh")
        try Files.write(Files.join(repo, "Tests/check.sh"), "ls src; [ \"$(sh src/value.sh)\" = 2 ] || { echo 'error: wants 2'; exit 1; }\n")
    }

    private func state() throws -> [String] {
        try ["src/value.sh", "src/näw.sh", "src/gone.sh", "Tests/check.sh"].map { f in
            let p = Files.join(repo, f)
            return "\(f) \(Files.read(p) ?? "none") \(try Files.exists(p) ? "\(FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] ?? "")" : "")"
        }
    }

    func testATestThatFailsWithoutTheChangeIsAProof() throws {
        let before = try state()
        let r = try Red.run("sh Tests/check.sh", base: "HEAD", minutes: 1, from: repo)
        XCTAssertTrue(r.ok, r.head)
        XCTAssertEqual(r.head, "fails without the change (3 files as in HEAD, now restored), as it should")
        XCTAssertEqual(r.rows, ["error: wants 2"])
        XCTAssertEqual(try state(), before)
        XCTAssertFalse(Files.exists(Files.join(repo, ".git/studio-red")))
    }

    func testWhatTheCommandSees() throws {
        XCTAssertEqual(try Red.run("ls src; exit 1", base: "HEAD", minutes: 1, from: repo).rows.filter { $0.hasSuffix(".sh") }, ["gone.sh", "value.sh"])
        let same = try Red.run("true", base: "HEAD", minutes: 1, from: repo)
        XCTAssertFalse(same.ok)
        XCTAssertTrue(same.head.hasPrefix("the command also passes without the change"), same.head)
        let broken = try Red.run("echo \"a.swift:1: error: cannot find 'x' in scope\"; exit 1", base: "HEAD", minutes: 1, from: repo)
        XCTAssertFalse(broken.ok)
        XCTAssertTrue(broken.head.hasPrefix("does not build"), broken.head)
    }

    func testAKilledRunIsPutBackByTheNextOne() throws {
        let before = try state(), kept = Files.join(repo, ".git/studio-red")
        try Files.write(Files.join(kept, "files/src/value.sh"), "echo 2\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Files.join(kept, "files/src/value.sh"))
        try Files.write(Files.join(kept, "list.json"), #"["src/value.sh", "src/gone.sh"]"#)
        try Files.write(Files.join(repo, "src/value.sh"), "echo 1\n")
        try Files.write(Files.join(repo, "src/gone.sh"), "echo gone\n")
        XCTAssertTrue(try Red.run("sh Tests/check.sh", base: "HEAD", minutes: 1, from: repo).ok)
        XCTAssertEqual(try state(), before)
    }

    func testAgainstABranch() throws {
        checkedGit(repo, "checkout", "-qb", "work")
        checkedGit(repo, "add", ".")
        checkedGit(repo, "commit", "-qm", "two")
        XCTAssertThrowsError(try Red.run("true", base: "HEAD", minutes: 1, from: repo))
        XCTAssertTrue(try Red.run("sh ../Tests/check.sh || cd .. && sh Tests/check.sh", base: "HEAD~1", minutes: 1, from: Files.join(repo, "src")).ok)
        XCTAssertEqual(Sh.run(["git", "-C", repo, "status", "--short"]).out, "")
    }

    func testTestsAndTextsStay() {
        for f in ["Sources/A.swift", "src/latest.py", "app/contest.ts", "check.sh"] { XCTAssertTrue(Red.isSource(f), f) }
        for f in ["Tests/A/B.swift", "tests/test_a.py", "a/test_a.py", "a/b_test.go", "a.test.ts", "PomodoroTests/A.swift", "ShopTests.swift", "README.md", "docs/a.swift", "Package.resolved"] {
            XCTAssertFalse(Red.isSource(f), f)
        }
    }
}
