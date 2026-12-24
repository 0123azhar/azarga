// What the owner is typing in "Describe new work", for as long as the app runs: neither another page nor a closed window loses it.
import StudioCore
import SwiftUI

final class Drafts: ObservableObject {
    static let shared = Drafts()
    @Published var all = WorkDrafts()
}
