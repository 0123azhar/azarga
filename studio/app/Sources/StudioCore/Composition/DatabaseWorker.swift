// The background thread for the window's database work: the window never blocks, and one SQLite connection is reused.
import Foundation

/// Runs jobs one after the other, in the order they came.
public final class DatabaseWorker: Thread {
    private let cond = NSCondition()
    private var jobs: [(name: String, run: () -> Void)] = []

    /// A job with a name is skipped while another of that name still waits. The window asks for a refresh every 5 seconds, and a slow job
    /// (a build, or macOS asking the owner whether the app may read a disk) must not leave hundreds of them in front of the next click.
    public func run(_ name: String = "", _ job: @escaping () -> Void) {
        cond.lock()
        if name.isEmpty || !jobs.contains(where: { $0.name == name }) { jobs.append((name, job)) }
        cond.signal()
        cond.unlock()
    }

    public override func main() {
        while true {
            cond.lock()
            while jobs.isEmpty { cond.wait() }
            let job = jobs.removeFirst()
            cond.unlock()
            autoreleasepool { job.run() }   // this thread never exits: without a pool every Pipe/Process a job makes leaks its file handles
        }
    }
}
