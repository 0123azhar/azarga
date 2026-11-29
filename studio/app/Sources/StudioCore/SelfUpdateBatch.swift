import Foundation

/// Groups self-updates into one guarded install/relaunch cycle.
public final class SelfUpdateBatch {
    public typealias Action = () throws -> Void
    private let lock = NSLock()
    private var pending: [Action] = []
    private var saved = false
    public init() {}
    public var count: Int { lock.lock(); defer { lock.unlock() }; return pending.count }
    public func enqueue(_ install: @escaping Action) { lock.lock(); pending.append(install); lock.unlock() }
    @discardableResult
    public func flush(saveRestorePoint: Action, relaunch: Action) throws -> Int {
        lock.lock(); let batch = pending; pending.removeAll(); let needsSave = !saved && !batch.isEmpty; if needsSave { saved = true }; lock.unlock()
        guard !batch.isEmpty else { return 0 }
        do {
            if needsSave { try saveRestorePoint() }
            for install in batch { try install() }
            try relaunch()
            lock.lock(); saved = false; lock.unlock()
            return batch.count
        } catch {
            lock.lock(); pending.insert(contentsOf: batch, at: 0); if needsSave { saved = false }; lock.unlock(); throw error
        }
    }
}
