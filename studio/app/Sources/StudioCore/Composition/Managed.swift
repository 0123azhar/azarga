// Settings that an organisation fixes for its Macs with a configuration profile, from any device management. They stand over the built-in
// settings and over what the owner stored, for the window, the commands and every agent, and nothing in the studio changes them.
@_spi(Internal) import SwilChainCore
import Foundation

public enum Managed {
    /// The preference domain that a profile names, and the one key in it: a dictionary of settings by their names ("security.remote.allowed").
    public static let domain = "io.github.0123azhar.azarga"
    static let key = "Settings"

    /// Test hook: what the organisation's profile says; nil when there is none.
    static var read: () -> Any? = { forced(key, domain) }

    /// A value that a profile forces. One that somebody wrote with `defaults write` is theirs, not the organisation's, so it does not count.
    static func forced(_ key: String, _ domain: String) -> Any? {
        CFPreferencesAppSynchronize(domain as CFString)                  // a server runs for days, and the profile can come in between
        guard CFPreferencesAppValueIsForced(key as CFString, domain as CFString) else { return nil }
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString)
    }

    struct Policy: Equatable {
        var settings: JSON = [:]
        /// Why the profile cannot be followed, when it cannot.
        var trouble: String?
    }
    private static var last: (at: Double, policy: Policy)?
    private static let lock = NSLock()
    /// How long an answer holds, in seconds: settings are read all the time, and a profile changes rarely.
    static var holds = 5.0

    static func policy() -> Policy {
        lock.withLock {
            let t = ProcessInfo.processInfo.systemUptime
            if let last, t - last.at < holds { return last.policy }
            let new = parse(read())
            last = (t, new)
            return new
        }
    }

    static func parse(_ value: Any?) -> Policy {
        guard let value else { return Policy() }
        // A date or bytes in it would end the app inside JSONSerialization, so it is asked first.
        guard let given = value as? [String: Any], JSONSerialization.isValidJSONObject(given), let data = try? JSONSerialization.data(withJSONObject: given),
              let all = JSON.parse(String(decoding: data, as: UTF8.self)) else {
            return Policy(trouble: "The profile that your organisation installed for Azarga is not a dictionary of settings, so none of it can be followed. No work starts until it is corrected.")
        }
        var settings: JSON = [:]
        for (name, v) in all.obj.sorted(by: { $0.key < $1.key }) {
            settings = Config.merge(settings, name.split(separator: ".").reversed().reduce(v) { inner, k in .object([String(k): inner]) })
        }
        return Policy(settings: settings)
    }

    /// The names of the fixed settings with their values, in order.
    public static func rows() -> [(name: String, value: JSON)] {
        func leaves(_ node: JSON, _ path: String) -> [(name: String, value: JSON)] {
            guard case .object(let o) = node, !o.isEmpty else { return path.isEmpty ? [] : [(path, node)] }
            return o.sorted { $0.key < $1.key }.flatMap { leaves($0.value, path.isEmpty ? $0.key : path + "." + $0.key) }
        }
        return leaves(policy().settings, "")
    }

    /// Whether the organisation fixed this setting, a part of it, or the group that it is in.
    public static func holds(_ path: String) -> Bool {
        rows().contains { $0.name == path || $0.name.hasPrefix(path + ".") || path.hasPrefix($0.name + ".") }
    }

    /// Why this setting cannot be changed here, or nil when it can.
    static func refusal(_ path: String) -> String? {
        holds(path) ? "your organisation manages the setting \(path) on this Mac, so it cannot be changed here" : nil
    }

    /// Fixed names that no version of the studio reads: mostly a slip of the pen, and then the rule it was to be does not hold.
    static func unknown() -> [String] {
        let built = Config.defaults()
        return rows().map(\.name).filter { name in
            let parts = name.split(separator: ".").map(String.init)
            if parts.first == "providers", parts.count > 2 { return false }                       // a provider can be one that the owner added
            if name == "components.off" { return false }
            // The built-in value or a group above it: `notify.owner` holds whatever is stored there.
            return built.at(name).isNull && !(1 ..< parts.count).contains { n in
                let above = built.at(parts.prefix(n).joined(separator: "."))
                return above == [:]
            }
        }
    }

    /// The names that the example profile fixes: a strict choice, to take lines out of.
    static let strict: [(name: String, value: Any, why: String)] = [
        ("security.providers", ["claude", "codex"], "The agents that may run; an empty list allows every one."),
        ("security.sign_in", "key", "How they are paid: \"key\" is only an API key of your organisation, \"plan\" only a subscription, \"any\" both."),
        ("security.remote.allowed", false, "Control of this Mac over the internet, from a browser, a phone or another agent."),
        ("security.remote.approvals", false, "Approvals of releases, signing and uploads by a remote app."),
        ("security.remote.diagnostics", false, "Queries of the studio's database and logs by a remote app."),
        ("security.phone.allowed", false, "The phone chat, which runs over Telegram."),
        ("security.desktop_control.enabled", false, "Agents that see the whole screen and use the mouse and keyboard in every app."),
        ("terminal.sandbox", true, "The confinement of the agents' terminals to their own folders."),
        ("terminal.network", false, "Network access from the agents' terminals."),
        ("security.audit_file", "~/Library/Logs/Azarga/audit.jsonl", "Where the audit log goes as JSON lines, for your log collector."),
        ("updates", false, "The daily question for a new version, when you distribute the app yourself."),
    ]

    /// A configuration profile with these settings, to sign and to send with your device management.
    public static func example() -> String {
        func xml(_ v: Any) -> String {
            switch v {
            case let b as Bool: return b ? "<true/>" : "<false/>"
            case let l as [String]: return "<array>" + l.map { "<string>\($0)</string>" }.joined() + "</array>"
            default: return "<string>\(v)</string>"
            }
        }
        let rows = strict.map { "        <!-- \($0.why) -->\n        <key>\($0.name)</key>\(xml($0.value))" }.joined(separator: "\n")
        func ids(_ kind: String, _ name: String) -> String {
            "<key>PayloadType</key><string>\(kind)</string>\n      <key>PayloadIdentifier</key><string>\(name)</string>\n      <key>PayloadUUID</key><string>\(UUID().uuidString)</string>\n      <key>PayloadVersion</key><integer>1</integer>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>PayloadContent</key>
          <array>
            <dict>
              \(ids(domain, "com.example.azarga.settings"))
              <key>PayloadDisplayName</key><string>Azarga settings</string>
              <key>\(key)</key>
              <dict>
        \(rows)
              </dict>
            </dict>
          </array>
          \(ids("Configuration", "com.example.azarga"))
          <key>PayloadScope</key><string>System</string>
          <key>PayloadDisplayName</key><string>Azarga</string>
          <key>PayloadOrganization</key><string>Example</string>
        </dict>
        </plist>
        """
    }
}
