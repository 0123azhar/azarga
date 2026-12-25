// What a tool server needs in secret: a variable for a command, a header for an address. The studio's data holds only the names. The values are in the
// Keychain, and only a run that starts the server gets them, in its environment: arguments and settings files can be read by other programs.
@_spi(Internal) import SwilChainCore
import Foundation

extension Connections {
    /// The names a server's secrets have for their owner: `SENTRY_TOKEN`, or `Authorization`.
    public static func secretNames(_ c: JSON) -> [String] { c["secrets"].strings }

    static func account(_ id: String, _ name: String) -> String { "server.\(id).\(name)" }

    /// The variable that carries a secret into a run. A header has none of its own, so it gets one that no other server uses.
    static func variable(_ c: JSON, _ name: String) -> String {
        c["url"].s.isEmpty ? name : "GAME_STUDIO_HEADER_" + sha256Hex(c["id"].s + "\n" + name).cut(12).uppercased()
    }

    /// Why a server cannot have a secret of this name, or nil.
    static func refusal(_ c: JSON, _ name: String, _ value: String) -> String? {
        if value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) { return "the value of \(name) has a line break or another control character in it" }
        if !c["url"].s.isEmpty {
            guard Rx("^[A-Za-z0-9-]{1,100}$").test(name) else { return "a header's name has letters, digits and hyphens, for example Authorization" }
            let url = URL(string: c["url"].s), here = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url?.host ?? "")
            return url?.scheme == "https" || here ? nil : "a secret is sent only to an https address, or to this Mac"
        }
        guard Rx("^[A-Za-z_][A-Za-z0-9_]{0,99}$").test(name) else { return "a variable's name has letters, digits and underscores, for example SENTRY_TOKEN" }
        // The whole agent gets the variable, so one of these would change who pays for it, what it starts or where it keeps its files.
        if Accounts.steers(name) { return "\(name) would change the agent itself, not only this server" }
        guard let other = saved().first(where: { $0["id"].s != c["id"].s && $0["kind"].s == "server" && $0["url"].s.isEmpty && secretNames($0).contains(name) }),
              Secrets.read(account(other["id"].s, name)) != value else { return nil }
        return "\(other["name"].s) uses \(name) with another value, and a run has only one of that name"
    }

    /// `c` with these secrets, kept in the Keychain. An empty value stays as it is there, and a name that is missing here is deleted. nil: all stay.
    static func keep(_ secrets: [String: String]?, of c: JSON) throws -> JSON {
        let id = c["id"].s, old = saved().first { $0["id"].s == id } ?? .null, had = secretNames(old)
        var want: [String: String] = [:]
        for (k, v) in secrets ?? Dictionary(uniqueKeysWithValues: had.map { ($0, "") }) where !k.trimmed.isEmpty { want[k.trimmed] = v.trimmed }
        var fresh: [String: String] = [:]
        for (name, typed) in want {
            guard let value = typed.isEmpty && had.contains(name) ? Secrets.read(account(id, name)) : typed, !value.isEmpty else {
                if secrets == nil { continue }                                      // not in the Keychain any more: the page says so
                throw StudioError.value("give \(name) a value")
            }
            if let no = refusal(c, name, value) { throw StudioError.value(no) }
            if !typed.isEmpty { fresh[name] = value }
        }
        var c = c
        for (name, value) in fresh { try Secrets.write(account(id, name), value) }
        for name in had where want[name] == nil { try Secrets.write(account(id, name), nil) }
        if !want.isEmpty { c["secrets"] = J(want.keys.sorted()); c["secrets_at"] = fresh.isEmpty ? old["secrets_at"] : .double(now()) }
        return c
    }

    /// The names of a server's secrets that are not in the Keychain, from the last minute's answer.
    static func missing(_ c: JSON) -> [String] { secretNames(c).filter { !Secrets.has(account(c["id"].s, $0)) } }

    /// A server as the agents' command lines take it: names of variables, never values.
    static func named(_ c: JSON) -> JSON {
        var c = c
        let names = secretNames(c)
        if names.isEmpty { return c }
        if c["url"].s.isEmpty { c["envFrom"] = J(names) } else { c["headersFrom"] = .object(Dictionary(uniqueKeysWithValues: names.map { ($0, J(variable(c, $0))) })) }
        return c
    }

    /// The secrets themselves, by variable or by header.
    static func values(_ c: JSON) throws -> [String: String] {
        try secretNames(c).reduce(into: [:]) { out, name in
            guard let v = Secrets.read(account(c["id"].s, name)) else { throw StudioError.value("\(name) of \(c["name"].s) is not in the Keychain; enter it again under Connections") }
            out[name] = v
        }
    }

    /// What a run with these arguments needs: the secrets of the servers that its arguments, or the settings file that they name, speak of.
    static func environment(_ args: [String]) throws -> [String: String] {
        let mark = "GEMINI_CLI_SYSTEM_SETTINGS_PATH="
        let text = (args + args.filter { $0.hasPrefix(mark) }.compactMap { Files.read(String($0.dropFirst(mark.count))) }).joined(separator: "\n")
        return try servers().filter { c in secretNames(c).contains { text.contains(variable(c, $0)) } }.reduce(into: [:]) { out, c in
            for (name, v) in try values(c) { out[variable(c, name)] = v }
        }
    }
}
