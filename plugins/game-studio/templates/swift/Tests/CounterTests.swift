import XCTest
@testable import {{PRODUCT}}

final class CounterTests: XCTestCase {
    func testStartsAtZero() {
        XCTAssertEqual(Counter().value, 0)
    }

    func testIncrement() {
        var c = Counter()
        c.increment()
        c.increment(by: 2)
        XCTAssertEqual(c.value, 3)
    }
}
