import XCTest
@testable import healthr

final class DemoTests: XCTestCase {
    // The approved design says closing a card returns to its predecessor.
    func testClosingReturnsToThePreviousCard() {
        var flow = DemoFlow()
        flow.open(.camera)
        flow.open(.meal)
        flow.close()
        XCTAssertEqual(flow.stack, [.camera])
        flow.close()
        XCTAssertEqual(flow.stack, [])
    }

    // The approved preview specifies ingredient steps and portion dial values.
    func testMealAmountsAndPortionSteps() {
        var meal = DemoMeal()
        XCTAssertEqual(meal.calories, 321)
        meal.adjust(0, direction: -1)
        XCTAssertEqual(meal.rows[0].1, 70)
        meal.adjust(1, direction: -1)
        XCTAssertEqual(meal.rows[1].1, 45)
        XCTAssertEqual(meal.shares[0], 0.1)
        XCTAssertEqual(meal.shares[9], 1)
        XCTAssertEqual(meal.shares[10], 1.5)
        XCTAssertEqual(meal.shares[27], 10)
    }
}
