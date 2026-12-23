@_spi(Internal) import SwilChainCore
import CryptoKit
import Foundation
import XCTest
@testable import StudioCore

final class AppStoreConnectTests: Base {
    func part(_ s: Substring) throws -> Data {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return try XCTUnwrap(Data(base64Encoded: b))
    }

    func testTokenIsSignedByTheKeyAndCarriesTheIds() throws {
        let key = P256.Signing.PrivateKey()
        let parts = try ASC.token(keyId: "KID123", issuer: "issuer-1", pem: key.pemRepresentation).split(separator: ".")
        XCTAssertEqual(parts.count, 3)
        let head = try XCTUnwrap(JSON.parse(String(decoding: try part(parts[0]), as: UTF8.self)))
        let body = try XCTUnwrap(JSON.parse(String(decoding: try part(parts[1]), as: UTF8.self)))
        XCTAssertEqual([head["alg"].s, head["kid"].s, body["iss"].s, body["aud"].s], ["ES256", "KID123", "issuer-1", "appstoreconnect-v1"])
        XCTAssertLessThanOrEqual(body["exp"].int - body["iat"].int, 1200)        // Apple refuses tokens that live longer than 20 minutes
        let sig = try P256.Signing.ECDSASignature(rawRepresentation: try part(parts[2]))
        XCTAssertTrue(key.publicKey.isValidSignature(sig, for: Data("\(parts[0]).\(parts[1])".utf8)))
        XCTAssertThrowsError(try ASC.token(keyId: "K", issuer: "i", pem: "not a key"))
    }

    func testCredentialsComeFromConfigOrTheSharedEnvFileAndNeedTheKeyFile() throws {
        XCTAssertNil(ASC.credentials())
        let key = Files.join(tmp, "AuthKey_ABC.p8")
        try Files.mkdir(Config.gsHome())
        try Files.write(ASC.envPath(), "ASC_KEY_ID=ABC\nASC_ISSUER_ID=iss\nASC_KEY_PATH=\(key)\nAPPLE_TEAM_ID=TEAM123456\n")
        XCTAssertNil(ASC.credentials())                                          // the key file is missing
        try Files.write(key, P256.Signing.PrivateKey().pemRepresentation)
        XCTAssertEqual(ASC.credentials()?.keyId, "ABC")
        try Config.set("apple.asc", ["key_id": "XYZ", "issuer_id": "iss2", "key_path": J(key)])
        XCTAssertEqual(ASC.credentials()?.keyId, "XYZ")
        XCTAssertTrue(try Apple.readiness()["asc_credentials"].truthy)
        try ASC.disconnect()
        XCTAssertNil(ASC.credentials())
    }
}
