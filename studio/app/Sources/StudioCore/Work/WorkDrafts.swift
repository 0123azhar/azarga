// The work that the owner is describing and has not queued yet. The app keeps it outside the view, so it outlives the page and the window.
@_spi(Internal) import SwilChainCore
import Foundation

public struct WorkDraft: Equatable {
    public var title = "", kind = "feature", os = ""
    public init() {}

    public var isEmpty: Bool { title.trimmed.isEmpty }

    /// The OS the work is for, "" for all. One that the app has stopped building for counts as not chosen.
    public func os(among offered: [String]) -> String { offered.contains(os) ? os : "" }
}

/// One draft per app.
public struct WorkDrafts {
    private var all: [String: WorkDraft] = [:]
    public init() {}

    public subscript(app: String) -> WorkDraft {
        get { all[app] ?? WorkDraft() }
        set { all[app] = newValue }
    }

    /// Hand the draft over to be queued. Its text leaves the box; what kind of work it is and for which OS stay chosen for the next one.
    public mutating func take(_ app: String) -> WorkDraft {
        let draft = self[app]
        self[app].title = ""
        return draft
    }

    /// It was not queued: its text is back in the box, before what the owner has typed since.
    public mutating func putBack(_ app: String, _ draft: WorkDraft) {
        let typed = self[app]
        self[app] = draft
        if !typed.isEmpty { self[app].title += "\n" + typed.title }
    }
}
