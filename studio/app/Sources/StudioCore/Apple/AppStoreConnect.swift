// App Store Connect sign-in and the real release service.
//
// The owner connects once with a team API key (`studio apple connect --issuer ID`). The key is checked against Apple before
// anything is stored, then kept in ~/.appstoreconnect/private_keys (where Apple's own tools look) readable by the owner only.
// The ids are saved in config `apple.asc` and mirrored to ~/.game-studio/apple.env, which the gs release scripts load, so one
// sign-in serves both. Uploads still pass through Release.execute and the owner's approval.
@_spi(Internal) import SwilChainCore
import CryptoKit
import Foundation

public enum ASC {
    public struct Credentials { public let keyId, issuer, keyPath, team: String }

    static let api = "https://api.appstoreconnect.apple.com"
    public static func envPath() -> String { Files.join(Config.gsHome(), "apple.env") }
    static func keyDir() -> String { Files.join(NSHomeDirectory(), ".appstoreconnect", "private_keys") }

    static func envFile() -> [String: String] {
        var out: [String: String] = [:]
        for line in (Files.read(envPath()) ?? "").lines {
            guard let eq = line.firstIndex(of: "="), !line.hasPrefix("#") else { continue }
            out[String(line[..<eq]).trimmed] = String(line[line.index(after: eq)...]).trimmed
        }
        return out
    }

    /// Stored sign-in: studio config first, else the shared apple.env written by `gs run apple_auth`. nil when incomplete.
    public static func credentials() -> Credentials? {
        let c = Config.get("apple.asc"), e = envFile()
        let id = firstNonEmpty(c["key_id"].s, e["ASC_KEY_ID"] ?? ""), iss = firstNonEmpty(c["issuer_id"].s, e["ASC_ISSUER_ID"] ?? "")
        let path = firstNonEmpty(c["key_path"].s, e["ASC_KEY_PATH"] ?? "")
        guard !id.isEmpty, !iss.isEmpty, Files.exists(path) else { return nil }
        return Credentials(keyId: id, issuer: iss, keyPath: path, team: firstNonEmpty(Apple.teamId(), e["APPLE_TEAM_ID"] ?? ""))
    }

    static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Short-lived ES256 token for the App Store Connect API.
    public static func token(keyId: String, issuer: String, pem: String, ttl: Double = 600) throws -> String {
        guard let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) else { throw StudioError.value("the .p8 file is not a valid App Store Connect key") }
        let head: JSON = ["alg": "ES256", "kid": J(keyId), "typ": "JWT"]
        let body: JSON = ["iss": J(issuer), "iat": .int(Int(now())), "exp": .int(Int(now() + ttl)), "aud": "appstoreconnect-v1"]
        let signed = b64url(Data(head.dump().utf8)) + "." + b64url(Data(body.dump().utf8))
        return signed + "." + b64url(try key.signature(for: Data(signed.utf8)).rawRepresentation)
    }

    /// GET one API path. Throws `.transport` on network failure, `.blocked` when Apple refuses the key.
    public static func get(_ path: String, _ c: Credentials) throws -> JSON {
        let t = try token(keyId: c.keyId, issuer: c.issuer, pem: Files.read(c.keyPath) ?? "")
        let r = try Http.request(api + path, headers: ["Authorization": "Bearer \(t)"])
        let data = JSON.parse(String(decoding: r.data, as: UTF8.self)) ?? [:]
        if r.status == 401 || r.status == 403 {
            throw StudioError.blocked("Apple refused the App Store Connect key (\(r.status)): \(data["errors"][0]["detail"].s.cut(200)). "
                + "Check the issuer id, that the key is not revoked and that the latest agreements are accepted, then run `studio apple connect` again.")
        }
        guard r.status == 200 else { throw StudioError.transport("App Store Connect answered \(r.status): \(data["errors"][0]["detail"].s.cut(200))") }
        return data
    }

    static func findKey() -> String {
        let dirs = [Files.join(NSHomeDirectory(), "Downloads"), keyDir()]
        return dirs.flatMap { d in Files.ls(d).filter { $0.hasPrefix("AuthKey_") && $0.hasSuffix(".p8") }.map { Files.join(d, $0) } }
            .max { Files.mtime($0) < Files.mtime($1) } ?? ""
    }

    /// Verify the key with Apple, then store it. Returns {key_id, team_id, apps: [{name, bundle_id}]}. Nothing is saved when Apple refuses.
    public static func connect(key: String?, keyId: String?, issuer: String, team: String?) throws -> JSON {
        let src = (firstNonEmpty(key ?? "", findKey()) as NSString).expandingTildeInPath
        guard Files.exists(src) else { throw StudioError.value("no AuthKey_*.p8 found in ~/Downloads; pass --key PATH") }
        let id = firstNonEmpty(keyId ?? "", Rx("AuthKey_([A-Z0-9]+)\\.p8$").first(src)?[1] ?? "")
        guard !id.isEmpty else { throw StudioError.value("could not read the key id from the file name; pass --key-id ID") }
        let apps = try get("/v1/apps?limit=200&fields%5Bapps%5D=name,bundleId", Credentials(keyId: id, issuer: issuer, keyPath: src, team: ""))
        let dst = Files.join(keyDir(), "AuthKey_\(id).p8"), fm = FileManager.default
        if Files.resolve(src) != Files.resolve(dst) {
            try Files.mkdir(keyDir())
            try? fm.removeItem(atPath: dst)
            try fm.copyItem(atPath: src, toPath: dst)
        }
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: keyDir())
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst)
        try Config.set("apple.asc", ["key_id": J(id), "issuer_id": J(issuer), "key_path": J(dst)])
        if let t = team, !t.isEmpty { try Config.set("apple.team_id", J(t)) }
        let teamId = Apple.teamId()
        try Files.write(envPath(), "ASC_KEY_ID=\(id)\nASC_ISSUER_ID=\(issuer)\nASC_KEY_PATH=\(dst)\n" + (teamId.isEmpty ? "" : "APPLE_TEAM_ID=\(teamId)\n"))
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: envPath())
        try DB.audit("security.apple.connected", ["key": J(id), "team": J(teamId)])
        return ["key_id": J(id), "team_id": J(teamId), "key_path": J(dst),
                "apps": .array(apps["data"].arr.map { ["name": $0["attributes"]["name"], "bundle_id": $0["attributes"]["bundleId"]] })]
    }

    /// Forget the sign-in. The key file stays in ~/.appstoreconnect/private_keys; revoke it in App Store Connect to disable it.
    public static func disconnect() throws {
        try Config.set("apple.asc", ["key_id": "", "issuer_id": "", "key_path": ""])
        try? FileManager.default.removeItem(atPath: envPath())
        try DB.audit("security.apple.disconnected", [:])
    }

    static func appId(_ bundleId: String, _ c: Credentials) throws -> String {
        try get("/v1/apps?filter%5BbundleId%5D=\(bundleId)&limit=1", c)["data"][0]["id"].s
    }
}

/// Deferred real App Store Connect service. Workflow does not select it yet, so Studio releases remain dry runs.
public final class ASCService: ReleaseService {
    public let name = "app-store-connect"
    let c: ASC.Credentials
    public init(_ c: ASC.Credentials) { self.c = c }

    public func perform(_ action: String, _ m: JSON) throws -> JSON {
        guard action == "upload" else { throw StudioError.release("\(action) is not automated yet: do it in App Store Connect") }
        guard let p = try DB.project(m["project"].s) else { throw StudioError.release("unknown project \(m["project"].s)") }
        guard !c.team.isEmpty else { throw StudioError.release("no Apple team id: run `studio apple connect --issuer ID --team TEAMID`") }
        let (proj, scheme) = Apple.xcproject(p), s = m["scope"]
        guard !proj.isEmpty else { throw StudioError.release("no .xcodeproj in the repository") }
        if try ASC.appId(s["bundle_id"].s, c).isEmpty {
            throw StudioError.release("no app with bundle id \(s["bundle_id"].s) in App Store Connect: create it there first (Apps > +)")
        }
        let fam = p["platforms"].strings.map(Projects.family)
        let dest = firstNonEmpty(p["policy"]["apple"]["release_destination"].s,
                                 fam.contains { ["ios", "ipados"].contains($0) } || fam.isEmpty ? "generic/platform=iOS" : "generic/platform=macOS")
        let art = Config.artifacts(m["project"].s, m["work_id"].optInt), stem = "release-\(s["version"].s)-\(s["build"].s)"
        let archive = Files.join(art, "\(stem).xcarchive"), logPath = Files.join(art, "\(stem)-upload.log"), opts = Files.join(art, "\(stem)-ExportOptions.plist")
        let auth = ["-allowProvisioningUpdates", "-authenticationKeyPath", c.keyPath, "-authenticationKeyID", c.keyId, "-authenticationKeyIssuerID", c.issuer]
        let a = Apple.sh(["xcodebuild", "archive", "-project", proj, "-scheme", scheme, "-configuration", "Release", "-destination", dest,
                          "-archivePath", archive] + auth + ["DEVELOPMENT_TEAM=\(c.team)", "CODE_SIGN_STYLE=Automatic",
                          "MARKETING_VERSION=\(s["version"].s)", "CURRENT_PROJECT_VERSION=\(s["build"].s)"], timeout: 3600, cwd: p["workdir"].s)
        try Files.write(logPath, a.1)
        guard a.0 == 0 else {                                    // nothing left this Mac
            let blk = Apple.blockerOf(a.1)
            throw StudioError.release("archive failed: " + firstNonEmpty(blk, Apple.errorsOf(a.1, cap: 4).joined(separator: " | "), a.1.trimmed.tail(300)))
        }
        try Files.write(opts, "<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>method</key><string>app-store-connect</string>"
            + "<key>destination</key><string>upload</string><key>teamID</key><string>\(c.team)</string><key>signingStyle</key><string>automatic</string>"
            + "<key>uploadSymbols</key><true/><key>manageAppVersionAndBuildNumber</key><false/></dict></plist>")
        let u = Apple.sh(["xcodebuild", "-exportArchive", "-archivePath", archive, "-exportOptionsPlist", opts, "-exportPath", Files.join(art, "\(stem)-export")] + auth,
                         timeout: 3600, cwd: p["workdir"].s)
        try Files.write(logPath, a.1 + "\n" + u.1)
        if u.0 != 0 {
            let errs = firstNonEmpty(Apple.errorsOf(u.1, cap: 4).joined(separator: " | "), u.1.trimmed.tail(300))
            // A cut connection or a timeout may have delivered the build: report it as unknown so the caller asks Apple before any retry.
            if u.0 == -9 || Rx("timed out|connection (was )?(lost|reset|interrupted)|network|offline").test(u.1.lowercased()) { throw StudioError.transport(errs) }
            throw StudioError.release("upload failed: \(errs)")
        }
        return ["uploaded": true, "version": s["version"], "build": s["build"], "bundle_id": s["bundle_id"], "log": J(logPath),
                "next": "Apple processes the build (10-30 min), then it appears in TestFlight"]
    }

    public func find(_ action: String, _ m: JSON) throws -> JSON? {
        guard action == "upload" else { return nil }
        let s = m["scope"], app = try ASC.appId(s["bundle_id"].s, c)
        if app.isEmpty { return nil }
        let b = try ASC.get("/v1/builds?filter%5Bapp%5D=\(app)&filter%5Bversion%5D=\(s["build"].s)&filter%5BpreReleaseVersion.version%5D=\(s["version"].s)&limit=1", c)["data"][0]
        return b["id"].s.isEmpty ? nil : ["uploaded": true, "found": true, "build_id": b["id"], "processing": b["attributes"]["processingState"],
                                         "version": s["version"], "build": s["build"]]
    }
}
