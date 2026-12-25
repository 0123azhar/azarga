// Secrets of tool servers: only their names are in the studio's data and in arguments, only a run that starts the server gets the values.
@_spi(Internal) import SwilChainCore
import Foundation
@testable import StudioCore
import XCTest

final class ServerSecretsTests: Base {
    override func setUpWithError() throws { try super.setUpWithError(); Secrets.memory = [:]; Secrets.seen = [:] }
    override func tearDownWithError() throws { Secrets.memory = [:]; Secrets.seen = [:]; try super.tearDownWithError() }

    private func ok(_ r: String, _ line: UInt = #line) { XCTAssertTrue(r.hasPrefix("OK"), r, line: line) }
    private func no(_ r: String, _ why: String, _ line: UInt = #line) { XCTAssertTrue(r.hasPrefix("FAIL") && r.contains(why), r, line: line) }

    func testOnlyNamesAreStoredAndPassedOn() throws {
        ok(Connections.addServer(name: "Web", target: "https://web.example/mcp", secrets: ["Authorization": "Bearer s3cret-a"]))
        ok(Connections.addServer(name: "Local", target: "/bin/echo x", secrets: ["SENTRY_TOKEN": "s3cret-b"]))
        XCTAssertFalse(Connections.saved().contains { $0.dump().contains("s3cret") })
        let s = Connections.servers(), web = try XCTUnwrap(s.first { $0["id"].s == "web" }), variable = web["headersFrom"]["Authorization"].s
        XCTAssertFalse(J(s).dump().contains("s3cret"))
        XCTAssertTrue(variable.hasPrefix("GAME_STUDIO_HEADER_"))
        XCTAssertEqual(s.first { $0["id"].s == "local" }?["envFrom"], ["SENTRY_TOKEN"])

        XCTAssertEqual(try Connections.environment(["claude", #"{"x":"${\#(variable)} ${SENTRY_TOKEN}"}"#]), [variable: "Bearer s3cret-a", "SENTRY_TOKEN": "s3cret-b"])
        XCTAssertEqual(try Connections.environment(["claude", "-p", "hi"]), [:], "a run without the servers gets nothing")
        let settings = Files.join(tmp, "settings.json")
        try Files.write(settings, "{\"env\":\"${SENTRY_TOKEN}\"}")
        XCTAssertEqual(try Connections.environment(["env", "GEMINI_CLI_SYSTEM_SETTINGS_PATH=\(settings)", "gemini"]), ["SENTRY_TOKEN": "s3cret-b"])
    }

    /// The process itself has the value, whatever way it is started.
    func testARunGetsTheValue() throws {
        ok(Connections.addServer(name: "Local", target: "/bin/echo x", secrets: ["SENTRY_TOKEN": "s3cret-b"]))
        var out: [String] = []
        _ = try Providers.stream(["/bin/sh", "-c", "echo \"got $SENTRY_TOKEN\""], stdin: "", cwd: tmp, timeoutS: 20, workId: nil) { out.append($0) }
        XCTAssertTrue(out.contains { $0.contains("got s3cret-b") }, "\(out)")
    }

    func testAChangeKeepsReplacesAndDeletes() throws {
        ok(Connections.addServer(name: "Local", target: "/bin/echo x", secrets: ["A_TOKEN": "one", "B_TOKEN": "two"]))
        ok(Connections.update("local", ["target": "/bin/echo y"]))
        XCTAssertEqual(try Connections.values(Connections.get("local")!), ["A_TOKEN": "one", "B_TOKEN": "two"], "another change leaves them")
        ok(Connections.setActive("local", false)); ok(Connections.setActive("local", true))
        let before = ConnectionCheck.mark(Connections.get("local")!, nil)
        ok(Connections.update("local", [:], secrets: ["A_TOKEN": "", "C_TOKEN": "three"]))
        XCTAssertEqual(try Connections.values(Connections.get("local")!), ["A_TOKEN": "one", "C_TOKEN": "three"])
        XCTAssertNotEqual(ConnectionCheck.mark(Connections.get("local")!, nil), before, "an answer for the old secrets does not count")
        XCTAssertEqual(Secrets.memory?.count, 2)
        ok(Connections.delete("local"))
        XCTAssertEqual(Secrets.memory, [:])
    }

    func testWhatIsRefused() {
        for name in ["ANTHROPIC_API_KEY", "openai_api_key", "PATH", "DYLD_INSERT_LIBRARIES", "GEMINI_CLI_HOME"] { no(Connections.addServer(name: "L", target: "/bin/echo", secrets: [name: "v"]), "the agent itself") }
        no(Connections.addServer(name: "L", target: "/bin/echo", secrets: ["MY-TOKEN": "v"]), "underscores")
        no(Connections.addServer(name: "L", target: "/bin/echo", secrets: ["TOKEN": ""]), "give TOKEN a value")
        no(Connections.addServer(name: "L", target: "/bin/echo", secrets: ["TOKEN": "a\nb"]), "control character")
        no(Connections.addServer(name: "W", target: "https://web.example/mcp", secrets: ["X Key": "v"]), "hyphens")
        no(Connections.addServer(name: "W", target: "http://web.example/mcp", secrets: ["X-Key": "v"]), "https")
        XCTAssertEqual(Secrets.memory, [:])
        XCTAssertTrue(Connections.saved().isEmpty)
        ok(Connections.addServer(name: "W", target: "http://127.0.0.1:9/mcp", secrets: ["X-Key": "v"]))
        no(Connections.update("w", ["target": "http://web.example/mcp"]), "https")
        ok(Connections.addServer(name: "One", target: "/bin/echo", secrets: ["TOKEN": "v"]))
        ok(Connections.addServer(name: "Same", target: "/bin/echo", secrets: ["TOKEN": "v"]))
        no(Connections.addServer(name: "Other", target: "/bin/echo", secrets: ["TOKEN": "w"]), "with another value")
    }

    func testASecretThatIsGoneIsSaidAndTheServerLeftOut() throws {
        ok(Connections.addServer(name: "Local", target: "/bin/echo x", secrets: ["SENTRY_TOKEN": "s3cret-b"]))
        Secrets.memory = [:]; Secrets.seen = [:]
        XCTAssertFalse(Connections.servers().contains { $0["id"].s == "local" })
        let row = Connections.links([], home: tmp, github: "off", studio: "/x").first { $0["id"].s == "local" }
        XCTAssertTrue(row?["trouble"]["say"].s.contains("SENTRY_TOKEN is not in the Keychain") == true, row?.dump() ?? "")
        XCTAssertEqual(row?["secrets"], ["SENTRY_TOKEN"])
    }

    func testACheckSendsThemAndDoesNotKeepThem() throws {
        let before = ConnectionCheck.ask
        defer { ConnectionCheck.ask = before }
        var seen: [ConnectionCheck.Launch] = []
        ConnectionCheck.ask = { _, l in seen.append(l); throw StudioError.value("401 for Bearer s3cret-a") }
        ok(Connections.addServer(name: "Web", target: "https://web.example/mcp", secrets: ["Authorization": "Bearer s3cret-a"]))
        ok(Connections.addServer(name: "Local", target: "/bin/echo x", secrets: ["SENTRY_TOKEN": "s3cret-b"]))
        XCTAssertEqual(ConnectionCheck.run("web", studio: "/x", home: tmp)["say"].s, "401 for •••")
        _ = ConnectionCheck.run("local", studio: "/x", home: tmp)
        XCTAssertEqual(seen.map(\.headers), [["Authorization": "Bearer s3cret-a"], [:]])
        XCTAssertEqual(seen.last?.env["SENTRY_TOKEN"], "s3cret-b")
    }
}
