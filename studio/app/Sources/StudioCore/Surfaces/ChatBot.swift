// Phone chat with the studio over Telegram, with no tunnel: this Mac only makes outgoing HTTPS requests (long-polling
// getUpdates), so nothing on it is reachable from the internet.
//   studio phone setup            (reads the BotFather token from stdin; the app has a field for it) -> pairing code
//   studio phone start|stop       (login item: ~/Library/LaunchAgents/com.gamestudio.chat.plist, restarts itself)
//   studio phone run              (the polling loop the login item runs)    studio phone status | unpair
// Pairing: the first private message "/pair CODE" with the code shown on the Mac binds the bot to that Telegram user and chat;
// 5 wrong codes void the code. Messages from anyone else are ignored (and audited). The token lives in the macOS Keychain.
// Each message is answered by Claude or Codex (owner's choice, or whichever has quota) running with the studio's owner tools
// (OwnerMCP + Xcode reads); a conversation continues for 30 minutes, /new starts afresh. Release approvals are never possible.
@_spi(Internal) import SwilChainCore
import Foundation
import Security

public enum ChatBot {
    static let kvKey = "chat.telegram"                           // ... session, history, restart_pending
    static let label = "com.gamestudio.chat"
    static let sessionTTL = 1800.0, pairTTL = 900.0

    // ---------------------------------------------------------------- hooks (tests replace these)

    /// Call one Telegram Bot API method; returns `result`.
    static var api: (String, JSON, Double) throws -> JSON = { method, params, timeout in
        guard let token = tokenStore.get(), !token.isEmpty else { throw StudioError.value("no Telegram bot token (run `studio phone setup`)") }
        let r = try Http.request("https://api.telegram.org/bot\(token)/\(method)", method: "POST", headers: ["Content-Type": "application/json"],
                                 body: Data(params.dump().utf8), timeout: timeout)
        guard let j = JSON.parse(String(decoding: r.data, as: UTF8.self)), j["ok"].truthy else {
            let d = JSON.parse(String(decoding: r.data, as: UTF8.self))?["description"].str ?? "HTTP \(r.status)"
            throw r.status == 401 ? StudioError.value("Telegram rejected the bot token") : StudioError.transport("Telegram \(method): \(d)")
        }
        return j["result"]
    }

    /// Answer one owner message: (reply, session id for follow-ups). The phone is a channel of the studio agent.
    static var answer: (String, String?, String) throws -> (String, String?, String) = { text, session, provider in
        let effort = StudioAgent.status("phone")["effort"].str.flatMap { $0.isEmpty ? nil : $0 }
        let lowered = effort.map { Models.loweredEffort($0, for: StudioAgent.split(provider).0) }
        return try StudioAgent.runner(text, session, provider, lowered, "phone")
    }

    static var tokenStore: (get: () -> String?, set: (String?) -> Void) = (get: { keychain(nil, read: true) }, set: { _ = keychain($0, read: false) })

    // ---------------------------------------------------------------- state

    static func load() -> JSON { (try? DB.kvGet(kvKey)).flatMap { $0.isNull ? nil : $0 } ?? [:] }

    /// Change the stored state. The phone service, the app and the CLI are separate processes: a message being answered must not write
    /// back the pairing it read before the owner unpaired.
    @discardableResult
    static func change<T>(_ edit: (inout JSON) throws -> T) throws -> T { try DB.kvChange(kvKey, edit) }

    static func candidates(_ preferred: String) -> [String] { StudioAgent.candidates(preferred) }

    public static func status() -> JSON {
        let s = load()
        let pair = s["pair"]
        return ["configured": .bool(!s["bot"].s.isEmpty), "bot": s["bot"], "paired": .bool(s["user_id"].int != 0),
                "username": s["username"], "provider": J(s["provider"].str ?? "auto"),
                "pair_code": J(pair["exp"].dbl > now() && s["user_id"].int == 0 ? pair["code"].s : ""),
                "running": .bool(Sh.run(["launchctl", "print", "gui/\(getuid())/\(label)"], timeout: 10).code == 0),
                "last_seen": s["last_seen"]]
    }

    // ---------------------------------------------------------------- setup

    /// Check the token with Telegram, store it in the Keychain, start a fresh pairing. Returns the bot's @name and the code.
    @discardableResult
    public static func setup(token: String) throws -> (bot: String, code: String) {
        let t = token.trimmed
        guard t.range(of: #"^\d{5,}:[A-Za-z0-9_-]{30,}$"#, options: .regularExpression) != nil else {
            throw StudioError.value("that does not look like a BotFather token (digits:letters)")
        }
        let old = tokenStore.get()
        tokenStore.set(t)
        let me: JSON
        do { me = try api("getMe", [:], 20) } catch { tokenStore.set(old); throw error }
        try change { s in s = ["bot": J(me["username"].s), "provider": J(s["provider"].str ?? "auto")] }     // forgets any old pairing
        let code = try newPairing()
        _ = try? DB.audit("chat.setup", ["bot": J(me["username"].s)])
        return (me["username"].s, code)
    }

    @discardableResult
    public static func newPairing() throws -> String {
        let code = String(format: "%06d", Int.random(in: 0...999_999))
        try change { s in
            s["pair"] = ["code": J(code), "exp": .double(now() + pairTTL), "tries": 0]
            s["user_id"] = 0
            s["chat_id"] = 0
            s["username"] = ""
            s["session"] = nil
        }
        return code
    }

    public static func setProvider(_ p: String) throws {
        guard p == "auto" || Providers.names().contains(p) else { throw StudioError.value("provider must be auto or one of \(Providers.names().joined(separator: ", "))") }
        try change { s in s["provider"] = J(p) }
    }

    /// Throws when that could not be stored: the chat is then still paired.
    public static func unpair() throws {
        try change { s in
            for k in ["user_id", "chat_id"] { s[k] = 0 }
            s["username"] = ""
            s["session"] = nil
            s["pair"] = nil
        }
        _ = try? DB.audit("chat.unpair")
    }

    public static func markRestarted() { _ = try? change { s in s["restart_pending"] = true } }

    // ---------------------------------------------------------------- messages

    /// Handle one Telegram update; returns the replies sent (for tests and the log).
    @discardableResult
    static func handle(_ u: JSON) throws -> [String] {
        guard barred() == nil else { return [] }
        let m = u["message"]
        guard !m.isNull, let text = m["text"].str else { return [] }
        let chat = m["chat"]["id"].int, user = m["from"]["id"].int
        let s = load()
        func reply(_ t: String) throws -> [String] {
            for part in chunks(t) { _ = try api("sendMessage", ["chat_id": .int(chat), "text": J(part), "disable_web_page_preview": true], 30) }
            return [t]
        }
        guard m["chat"]["type"].s == "private" else { return [] }      // never in groups

        if s["user_id"].int == 0 {                                      // not paired yet: only /pair CODE
            let words = text.split(separator: " ")
            guard words.first == "/pair" || words.first == "/start", words.count == 2 else {
                return try reply("This bot is not paired yet. Send /pair followed by the 6-digit code shown in the Azarga app on your Mac.")
            }
            let outcome = try? change { s -> String in
                var p = s["pair"]
                guard s["user_id"].int == 0, p["exp"].dbl > now() else { return "No pairing is open. Start one in the Azarga app (Phone chat)." }
                if String(words[1]) == p["code"].s {
                    s["user_id"] = .int(user)
                    s["chat_id"] = .int(chat)
                    s["username"] = J(m["from"]["username"].str ?? m["from"]["first_name"].s)
                    s["pair"] = nil
                    _ = try? DB.audit("chat.paired", ["user": .int(user)])
                    return "Paired. This chat now controls your Azarga. Ask anything, e.g. “what is the studio doing?”. /status is instant, /new starts a fresh conversation."
                }
                p["tries"] = .int(p["tries"].int + 1)
                if p["tries"].int >= 5 { s["pair"] = nil } else { s["pair"] = p }
                _ = try? DB.audit("chat.pair_failed", ["user": .int(user)])
                return p["tries"].int >= 5 ? "Too many wrong codes. Start a new pairing in the Azarga app." : "Wrong code."
            }
            return try reply(outcome ?? "The studio database did not answer, so this chat is not paired. Send the code again.")
        }

        guard user == s["user_id"].int, chat == s["chat_id"].int else {   // a stranger: say nothing
            _ = try? DB.audit("chat.ignored", ["user": .int(user)])
            return []
        }
        // Telegram does not send this message again (pollOnce has advanced the offset), so it gets an answer even when the database fails.
        _ = try? change { s in
            s["last_seen"] = .double(now())
            if s["restart_pending"].truthy { s["restart_pending"] = false }
        }
        if s["restart_pending"].truthy {
            _ = try? reply("Studio restarted to load updates. Your conversation is still here.")
        }
        do {
            switch text.trimmed {
            case "/status":
                let st = try AppState.overview()
                let dec = st["decisions"].arr.count
                return try reply(st["status"].s + (dec > 0 ? "\n\n\(dec) item(s) need your decision." : "\n\nNothing needs you."))
            case "/new", "/reset":
                try change { s in s["session"] = nil }
                return try reply("Started a fresh conversation.")
            case "/help", "/start":
                return try reply("Ask in plain words: status, queue work, change models per app or OS, pause, start. /status is instant, /new starts a fresh conversation. Release approvals stay on the Mac.")
            default:
                _ = try? api("sendChatAction", ["chat_id": .int(chat), "action": "typing"], 10)
                let sess = s["session"]
                let pref = s["provider"].str ?? "auto"
                let preferred = pref == "auto" ? (sess["provider"].str ?? Providers.names().first ?? "claude") : pref
                let resume = sess["at"].dbl > now() - sessionTTL && sess["provider"].s == preferred ? sess["id"].str : nil
                let (answerText, sid, used) = try answer(text, resume, preferred)
                let stored = try? change { s -> Bool in
                    guard s["user_id"].int == user else { return false }
                    s["session"] = sid.map { ["id": J($0), "provider": J(used), "at": .double(now())] } ?? .null
                    let turn: [JSON] = [["role": "user", "text": J(text)], ["role": "assistant", "text": J(answerText)]]
                    s["history"] = .array(Array((s["history"].arr + turn).suffix(40)))
                    return true
                }
                // An answer that could not be stored still goes out: the agent may have queued work, and "could not answer" would hide that.
                // Unpaired while it was written, it stays on the Mac.
                guard try stored ?? (DB.kvGet(kvKey)["user_id"].int == user) else { return [] }
                _ = try? DB.audit("chat.answer", actor: "chat:telegram", ["provider": J(used)])
                return try reply(answerText)
            }
        } catch {
            return try reply("Sorry, I could not answer: \("\(error)".cut(300))")
        }
    }

    /// Telegram takes 4096 UTF-16 units per message. A longer text is split at line ends, and a longer line wherever it has to be.
    static func chunks(_ t: String, limit: Int = 3900) -> [String] {
        var out: [String] = [], rest = Substring(t)
        while rest.utf16.count > limit {
            var end = rest.startIndex, used = 0
            while used + rest[end].utf16.count <= limit { used += rest[end].utf16.count; rest.formIndex(after: &end) }
            if end == rest.startIndex { rest.formIndex(after: &end) }                  // a single character longer than that
            if let line = rest[..<end].lastIndex(where: \.isNewline), !rest[end].isNewline { end = line }
            out.append(String(rest[..<end]))
            rest = rest[end...]
            if rest.first?.isNewline == true { rest.removeFirst() }
        }
        out = (out + [String(rest)]).filter { !$0.trimmed.isEmpty }                    // Telegram refuses an empty message
        return out.isEmpty ? ["(the answer is empty)"] : out
    }

    /// One long-poll round: fetch updates after the stored offset, handle each, advance the offset.
    static func pollOnce(timeout: Int = 50) throws -> Int {
        let s = load()
        let ups = try api("getUpdates", ["offset": .int(s["offset"].int), "timeout": .int(timeout), "allowed_updates": ["message"]], Double(timeout + 15)).arr
        for u in ups {
            try change { s in s["offset"] = .int(u["update_id"].int + 1) }      // advance first: a crashing message is not retried forever
            do { try handle(u) } catch { _ = try? DB.audit("chat.error", ["error": J("\(error)".cut(200))]) }
        }
        return ups.count
    }

    /// The loop the login item runs. Backs off on network errors; exits when the token is gone or rejected.
    /// Why the phone chat may not run, by `security.phone.allowed`, which an organisation can fix (Managed).
    static func barred() -> String? {
        Config.get("security.phone.allowed") == false ? "phone chat is not allowed on this Mac (security.phone.allowed)" : nil
    }

    public static func run(log: (String) -> Void = { print($0); fflush(stdout) }) throws {
        guard !(tokenStore.get() ?? "").isEmpty else { throw StudioError.value("no Telegram bot token (run `studio phone setup`)") }
        _ = try? api("deleteWebhook", [:], 20)                       // polling and webhooks are exclusive
        log("OK: phone chat running as @\(load()["bot"].s)")
        var backoff = 2.0
        while true {
            if let why = barred() { return log("OK: ended, \(why)") }                // a good end, so that the login item does not start it again
            do {
                _ = try pollOnce()
                backoff = 2
            } catch StudioError.value(let e) {
                log("FAIL: \(e)")
                throw StudioError.value(e)
            } catch {
                log("network: \("\(error)".cut(120)); retrying in \(Int(backoff))s")
                Thread.sleep(forTimeInterval: backoff)
                backoff = min(backoff * 2, 300)
            }
        }
    }

    // ---------------------------------------------------------------- login item

    static var plistPath: String { Files.join(NSHomeDirectory(), "Library", "LaunchAgents", "\(label).plist") }

    public static func start() throws -> String {
        if let why = barred() { throw StudioError.value(why) }
        guard !load()["bot"].s.isEmpty else { throw StudioError.value("set up the bot first (`studio phone setup`)") }
        let logf = Files.join(Config.gsHome(), "logs", "chat.log")
        try Files.mkdir((logf as NSString).deletingLastPathComponent)
        let plist: [String: Any] = ["Label": label, "ProgramArguments": [Config.studioBin(), "phone", "run"], "RunAtLoad": true,
                                    "KeepAlive": ["SuccessfulExit": false], "ThrottleInterval": 30,
                                    "EnvironmentVariables": ["GAME_STUDIO_HOME": Config.gsHome(), "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"],
                                    "StandardOutPath": logf, "StandardErrorPath": logf, "ProcessType": "Background"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try Files.mkdir((plistPath as NSString).deletingLastPathComponent)
        _ = Sh.run(["launchctl", "bootout", "gui/\(getuid())/\(label)"], timeout: 20)
        try data.write(to: URL(fileURLWithPath: plistPath))
        let r = Sh.run(["launchctl", "bootstrap", "gui/\(getuid())", plistPath], timeout: 20)
        if r.code != 0 { throw StudioError.value("launchctl: \(r.text.cut(200))") }
        _ = try? DB.audit("chat.start")
        return "phone chat started (keeps running after restarts; log: \(logf))"
    }

    public static func stop() -> String {
        _ = Sh.run(["launchctl", "bootout", "gui/\(getuid())/\(label)"], timeout: 20)
        try? FileManager.default.removeItem(atPath: plistPath)
        _ = try? DB.audit("chat.stop")
        return "phone chat stopped"
    }

    // ---------------------------------------------------------------- Keychain

    /// Read (read: true) or write/delete (value nil) the bot token in the login Keychain.
    @discardableResult
    static func keychain(_ value: String?, read: Bool) -> String? {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "game-studio.telegram",
                                   kSecAttrAccount as String: "bot-token"]
        if read {
            var q = base
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
        SecItemDelete(base as CFDictionary)
        if let v = value {
            var q = base
            q[kSecValueData as String] = Data(v.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
        return value
    }
}
