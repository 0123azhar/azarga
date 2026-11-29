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
}
