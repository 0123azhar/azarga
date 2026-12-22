// Telegram phone chat against a fake Bot API and a fake model: pairing, strangers ignored, answers, sessions, offsets.
import Foundation
@testable import StudioCore
import XCTest

final class ChatBotTests: Base {
    var sent: [JSON] = [], updates: [JSON] = [], asked: [(String, String?, String)] = []
    var token: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = try project()
        sent = []; updates = []; asked = []; token = nil
        ChatBot.tokenStore = (get: { [unowned self] in token }, set: { [unowned self] in token = $0 })
        ChatBot.api = { [unowned self] method, params, _ in
            switch method {
            case "getMe":
                guard token == "123456:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" else { throw StudioError.value("Telegram rejected the bot token") }
                return ["username": "demo_studio_bot"]
            case "getUpdates":
                let off = params["offset"].int
                return .array(updates.filter { $0["update_id"].int >= off })
            case "sendMessage": sent.append(params); return ["message_id": 1]
            default: return true
            }
        }
        ChatBot.answer = { [unowned self] text, session, provider in
            asked.append((text, session, provider))
            return ("answer to \(text)", "sess-1", provider)
        }
    }

    func msg(_ id: Int, _ text: String, user: Int = 42, chat: Int = 42, type: String = "private") -> JSON {
        ["update_id": .int(id), "message": ["text": J(text), "chat": ["id": .int(chat), "type": J(type)], "from": ["id": .int(user), "username": "owner"]]]
    }
    var lastText: String { sent.last?["text"].s ?? "" }

    func testSetupPairAnswerAndIgnoreStrangers() throws {
        XCTAssertThrowsError(try ChatBot.setup(token: "nope"))
        XCTAssertThrowsError(try ChatBot.setup(token: "999999:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"))       // rejected by Telegram
        XCTAssertNil(token)                                                                              // and not kept
        let (bot, code) = try ChatBot.setup(token: "123456:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        XCTAssertEqual(bot, "demo_studio_bot")
        XCTAssertEqual(ChatBot.status()["pair_code"].s, code)

        try ChatBot.handle(msg(1, "hello"))
        XCTAssertTrue(lastText.contains("not paired"))
        try ChatBot.handle(msg(2, "/pair \(code)", type: "group"))
        XCTAssertEqual(sent.count, 1)                                                                    // groups never answered
        try ChatBot.handle(msg(3, "/pair \(code)"))
        XCTAssertTrue(lastText.hasPrefix("Paired"))
        XCTAssertTrue(ChatBot.status()["paired"].truthy)

        let before = sent.count
        try ChatBot.handle(msg(4, "what is the studio doing?", user: 7, chat: 7))
        XCTAssertEqual(sent.count, before)                                                               // stranger: silence
        XCTAssertTrue(try dumpRows("SELECT * FROM audit WHERE event='chat.ignored'").contains("7"))

        try ChatBot.handle(msg(5, "what is the studio doing?"))
        XCTAssertEqual(lastText, "answer to what is the studio doing?")
        XCTAssertNil(asked.last?.1)
        try ChatBot.handle(msg(6, "and the other app?"))
        XCTAssertEqual(asked.last?.1, "sess-1")                                                          // conversation continues
        try ChatBot.handle(msg(7, "/new"))
        try ChatBot.handle(msg(8, "fresh"))
        XCTAssertNil(asked.last?.1)
        try ChatBot.handle(msg(9, "/status"))
        XCTAssertTrue(lastText.contains("studio"))
        XCTAssertEqual(asked.count, 3)                                                                   // /status needs no model
    }

    func testWrongCodesVoidPairingAndPollingAdvancesOffset() throws {
        let (_, code) = try ChatBot.setup(token: "123456:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        for i in 0..<5 { try ChatBot.handle(msg(i, "/pair 000000" == "/pair \(code)" ? "/pair 111111" : "/pair 000000")) }
        XCTAssertTrue(lastText.contains("Too many"))
        try ChatBot.handle(msg(9, "/pair \(code)"))
        XCTAssertFalse(ChatBot.status()["paired"].truthy)
        let c2 = try ChatBot.newPairing()
        updates = [msg(20, "/pair \(c2)"), msg(21, "hi")]
        XCTAssertEqual(try ChatBot.pollOnce(timeout: 0), 2)
        XCTAssertEqual(ChatBot.load()["offset"].int, 22)
        XCTAssertEqual(try ChatBot.pollOnce(timeout: 0), 0)                                              // nothing handled twice
        XCTAssertEqual(lastText, "answer to hi")
        try ChatBot.unpair()
        XCTAssertFalse(ChatBot.status()["paired"].truthy)
    }

    /// The phone service handles a message in its own process while the owner unpairs in the app.
    func testUnpairingDuringAMessageIsNotUndoneByIt() throws {
        let (_, code) = try ChatBot.setup(token: "123456:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        try ChatBot.handle(msg(1, "/pair \(code)"))
        ChatBot.markRestarted()
        let api = ChatBot.api
        ChatBot.api = { method, params, timeout in
            if params["text"].s.hasPrefix("Studio restarted") { try ChatBot.unpair() }
            return try api(method, params, timeout)
        }
        try ChatBot.handle(msg(2, "/new"))
        XCTAssertFalse(ChatBot.status()["paired"].truthy)
        let asks = asked.count
        try ChatBot.handle(msg(3, "queue a release"))
        XCTAssertEqual(asked.count, asks)                                                                // no longer controls the studio
    }

    /// Telegram sends a message once, so a failing database must not swallow it, or an answer that may have queued work.
    func testMessagesAreAnsweredWhenTheDatabaseRefusesWrites() throws {
        let (_, code) = try ChatBot.setup(token: "123456:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        try refuseWrites(to: ChatBot.kvKey)
        try ChatBot.handle(msg(1, "/pair \(code)"))
        XCTAssertTrue(lastText.contains("not paired. Send the code again"), lastText)
        try allowWrites()
        try ChatBot.handle(msg(2, "/pair \(code)"))
        XCTAssertTrue(lastText.hasPrefix("Paired"), lastText)
        try ChatBot.handle(msg(3, "hello"))

        try refuseWrites(to: ChatBot.kvKey)
        try ChatBot.handle(msg(4, "queue a release"))
        XCTAssertEqual(lastText, "answer to queue a release")
        try ChatBot.handle(msg(5, "/new"))                                         // the conversation it should forget is still stored
        XCTAssertTrue(lastText.hasPrefix("Sorry, I could not answer"), lastText)
        try allowWrites()

        ChatBot.answer = { [unowned self] text, _, provider in                     // unpaired in the app while the answer is written
            try ChatBot.unpair()
            try refuseWrites(to: ChatBot.kvKey)
            return ("answer to \(text)", "sess-2", provider)
        }
        let before = sent.count
        try ChatBot.handle(msg(6, "what is new?"))
        XCTAssertEqual(sent.count, before)
    }

    func testLongRepliesAreSplit() {
        let long = (0..<300).map { "line \($0) " + String(repeating: "x", count: 30) }.joined(separator: "\n")
        let parts = ChatBot.chunks(long)
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 3900 })
        XCTAssertEqual(parts.joined(separator: "\n"), long)
    }

    // The end of a line over 3900 characters was dropped, and Telegram, which counts an emoji as two, refused a message full of them.
    func testALongLineIsSplitAndNothingIsLost() {
        let line = String(repeating: "a", count: 9_000), emoji = String(repeating: "🎮", count: 3_000)
        for text in [line, emoji, "first\n" + line + "\nlast", "\n" + line] {
            let parts = ChatBot.chunks(text)
            XCTAssertTrue(parts.allSatisfy { !$0.isEmpty && $0.utf16.count <= 3900 }, "\(parts.map(\.utf16.count))")
            XCTAssertEqual(parts.joined().filter { !$0.isNewline }, text.filter { !$0.isNewline })
        }
        XCTAssertEqual(ChatBot.chunks("first\n" + line).first, "first")
        XCTAssertEqual(ChatBot.chunks("a" + String(repeating: "\u{301}", count: 5_000)).count, 1)          // one character: no way to split it
        XCTAssertEqual(ChatBot.chunks("one\ntwo"), ["one\ntwo"])
        XCTAssertEqual(ChatBot.chunks("  \n"), ["(the answer is empty)"])
    }

    func testRestartNoticeAndHistorySurviveSessionResume() throws {
        let (_, code) = try ChatBot.setup(token: "123456:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        try ChatBot.handle(msg(1, "/pair \(code)"))
        ChatBot.markRestarted()
        try ChatBot.handle(msg(2, "hello"))
        XCTAssertTrue(sent.contains { $0["text"].s.contains("restarted to load updates") })
        XCTAssertEqual(ChatBot.load()["history"].arr.first?["text"].s, "hello")
        try ChatBot.handle(msg(3, "again"))
        XCTAssertEqual(asked.last?.1, "sess-1")
        XCTAssertFalse(ChatBot.load()["restart_pending"].truthy)
    }
}
