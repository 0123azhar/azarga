/// Keep rules in plain value types like this one: deterministic and unit-tested, separate from views.
struct Counter: Equatable, Sendable {
    private(set) var value = 0

    mutating func increment(by step: Int = 1) {
        value += step
    }
}
