// Git operations the studio runs on app repositories.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class GitRevertTests: Base {
    func testRevertIsLiteralAndHandlesStagedAndRenamed() throws {
        let repo = try gitRepo()
        for f in ["A*.md", "Ab.md", "old.txt"] { try "x".write(toFile: Files.join(repo, f), atomically: true, encoding: .utf8) }
        _ = Sh.run(["git", "-C", repo, "add", "."])
        _ = Sh.run(["git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "files"])
        try "y".write(toFile: Files.join(repo, "A*.md"), atomically: true, encoding: .utf8)
        try "y".write(toFile: Files.join(repo, "Ab.md"), atomically: true, encoding: .utf8)
        _ = Sh.run(["git", "-C", repo, "mv", "old.txt", "new.txt"])
        try "n".write(toFile: Files.join(repo, "staged.txt"), atomically: true, encoding: .utf8)
        _ = Sh.run(["git", "-C", repo, "add", "staged.txt"])
        XCTAssertEqual(Set(Git.changed(repo)), ["A*.md", "Ab.md", "new.txt", "old.txt", "staged.txt"])
        Git.revert(repo, ["A*.md", "new.txt", "old.txt", "staged.txt"])
        XCTAssertEqual(Git.changed(repo), ["Ab.md"])                                  // the glob-like name touched only itself
    }

    func testASnapshotHoldsWhatGitWouldCommitAndTouchesNothing() throws {
        let repo = try gitRepo(), index = Files.join(repo, ".git/index"), before = Date(timeIntervalSinceNow: -100)
        func put(_ name: String, _ text: String, at date: Date? = nil) throws {
            let f = Files.join(repo, name)
            try text.write(toFile: f, atomically: false, encoding: .utf8)
            if let date { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: f) }
        }
        try put("a.txt", "1", at: before); try put("local.cfg", "example"); try put("unused.cfg", "example"); try put(".gitignore", "ignored.txt\n")
        checkedGit(repo, "add", "-A"); checkedGit(repo, "commit", "-qm", "files")
        checkedGit(repo, "update-index", "--assume-unchanged", "local.cfg"); checkedGit(repo, "update-index", "--skip-worktree", "unused.cfg")
        try put("local.cfg", "secret")                                                 // the owner told git to leave these two alone
        try FileManager.default.removeItem(atPath: Files.join(repo, "unused.cfg"))
        try put("staged.txt", "s"); checkedGit(repo, "add", "staged.txt")
        try put("ignored.txt", "i"); checkedGit(repo, "add", "-f", "ignored.txt")
        try put("new.txt", "n")
        // An edit within the second in which git wrote its index, with the same size: only the time of the index gives it away.
        try FileManager.default.setAttributes([.modificationDate: before], ofItemAtPath: index)
        try put("a.txt", "2", at: before)
        let head = Git.head(repo), saved = try Git.snapshot(repo, "saved", try Git.tree(repo))
        let files = ["a.txt", "staged.txt", "ignored.txt", "new.txt", "unused.cfg", "local.cfg"]
        XCTAssertEqual(files.map { Git.run(repo, "show", "\(saved):\($0)") }, ["2", "s", "i", "n", "example", "example"])
        let everything = try Git.tree(repo, everything: true)
        XCTAssertEqual(files.map { Git.run(repo, "show", "\(everything):\($0)") }, ["2", "s", "i", "n", "example", "secret"])
        XCTAssertEqual(Git.head(repo), head)
        XCTAssertEqual(Set(Git.changed(repo)), ["a.txt", "staged.txt", "ignored.txt", "new.txt"])
        XCTAssertEqual(Git.run(repo, "diff", "--cached", "--name-only").lines, ["ignored.txt", "staged.txt"])     // the owner's index is as it was
        XCTAssertEqual(Git.names(repo, "ls-files", "-v").filter { !$0.hasPrefix("H") }, ["h local.cfg", "S unused.cfg"])
    }

    func testATreeTakesSomePathsFromAnotherOne() throws {
        let repo = try gitRepo()
        func put(_ name: String, _ text: String) throws { try Files.write(Files.join(repo, name), text) }
        try put("A*.md", "1"); try put("Ab.md", "1"); try put("dir/in.txt", "1"); try put("gone.txt", "1")
        let old = try Git.tree(repo)
        try put("A*.md", "2"); try put("Ab.md", "2"); try put("Übersicht.txt", "2")
        for f in ["dir", "gone.txt"] { try FileManager.default.removeItem(atPath: Files.join(repo, f)) }
        try put("dir", "a file now")
        let new = try Git.tree(repo)
        XCTAssertEqual(try Git.tree(repo, new, ["A*.md", "dir", "dir/in.txt", "gone.txt", "Übersicht.txt", "nowhere.txt"], from: old), try {       // Ab.md stays as it is in `new`
            try put("A*.md", "1"); try put("gone.txt", "1")
            for f in ["dir", "Übersicht.txt"] { try FileManager.default.removeItem(atPath: Files.join(repo, f)) }
            try put("dir/in.txt", "1")
            return try Git.tree(repo)
        }())
        XCTAssertEqual(try Git.tree(repo, Git.snapshot(repo, "new", new), ["Ab.txt"], from: old), new)
    }
}
