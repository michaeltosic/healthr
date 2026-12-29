import XCTest
@testable import healthr

final class HealthrTests: XCTestCase {
    // The app-frame specification requires undo for thirty days.
    func testUndoRestoresEarlierStateAndExpires() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let area = Area(id: UUID(), name: "Garden", color: "green", kinds: ["plant"])
        var store = LocalStore()
        let earlier = Area(id: UUID(), name: "Reading", color: "blue", kinds: ["book"])
        store.update(at: date.addingTimeInterval(-1)) { $0.areas.append(earlier) }
        store.update(at: date) { $0.areas.append(area) }
        XCTAssertEqual(store.snapshot.areas, [earlier, area])
        XCTAssertFalse(store.undo(at: date.addingTimeInterval(30 * 24 * 60 * 60 + 1)))
        XCTAssertEqual(store.snapshot.areas, [earlier, area])
        XCTAssertTrue(store.undo(at: date.addingTimeInterval(30 * 24 * 60 * 60)))
        XCTAssertEqual(store.snapshot.areas, [earlier])
    }

    // The app-frame specification requires a second, non-health area.
    func testEntriesInSecondAreaSurviveStorage() throws {
        let garden = Area(id: UUID(), name: "Garden", color: "green", kinds: ["plant"])
        let entry = Entry(id: UUID(), areaID: garden.id, time: Date(timeIntervalSince1970: 1_800_000_000), kind: "plant", values: ["height": 12], words: "Seedling", photos: [], makerID: UUID(), earlierVersionID: nil)
        var store = LocalStore()
        store.update { $0.areas.append(garden); $0.entries.append(entry) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
        try store.save(to: url)
        let decoded = try LocalStore.load(from: url)
        XCTAssertEqual(decoded.snapshot.areas, [garden])
        XCTAssertEqual(decoded.snapshot.entries, [entry])
    }
}
