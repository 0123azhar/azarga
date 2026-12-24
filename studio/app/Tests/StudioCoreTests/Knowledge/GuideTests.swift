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
        // The names are those that the studio lets through. One that the owner switched off on Home has none.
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
