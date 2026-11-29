// Audit chain, secret redaction and leases (DB).
@_spi(Internal) import SwilChainCore
import Foundation
import XCTest
@testable import StudioCore
@_spi(Internal) import SwilChainTools

// Port of tests/test_core.py: db, quota, experts (router + dispatch), git scope and rag.

final class AuditLeaseTests: Base {
    func testAuditChainAndTamper() throws {
        for i in 0..<3 { try DB.audit("e", ["n": .int(i)]) }
        var v = try DB.auditVerify()
        XCTAssertTrue(v.ok); XCTAssertEqual(v.rows, 3); XCTAssertNil(v.bad)
        try DB.x("UPDATE audit SET data=? WHERE seq=2", "{\"n\": 99}")
        v = try DB.auditVerify()
        XCTAssertFalse(v.ok); XCTAssertEqual(v.bad, 2)
    }

    func testAuditRedactsSecrets() throws {
        try DB.audit("e", ["api_key": "plain", "note": "Bearer abcdefghijklmnopqrstuvwxyz"])
        XCTAssertEqual(JSON.parse(try DB.one("SELECT data FROM audit")!["data"].str), ["api_key": "<redacted>", "note": "<redacted>"])
    }

    func testLeaseExclusiveAndExpiry() throws {
        XCTAssertTrue(try DB.leaseAcquire("device:ipad", "w1", ttl: 60))
        XCTAssertFalse(try DB.leaseAcquire("device:ipad", "w2", ttl: 60))
        XCTAssertTrue(try DB.leaseAcquire("device:ipad", "w1", ttl: 60))      // renew
        try DB.x("UPDATE leases SET expires=? WHERE resource=?", now() - 1, "device:ipad")
        XCTAssertEqual(try DB.leasesExpire().map { $0["holder"].s }, ["w1"])
        XCTAssertTrue(try DB.leaseAcquire("device:ipad", "w2", ttl: 60))
    }
}

final class BugHuntAuditTests: Base {
    // Tool arguments are audited as given; 1e999 parses to inf, which was stored as Infinity and could not be re-read, so the
    // audit chain reported tampering from that row on.
    func testAuditWithInfiniteArgumentStillVerifies() throws {
        try DB.audit("mcp.call", JSON.parse("{\"used_pct\": 1e999}")!)
        XCTAssertTrue(try DB.auditVerify().ok)
    }
}

final class BugHuntAuditSizeTests: Base {
    // Every tool call was audited with its arguments verbatim: one 1 MB argument wrote a 1 MB audit row, from both dispatchers.
    func testAuditedArgumentsAreCappedAt4KB() throws {
        _ = try Projects.new("Demo", parent: tmp, scaffold: false)
        func lastArgs() throws -> JSON { JSON.parse(try DB.one("SELECT data FROM audit WHERE event='mcp.call' ORDER BY seq DESC LIMIT 1")?["data"].s ?? "")?["args"] ?? .null }
        let big = String(repeating: "é", count: 5_000)                                   // 10 000 bytes, two per character
        _ = try MCPServer(role: "engineer", project: "demo").call("rag_search", ["query": J(big), "k": 2])
        var a = try lastArgs()
        XCTAssertTrue(a["query"].s.hasSuffix("…[truncated: 10000 bytes]"), a["query"].s.suffix(40).description)
        XCTAssertLessThanOrEqual(a["query"].s.utf8.count, 4096 + 40)
        XCTAssertEqual(a["k"].int, 2)                                                     // small arguments untouched
        _ = OwnerMCP().call("studio_guide", ["topic": J(big)])
        a = try lastArgs()
        XCTAssertTrue(a["topic"].s.hasSuffix("…[truncated: 10000 bytes]"))
        XCTAssertTrue(try DB.auditVerify().ok)
    }
}
