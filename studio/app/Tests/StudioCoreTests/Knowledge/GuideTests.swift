// The guide: catalogue completeness, the `studio` search scope staying in sync, and the Knowledge settings.
import Foundation
import XCTest
@testable import StudioCore

final class GuideTests: Base {
    /// Adding a CLI command or owner tool without a guide entry (or leaving a removed name behind) fails here.
    func testCatalogueCoversEveryCommandAndOwnerTool() {
        let d = Guide.drift()
        XCTAssertEqual(d.missing, [], "add these to Guide.catalogue")
        XCTAssertEqual(d.unknown, [], "these no longer exist; remove them from Guide.catalogue")
        XCTAssertEqual(Set(Guide.catalogue.map(\.id)).count, Guide.catalogue.count)
    }

    func testEveryCapabilityHasOneLine() {
        XCTAssertEqual(Set(Guide.lines.keys), Set(Guide.catalogue.map(\.id)))
        for (id, l) in Guide.lines { XCTAssertLessThanOrEqual(l.line.count, 75, id); XCTAssertTrue(l.line.hasSuffix("."), id); XCTAssertFalse(l.icon.isEmpty, id) }
        XCTAssertEqual(Guide.stations.filter { s in !Guide.catalogue.contains { $0.id == s.more } }.map(\.id), [])
    }

    /// Questions as people ask them, and the entry that has to come first.
    func testAQuestionFindsItsEntryWhileItIsTyped() {
        for (asked, id) in [("When does my limit reset?", "usage"), ("how do I undo a change", "restore"), ("connect cursor", "connections"), ("put my app on TestFlight", "apple"), ("which model reviews the code", "specialists"),
                            ("get a push on my phone", "phone"), ("something keeps failing", "debug"), ("git issue to pull request", "factory"), ("bring in an existing app", "apps"), ("can I try it without an account", "demo"), ("pau", "work"), ("set_preference", "prefs")] {
            XCTAssertEqual(Guide.find(asked).first, id, "\(asked): \(Guide.find(asked))")
        }
        for nothing in ["", "   ", "how do I", "zeppelin", "?!", String(repeating: "x", count: 60_000)] { XCTAssertEqual(Guide.find(nothing), [], String(nothing.prefix(20))) }
        XCTAssertLessThanOrEqual(Guide.find("app").count, 5)
    }

    /// Where items stand is where the owner finds them: an item that waits for a check stands at "Your check", whatever step it was in.
    func testThePathShowsWhereItemsStand() throws {
        _ = try project("demo")
        for (id, state, stage) in [(201, "queued", ""), (202, "running", "debug"), (203, "waiting_approval", "package"), (204, "done", "qa"), (205, "blocked", "qa"), (206, "cancelled", "build")] {
            try DB.x("INSERT INTO work(id,project,title,state,stage) VALUES(?,'demo','t',?,?)", id, state, stage)
        }
        for (work, step) in [(202, "build"), (202, "debug"), (202, "debug"), (204, "build"), (204, "qa")] { try DB.x("INSERT INTO spans(work_id,kind,name,started) VALUES(?,'step',?,1)", work, step) }
        let p = try Guide.path(), at = Dictionary(uniqueKeysWithValues: p["stations"].arr.map { ($0["id"].s, $0) })
        XCTAssertEqual(p["back"].int, 2); XCTAssertEqual(at["build"]?["n"].int, 2); XCTAssertEqual(at["review"]?["n"].int, 1)
        XCTAssertEqual(at.mapValues { $0["now"].arr.map { $0["work"].int }.filter { $0 > 200 } }.filter { !$0.value.isEmpty }, ["describe": [201], "build": [202], "you": [203], "review": [205]])
    }

    func testAManualIsCutAtItsHeadings() {
        let s = Guide.sections("# Name\n\nFirst.\n\n## One\ntext\n```sh\n## no heading\n```\n## Two\n")
        XCTAssertEqual(s.title, "Name"); XCTAssertEqual(s.parts.map(\.title), ["", "One", "Two"]); XCTAssertEqual(s.parts[1].text, "text\n```sh\n## no heading\n```")
    }

    func testSyncIndexesOnceAndFollowsChanges() throws {
        let first = try Guide.sync()
        XCTAssertTrue(first["changed"].truthy)
        XCTAssertGreaterThanOrEqual(first["documents"].int, Guide.catalogue.count)
        XCTAssertFalse(try Guide.sync()["changed"].truthy)                       // same fingerprint: nothing re-indexed
        // An entry that is no longer generated disappears from the index, and a stale fingerprint triggers the re-index.
        try Rag.ingestText(Guide.scope, "guide:gone", "# Gone\n\nAn old capability about zeppelins.", "guide")
        try DB.kvSet("guide.sync", ["fingerprint": "old"])
        XCTAssertTrue(try Guide.search("zeppelins").isEmpty)
        // A new embedding model changes the fingerprint and embeds the passages.
        Embed.override = ConceptEmbedder()
        defer { Embed.override = nil }
        XCTAssertTrue(try Guide.sync()["changed"].truthy)
        XCTAssertGreaterThan(try DB.one("SELECT COUNT(*) n FROM rag_vec v JOIN rag_docs d ON d.id=v.doc_id WHERE d.scope='studio' AND v.model='concept-1'")?["n"].int ?? 0, 0)
    }

    func testSearchFindsCapabilitiesAndStaysOutOfProjectSearch() throws {
        let hit = try Guide.search("owner preferences added to every specialist prompt").first
        XCTAssertEqual(hit?["scope"].s, "studio")
        XCTAssertTrue(Guide.answer("set_preference").contains("studio prefs"))
        XCTAssertTrue(try Rag.search("shared", "owner preferences specialist prompt").isEmpty)
        XCTAssertTrue(OwnerMCP().call("studio_guide", ["topic": "restore points"]).hasPrefix("OK"))
        XCTAssertTrue(CLI.main(["guide", "restore", "points"]).out.hasPrefix("OK"))
    }

    /// `studio guide` started Xcode's bridge, the GitHub server and `gh` to read the names of tools that the studio knows itself, and the
    /// window's first refresh waited for them too.
    func testReadingTheGuideAsksNoOutsideServer() throws {
        let asked = try outsideServers()
        XCTAssertEqual(Guide.drift().missing, [])
        XCTAssertTrue(CLI.main(["guide"]).out.hasPrefix("OK: capabilities"))
        XCTAssertTrue(CLI.main(["guide", "restore", "points"]).out.hasPrefix("OK"))
        XCTAssertGreaterThan(Guide.state()["capabilities"].arr.count, 0)
        XCTAssertEqual(asked.v, [])
    }

    /// What was indexed followed the servers that happened to answer. The window without Xcode's bridge and a command with it then indexed
    /// the guide again after each other, with an embedding of every passage.
    func testTheIndexIsTheSameWhicheverServersRun() throws {
        _ = try outsideServers()
        try Guide.sync()
        XcodeBridge.transport = { _ in throw StudioError.transport("not running") }
        GitHubBridge.transport = { _ in throw StudioError.transport("not running") }
        VSCodeBridge.transport = nil
        for s in [XcodeBridge.shared, GitHubBridge.shared] { s.reset() }
        XCTAssertFalse(try Guide.sync()["changed"].truthy)
        // The names are those that the studio lets through. One that the owner switched off has none.
        func offered() throws -> [String: [String]] {
            let c = try XCTUnwrap(Guide.capabilities().first { $0["id"].s == "connections" })
            return Dictionary(uniqueKeysWithValues: c["bridges"].arr.map { ($0["name"].s, $0["tools"].strings) })
        }
        XCTAssertEqual(try offered().mapValues(\.isEmpty), ["GitHub": false, "Xcode": false, "VS Code": false])
        XCTAssertTrue(try XCTUnwrap(offered()["GitHub"]).contains("github_list_issues"))
        XCTAssertFalse(try XCTUnwrap(offered()["GitHub"]).contains("github_create_pull_request"), "engineers have it, the owner does not")
        XCTAssertTrue(Connections.setActive("xcode-tools", false).hasPrefix("OK"))
        XCTAssertNil(try offered()["Xcode"])
    }

    func testKnowledgeSettings() throws {
        try Knowledge.setSemantic(false)
        XCTAssertFalse(Knowledge.state()["enabled"].truthy)
        try Knowledge.setSemantic(true)
        try Knowledge.setMinSimilarity(0.55)
        XCTAssertEqual(Knowledge.state()["min_similarity"].dbl, 0.55)
        XCTAssertThrowsError(try Knowledge.setMinSimilarity(1.5))
    }
}
