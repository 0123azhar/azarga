// Learned stages for the deterministic pipeline. Small, transparent models trained on demand from outcomes the studio itself
// recorded (routing outcomes, device-run and owner results), so there are no opaque weights to drift or migrate: delete the
// examples and the model is gone. They cost no tokens and may only add caution — raise an evidence requirement or a model
// tier — never lower what a rule, the owner or an agent set.
//
// - needs: does an acceptance criterion need a physical device / a person to observe it? Logistic regression over word
//   n-grams (seed examples + labels learned from device and owner results), fused with nearest neighbours in the embedding
//   space when the Core ML sentence model is installed.
// - routing: P(verified) for a provider/model on a step, from the `routing` table's outcomes. It blends into the router's
//   success estimate once enough outcomes exist, and moves a step one tier up when the cheaper tier is predicted to fail.
@_spi(Internal) import SwilChainCore
import Foundation

/// Logistic regression over named sparse features, trained by SGD with L2 shrinkage. Deterministic for a given data order.
struct Logistic {
    var w: [String: Double] = [:]
    var b = 0.0
    var samples = 0.0

    func p(_ x: Set<String>) -> Double { 1 / (1 + exp(-x.reduce(b) { $0 + (w[$1] ?? 0) })) }

    /// Features of `x` this model has learned weights for; an answer about unknown words is no answer.
    func known(_ x: Set<String>) -> Int { x.reduce(0) { $0 + (w[$1] == nil ? 0 : 1) } }

    mutating func fit(_ data: [(x: Set<String>, y: Double, weight: Double)], epochs: Int = 30, rate: Double = 0.3, l2: Double = 1e-3) {
        samples = data.reduce(0) { $0 + $1.weight }
        for e in 0..<epochs {
            let lr = rate / (1 + Double(e) * 0.15)
            for d in data {
                let g = (p(d.x) - d.y) * d.weight * lr
                b -= g
                for f in d.x { w[f] = (w[f] ?? 0) * (1 - lr * l2) - g }
            }
        }
    }
}

public enum Learn {
    static let stop: Set<String> = ["the", "an", "and", "or", "of", "to", "in", "on", "at", "for", "is", "are", "be", "it", "its", "with",
                                    "when", "that", "this", "as", "by", "from", "then", "all", "any", "each", "every", "app", "user", "can"]
    private static let lock = NSLock()

    static func stem(_ s: String) -> String {
        for suf in ["ing", "ed", "es", "s"] where s.count > suf.count + 3 && s.hasSuffix(suf) && !s.hasSuffix("ss") { return String(s.dropLast(suf.count)) }
        return s
    }

    /// Unigrams, adjacent bigrams and 4-letter prefixes of longer words (a cheap subword signal: ringtone ~ rings, vibration ~ vibrates).
    static func grams(_ text: String) -> Set<String> {
        let w = Rx("[a-z0-9]+").all(text.lowercased()).map { stem($0[0]) }.filter { $0.count >= 2 && !stop.contains($0) }
        return Set(w.map { "w:" + $0 } + zip(w, w.dropFirst()).map { "b:\($0)_\($1)" } + w.filter { $0.count >= 6 }.map { "p:" + $0.prefix(4) })
    }

    // ------------------------------------------------------------------ needs: device / owner evidence per criterion

    /// Seed examples: (criterion, needs a physical device, needs a person to observe the result).
    static let needsSeed: [(String, Int, Int)] = [
        ("Camera preview shows the live feed", 1, 0), ("Location updates arrive while walking outdoors", 1, 0),
        ("Bluetooth accessory connects and reconnects after a restart", 1, 0), ("Push notification arrives when the app is closed", 1, 0),
        ("Background refresh runs overnight", 1, 0), ("In-app purchase completes with a sandbox account", 1, 0),
        ("Face ID unlocks the vault", 1, 0), ("HealthKit steps import for today", 1, 0), ("Shake gesture is detected by the motion sensor", 1, 0),
        ("Game holds 60 frames per second on an iPhone", 1, 0), ("Memory stays under 200 MB during a level", 1, 0),
        ("Battery use stays low over an hour of play", 1, 0), ("Microphone records an audio clip", 1, 0),
        ("Widget updates on the home screen", 1, 0), ("Live Activity shows on the lock screen", 1, 0),
        ("Tilting the device steers the ship", 1, 0), ("Game Center sign-in shows the access point", 1, 0),
        ("Saves sync between devices through iCloud", 1, 0), ("Scanning an NFC tag opens the item", 1, 0),
        ("Notification permission prompt appears on first launch", 1, 0), ("Timer keeps running after the screen locks", 1, 0),
        ("The alarm rings at the set time while the phone is locked", 1, 1), ("The notification banner appears on the lock screen", 1, 1),
        ("The phone vibrates when the timer finishes", 1, 1), ("Music is audible through the speaker", 1, 1),
        ("The sound plays even in silent mode", 1, 1), ("The player hears the countdown voice", 1, 1),
        ("Haptic feedback is felt on each hit", 1, 1), ("The chime sounds when the round ends", 1, 1), ("Animations feel smooth while scrolling", 1, 1),
        ("Tapping plus increments the counter", 0, 0), ("The score resets when a new game starts", 0, 0),
        ("Settings persist after relaunch", 0, 0), ("An invalid email shows an error message", 0, 0), ("The list sorts by date", 0, 0),
        ("Progress saves in a versioned format with a tested migration", 0, 0), ("Every button has a VoiceOver label", 0, 0),
        ("Text scales with Dynamic Type", 0, 0), ("The level loads from its JSON file", 0, 0), ("Undo restores the previous move", 0, 0),
        ("The timer counts down from 25 minutes", 0, 0), ("The app builds for iOS and macOS", 0, 0), ("Search filters items by name", 0, 0),
        ("Export writes a CSV file", 0, 0), ("Dark mode uses the accent colour", 0, 0), ("High scores are ranked highest first", 0, 0),
        ("Keyboard arrows move the player on the Mac", 0, 0), ("The parser rejects malformed input", 0, 0),
        // the same vocabulary in ordinary UI and logic, so words like screen, shows, player or complete do not imply hardware
        ("The game over screen shows the final score", 0, 0), ("A completed level unlocks the next one", 0, 0),
        ("The profile screen shows the player's name", 0, 0), ("The pause menu appears when the game is paused", 0, 0),
        ("The home screen lists recent items", 0, 0), ("The player moves one tile per swipe", 0, 0),
        ("The player's lives reset when a new game starts", 0, 0), ("An offline error message appears without a connection", 0, 0),
        ("Purchase buttons show prices from the product catalog", 0, 0), ("Renaming a profile updates it everywhere", 0, 0),
        ("The settings screen shows the current theme", 0, 0), ("Completing the tutorial hides it on later launches", 0, 0),
    ]
    static let examplesKey = "learn_needs_examples"

    /// Remember a labelled criterion. Strong labels (weight 1) come from device runs and owner results; QA's or the auditor's
    /// opinion is weak (0.5). Capped, oldest dropped.
    static func label(_ text: String, device: Bool, owner: Bool, weight: Double, source: String) {
        let t = text.trimmed.cut(300)
        guard !t.isEmpty, Config.get("learn.needs.enabled") != .bool(false) else { return }
        try? DB.tx {
            var ex = try DB.kvGet(examplesKey).arr
            ex.removeAll { $0["t"].s == t && $0["src"].s == source }
            ex.append(["t": J(t), "d": .int(device ? 1 : 0), "o": .int(owner ? 1 : 0), "w": .double(weight), "src": J(source), "ts": .double(now())])
            try DB.kvSet(examplesKey, .array(Array(ex.suffix(400))))
        }
    }

    private static var needsCache: (key: String, device: Logistic, owner: Logistic)?
    private static var vectors: [String: [Float]] = [:]

    static func needsData() -> [(t: String, d: Double, o: Double, w: Double)] {
        needsSeed.map { ($0.0, Double($0.1), Double($0.2), 1.0) }
            + ((try? DB.kvGet(examplesKey).arr) ?? []).map { ($0["t"].s, $0["d"].dbl, $0["o"].dbl, max(0.1, $0["w"].dbl)) }
    }

    /// Class-balanced fit: people-only observations are the rare class, so each side carries half the total weight.
    static func balanced(_ data: [(x: Set<String>, y: Double, weight: Double)]) -> Logistic {
        let all = data.reduce(0) { $0 + $1.weight }, pos = data.reduce(0) { $0 + ($1.y >= 0.5 ? $1.weight : 0) }
        var m = Logistic()
        m.fit(pos > 0 && pos < all ? data.map { ($0.x, $0.y, $0.weight * all / (2 * ($0.y >= 0.5 ? pos : all - pos))) } : data)
        return m
    }

    /// P(needs a physical device), P(needs a person to observe it) and how it was decided, or nil when the models have no
    /// opinion (disabled, or the text shares almost nothing with what they learned).
    static func needs(_ text: String) -> (device: Double, owner: Double, basis: String)? {
        guard Config.get("learn.needs.enabled") != .bool(false) else { return nil }
        let data = needsData(), x = grams(text)
        let key = sha256Hex(J(data.map { ["t": J($0.t), "d": J($0.d), "o": J($0.o), "w": J($0.w)] }).dump())
        lock.lock()
        if needsCache?.key != key {
            let x = data.map { grams($0.t) }
            needsCache = (key, balanced(zip(x, data).map { ($0, $1.d, $1.w) }), balanced(zip(x, data).map { ($0, $1.o, $1.w) }))
        }
        let (md, mo) = (needsCache!.device, needsCache!.owner)
        lock.unlock()
        guard md.known(x) >= 2 else { return nil }
        var pd = md.p(x), po = mo.p(x), basis = "n-gram model"
        if let k = knn(text, data) {                              // meaning, not just shared words, when the embedder is installed
            pd = (pd + k.device) / 2
            po = (po + k.owner) / 2
            basis = "n-gram + embedding models"
        }
        return (pd, po, basis)
    }

    /// Similarity-weighted vote of the nearest labelled examples (cosine ≥ 0.6, at least 3 neighbours).
    static func knn(_ text: String, _ data: [(t: String, d: Double, o: Double, w: Double)]) -> (device: Double, owner: Double)? {
        guard let e = Embed.current, let q = e.embed(text, query: false) else { return nil }
        var near: [(Double, Double, Double, Double)] = []
        for r in data {
            lock.lock()
            var v = vectors[r.t]
            lock.unlock()
            if v == nil, let nv = e.embed(r.t, query: false) { v = nv; lock.lock(); vectors[r.t] = nv; lock.unlock() }
            guard let v, v.count == q.count else { continue }
            let c = Double(zip(q, v).reduce(Float(0)) { $0 + $1.0 * $1.1 })
            if c >= 0.6 { near.append((c, r.d, r.o, r.w)) }
        }
        let top = near.sorted { $0.0 > $1.0 }.prefix(5)
        guard top.count >= 3 else { return nil }
        let sum = top.reduce(0) { $0 + $1.0 * $1.3 }
        return (top.reduce(0) { $0 + $1.0 * $1.3 * $1.1 } / sum, top.reduce(0) { $0 + $1.0 * $1.3 * $1.2 } / sum)
    }

    // ------------------------------------------------------------------ routing: P(verified) per provider/model and step

    static func routeFeatures(provider: String, model: String, specialist: String, step: String, kind: String, risk: String,
                              platforms: [String]) -> Set<String> {
        var f: Set<String> = ["p:\(provider)", "m:\(provider)/\(model)", "s:\(specialist)", "n:\(step)", "k:\(kind)", "r:\(risk)",
                              "ps:\(provider)|\(specialist)", "pn:\(provider)|\(step)", "pk:\(provider)|\(kind)", "mr:\(model)|\(risk)", "mn:\(model)|\(step)"]
        for pl in platforms { f.insert("pl:\(pl)"); f.insert("pp:\(provider)|\(pl)") }
        return f
    }

    private static var routeCache: (key: String, model: Logistic)?

    /// The routing model, or nil when off or trained on fewer than `learn.routing.min_samples` decided routes.
    static func routeModel() -> Logistic? {
        let cfg = Config.get("learn.routing")
        guard cfg["enabled"] != .bool(false),
              let s = try? DB.one("SELECT COUNT(*) n, MAX(id) m, SUM(outcome='verified') v FROM routing WHERE provider!='' AND outcome IN ('verified','rejected','failed')"),
              s["n"].int >= max(1, cfg["min_samples"].optInt ?? 40) else { return nil }
        let rows = (try? DB.q("SELECT provider, model, specialist, node, inputs, outcome FROM routing WHERE provider!='' AND outcome IN "
            + "('verified','rejected','failed') ORDER BY id DESC LIMIT 3000")) ?? []
        let key = sha256Hex(J(rows).dump())
        lock.lock()
        let cached = routeCache?.key == key ? routeCache!.model : nil
        lock.unlock()
        if let cached { return cached }
        var m = Logistic()
        m.fit(rows.reversed().map { r in
            let i = JSON.parse(r["inputs"].s) ?? [:]
            return (routeFeatures(provider: r["provider"].s, model: r["model"].s, specialist: r["specialist"].s,
                                  step: String(r["node"].s.split(separator: ":").first ?? ""), kind: i["kind"].s, risk: i["risk"].s,
                                  platforms: i["platforms"].strings), r["outcome"].s == "verified" ? 1 : 0, 1)
        }, epochs: 12, rate: 0.1)
        lock.lock()
        routeCache = (key, m)                                     // no DB call is ever made while holding the lock
        lock.unlock()
        return m
    }

    /// Learned-model status for `studio proof` and the owner tool.
    public static func status() -> JSON {
        let ex = (try? DB.kvGet(examplesKey).arr) ?? []
        return ["needs": ["enabled": .bool(Config.get("learn.needs.enabled") != .bool(false)), "seed_examples": .int(needsSeed.count),
                          "learned_examples": .int(ex.count), "embedding": .bool(Embed.current != nil)],
                "routing": ["enabled": .bool(Config.get("learn.routing")["enabled"] != .bool(false)),
                            "trained_on": .int(Int(routeModel()?.samples ?? 0)), "min_samples": J(Config.get("learn.routing")["min_samples"])]]
    }
}
