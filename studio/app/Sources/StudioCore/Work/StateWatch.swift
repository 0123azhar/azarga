// Decides whether a timer round of the window reads the studio's state again (AppState.state).
@_spi(Internal) import SwilChainCore
import Foundation

/// Reading the whole state takes about a third of a second, and the app stays open for days. So while no work runs, a round reads it only
/// when there can be news: another program or thread changed the database, a setting changed, or an app connected or left. Every 30 seconds
/// it reads it anyway, for what this cannot see (folders, disks, servers). The window's own actions refresh it themselves.
public final class StateWatch {
    private var seen: [Double] = [], read = Date.distantPast, ran = false
    public init() {}

    /// Whether to read the state now. Call it on the thread that reads the state: SQLite counts the changes made by all other connections.
    public func due(at now: Date = Date()) -> Bool {
        let changes = (try? DB.one("PRAGMA data_version"))?["data_version"].dbl ?? 0, running = Scheduler.isRunning()
        let latest = [changes, Files.mtime(Files.join(Config.home(), "config.json")), Files.mtime(Presence.dir())]
        let due = running || ran || latest != seen || now.timeIntervalSince(read) >= 30
        ran = running
        if due { (seen, read) = (latest, now) }
        return due
    }

    /// The state could not be read: the next round tries again.
    public func failed() { seen = [] }
}
