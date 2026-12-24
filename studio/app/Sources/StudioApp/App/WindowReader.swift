// Reads for the windows beside the main one. They have a thread of their own: the store's can be busy for a while (a merge, a new app), and what
// the code window reads from git would keep "Pause everything" waiting.
import Foundation
import StudioCore

enum WindowReader {
    private static let worker: DatabaseWorker = {
        let w = DatabaseWorker()
        w.name = "studio-app-windows"
        w.start()
        return w
    }()

    /// Run `body` off the main thread and hand its result to `done` on it. With a `name` it is skipped while the same read still waits.
    static func read<T>(named name: String = "", _ body: @escaping () throws -> T, _ done: @escaping (Result<T, Error>) -> Void) {
        worker.run(name) {
            let r = Result { try body() }
            DispatchQueue.main.async { done(r) }
        }
    }
}
