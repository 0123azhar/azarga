// For answers that need other programs or a slow disk: ask them all at once, go on meanwhile, and keep what they said for the next round.
@_spi(Internal) import SwilChainCore
import Foundation

/// Runs the jobs at the same time, as many as this Mac has cores, and gives their results in order.
func together<T>(_ jobs: [() -> T]) -> [T] {
    var out = [T?](repeating: nil, count: jobs.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
        let r = jobs[i]()
        lock.withLock { out[i] = r }
    }
    return out.map { $0! }
}

/// A job on another thread. `value` waits for its result.
final class Beside<T> {
    private let done = DispatchGroup()
    private var result: T?

    init(_ job: @escaping () -> T) { DispatchQueue.global(qos: .userInitiated).async(group: done) { [self] in result = job() } }

    var value: T { done.wait(); return result! }
}

/// Values that were read lately, by key. The first one is waited for, and so is one that has become too old. Between the two, a value that is
/// due is given at once and read again on another thread: the window asks every few seconds, and what waits behind it are the owner's clicks.
/// `oldest` says how old they are, for the caller to show.
final class Lately {
    private static let worker: DatabaseWorker = {
        let w = DatabaseWorker()
        w.name = "studio-lately"
        w.start()
        return w
    }()
    private let lock = NSLock()
    private var kept: [String: (at: Date, value: JSON)] = [:], round = 0

    /// A value is due after `due` seconds and too old after `old`. `read` gets the one from before, for what it cannot find out now.
    func value(_ key: String, due: TimeInterval, old: TimeInterval, _ read: @escaping (JSON?) -> JSON) -> JSON {
        let (last, asked) = lock.withLock { (kept[key], round) }
        let age = last.map { Date().timeIntervalSince($0.at) } ?? .infinity
        if let last, age < due { return last.value }
        // A value is forgotten because something changed, so what a read from before that finds is not kept.
        let renew = { [self] () -> JSON in
            let v = read(last?.value)
            lock.withLock { if round == asked { kept[key] = (Date(), v) } }
            return v
        }
        guard let last, age < old else { return renew() }
        Lately.worker.run("\(ObjectIdentifier(self)) \(key)") { _ = renew() }
        return last.value
    }

    func forget() { lock.withLock { kept = [:]; round += 1 } }

    /// When the oldest of them was read.
    var oldest: Date? { lock.withLock { kept.values.map(\.at).min() } }
}
