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

    /// What a killed run leaves: the command itself copies the folder that holds the kept files, and afterwards it is put back.
    private func killARun() throws {
        _ = try Red.run("cp -R .git/studio-red ../left; cp -R src ../src", base: "HEAD", minutes: 1, from: repo)
        try FileManager.default.moveItem(atPath: Files.join(tmp, "left"), toPath: Files.join(repo, ".git/studio-red"))
        try FileManager.default.removeItem(atPath: Files.join(repo, "src"))
        try FileManager.default.moveItem(atPath: Files.join(tmp, "src"), toPath: Files.join(repo, "src"))
    }

    func testAKilledRunIsPutBackByTheNextOne() throws {
        let before = try state()
        try killARun()
        XCTAssertNotEqual(try state(), before)
        XCTAssertTrue(try Red.run("sh Tests/check.sh", base: "HEAD", minutes: 1, from: repo).ok)
        XCTAssertEqual(try state(), before)
    }

    // Somebody found the old files, and went on working on them.
    func testNewerWorkIsNeverOverwritten() throws {
        try killARun()
        try Files.write(Files.join(repo, "src/value.sh"), "echo 2 and an hour of work\n")
        XCTAssertThrowsError(try Red.run("true", base: "HEAD", minutes: 1, from: repo)) { XCTAssertTrue("\($0)".contains("since then somebody worked on src/value.sh"), "\($0)") }
        XCTAssertEqual(Files.read(Files.join(repo, "src/value.sh")), "echo 2 and an hour of work\n")
        XCTAssertEqual(Files.read(Files.join(repo, ".git/studio-red/new/src/value.sh")), "echo 2\n")
    }

    // A manifest goes back with its lockfile, and what the command does to a lockfile is undone.
    func testLockfiles() throws {
        for f in ["Package.swift", "Package.resolved", "web/yarn.lock"] { try Files.write(Files.join(repo, f), "one\n") }
        checkedGit(repo, "add", ".")
        checkedGit(repo, "commit", "-qm", "locks")
        for f in ["Package.swift", "Package.resolved"] { try Files.write(Files.join(repo, f), "two\n") }
        let r = try Red.run("cat Package.swift Package.resolved | sed 's/^/failed /'; echo x > Package.resolved; rm web/yarn.lock; exit 1", base: "HEAD", minutes: 1, from: repo)
        XCTAssertEqual(r.rows, ["failed one", "failed one"])
        XCTAssertEqual(["Package.swift", "Package.resolved", "web/yarn.lock"].map { Files.read(Files.join(repo, $0)) }, ["two\n", "two\n", "one\n"])
    }

    func testOnlyOneAtATime() throws {
        let lock = open(Files.join(repo, ".git/studio-red.lock"), O_CREAT | O_RDWR, 0o600)
        XCTAssertEqual(flock(lock, LOCK_EX), 0)
        XCTAssertThrowsError(try Red.run("true", base: "HEAD", minutes: 1, from: repo)) { XCTAssertTrue("\($0)".contains("another studio red"), "\($0)") }
        close(lock)
        XCTAssertNoThrow(try Red.run("true", base: "HEAD", minutes: 1, from: repo))
    }

    // No proof: it never ran, never ended, or was stopped. The files are back each time.
    func testACommandThatDidNotRunIsNoProof() throws {
        let before = try state()
        for (command, minutes, says) in [("swfit test", 1.0, "could not be run"), ("sleep 20", 0.02, "took longer than")] {
            let r = try Red.run(command, base: "HEAD", minutes: minutes, from: repo)
            XCTAssertFalse(r.ok, command)
            XCTAssertTrue(r.head.contains(says), r.head)
        }
        let stop = Sh.CancellationToken(), started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { stop.cancel() }
        let r = try Red.run("sleep 20", base: "HEAD", minutes: 1, from: repo, stop: stop)
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.head, "stopped; the files are restored")
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
        XCTAssertEqual(try state(), before)
    }

    func testLinksAndSubmodulesStay() throws {
        try Files.write(Files.join(repo, "src/one.sh"), "one\n")
        try FileManager.default.createSymbolicLink(atPath: Files.join(repo, "src/current"), withDestinationPath: "one.sh")
        checkedGit(repo, "add", ".")
        checkedGit(repo, "commit", "-qm", "a link")
        try Files.write(Files.join(repo, "src/two.sh"), "precious\n")
        try FileManager.default.removeItem(atPath: Files.join(repo, "src/current"))
        try FileManager.default.createSymbolicLink(atPath: Files.join(repo, "src/current"), withDestinationPath: "two.sh")
        let r = try Red.run("cat src/current; exit 1", base: "HEAD", minutes: 1, from: repo)
        XCTAssertTrue(r.rows.first?.hasSuffix(": src/current") == true, "\(r.rows)")
        XCTAssertEqual(Files.read(Files.join(repo, "src/two.sh")), "precious\n")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: Files.join(repo, "src/current")), "two.sh")
    }

    // `git mv` of a folder: the old one is made again for the run and is gone after it.
    func testAMovedFolder() throws {
        checkedGit(repo, "add", ".")
        checkedGit(repo, "commit", "-qm", "two")
        try Files.write(Files.join(repo, "old/deep/a.bin"), "x")
        try Data([0, 255, 254, 10, 13]).write(to: URL(fileURLWithPath: Files.join(repo, "old/deep/a.bin")))
        checkedGit(repo, "add", ".")
        checkedGit(repo, "commit", "-qm", "three")
        checkedGit(repo, "mv", "old", "young")
        let r = try Red.run("ls -d old/deep/a.bin young/deep/a.bin; cmp old/deep/a.bin <(printf '\\000\\377\\376\\n\\r') && echo same failed; exit 1", base: "HEAD", minutes: 1, from: repo)
        XCTAssertEqual(r.rows.last, "same failed", "\(r)")
        XCTAssertFalse(Files.exists(Files.join(repo, "old")))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: Files.join(repo, "young/deep/a.bin"))), Data([0, 255, 254, 10, 13]))
    }

    func testAgainstABranch() throws {
        checkedGit(repo, "checkout", "-qb", "work")
        checkedGit(repo, "add", ".")
        checkedGit(repo, "commit", "-qm", "two")
        XCTAssertThrowsError(try Red.run("true", base: "HEAD", minutes: 1, from: repo))
        // The base went on, too: that is not part of the branch's change.
        checkedGit(repo, "checkout", "-q", "main")
        try Files.write(Files.join(repo, "src/other.sh"), "echo other\n")
        checkedGit(repo, "add", ".")
        checkedGit(repo, "commit", "-qm", "main goes on")
        checkedGit(repo, "checkout", "-q", "work")
        XCTAssertEqual(try Red.run("ls src/other.sh || echo failed: no other; exit 1", base: "main", minutes: 1, from: repo).rows.last, "failed: no other")
        XCTAssertTrue(try Red.run("sh ../Tests/check.sh || cd .. && sh Tests/check.sh", base: "HEAD~1", minutes: 1, from: Files.join(repo, "src")).ok)
        XCTAssertEqual(Sh.run(["git", "-C", repo, "status", "--short"]).out, "")
    }

    func testTestsAndTextsStay() {
        for f in ["Sources/A.swift", "src/latest.py", "app/contest.ts", "check.sh"] { XCTAssertTrue(Red.isSource(f), f) }
        for f in ["Tests/A/B.swift", "tests/test_a.py", "a/test_a.py", "a/b_test.go", "a.test.ts", "PomodoroTests/A.swift", "ShopTests.swift", "README.md", "docs/a.swift", "yarn.lock"] {
            XCTAssertFalse(Red.isSource(f), f)
        }
    }
}
