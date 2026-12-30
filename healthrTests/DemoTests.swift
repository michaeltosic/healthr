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
        XCTAssertEqual(Plate.step(80, -1), 70)
        XCTAssertEqual(Plate.step(50, -1), 45)
        XCTAssertEqual(Plate.step(45, 1), 50)
        XCTAssertEqual(Plate.step(50, 1), 60)
        XCTAssertEqual(Plate.step(5, -1), 0)
        XCTAssertEqual(Plate.shares[0], 0.1)
        XCTAssertEqual(Plate.shares[9], 1)
        XCTAssertEqual(Plate.shares[10], 1.5)
        XCTAssertEqual(Plate.shares[27], 10)
    }
}
