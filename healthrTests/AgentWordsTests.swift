import XCTest
@testable import healthr

/// Intent for this file: the task "give agents the goal, the day and a way to write back". Advice an agent
/// wrote shows until its meal is over or logged and goes on that meal's reminder, and a proposed goal counts
/// only once the person presses Set goal. The cards are as the store writes them; meals are invented.
final class AgentWordsTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    /// 2027-01-18 00:00 UTC.
    private let today = Date(timeIntervalSince1970: 1_800_230_400)
    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        today.addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
    }

    /// A card as the store holds it, with dates in seconds since 2001.
    private func card(_ fields: [String: Any]) throws -> Card {
        var fields = fields
        fields["id"] = UUID().uuidString
        fields["makerID"] = UUID().uuidString
        fields["by"] = "Robin"
        for key in ["time", "mealTime"] {
            if let date = fields[key] as? Date { fields[key] = date.timeIntervalSinceReferenceDate }
        }
        return try JSONDecoder().decode(Card.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func meal(_ time: Date) -> Entry {
        Entry(id: UUID(), areaID: UUID(), time: time, kind: "meal", values: [:], words: "Meal", photos: [],
              makerID: UUID(), earlierVersionID: nil)
    }

    private func advised() throws -> Snapshot {
        Snapshot(entries: [meal(at(8))], cards: [try card(["slot": "advice", "result": "Lentils would do it, 100% sure.",
                                                            "time": at(10), "mealTime": at(12, 30)])])
    }

    func testAdviceLastsUntilItsMealIsOverOrLogged() throws {
        var diary = try advised()
        XCTAssertEqual(diary.advice(at: at(13, 59))?.by, "Robin")
        XCTAssertNil(diary.advice(at: at(14)))
        // Advice is not a card that waits for an answer.
        XCTAssertNil(diary.agentCard)
        diary.entries.append(meal(at(11, 45)))
        XCTAssertNil(diary.advice(at: at(12)))
    }

    func testAdviceGoesOnItsMealsReminderOnly() throws {
        let found = try advised().reminders(now: at(10, 30), notNow: [], calendar: calendar)
        XCTAssertEqual(found.prefix(2).map(\.meal), ["lunch", "snack"])
        XCTAssertTrue(found[0].body.hasSuffix("\nRobin: Lentils would do it, 100% sure."), found[0].body)
        XCTAssertFalse(found[1].body.contains("Lentils"), found[1].body)
    }

    func testAProposedGoalCountsOnlyOnSetGoal() throws {
        let proposal = try card(["slot": "goal", "question": "Set this goal?", "choices": ["Set goal", "Not now"],
                                 "goal": ["kcal": 1900, "protein": 140, "carbs": 210, "fat": 55], "time": at(10)])
        var store = LocalStore()
        store.update(at: at(10)) { $0.cards.append(proposal) }
        XCTAssertEqual(store.snapshot.agentCard?.id, proposal.id)
        XCTAssertNil(store.snapshot.goal(on: at(10), calendar: calendar))

        var refused = store
        refused.answer(card: proposal.id, "Not now", area: UUID(), maker: UUID(), now: at(11), calendar: calendar)
        XCTAssertNil(refused.snapshot.goal(on: at(11), calendar: calendar))
        XCTAssertNil(refused.snapshot.agentCard)

        let person = UUID()
        store.answer(card: proposal.id, "Set goal", area: UUID(), maker: person, now: at(11), calendar: calendar)
        let goal = try XCTUnwrap(store.snapshot.goal(on: at(11), calendar: calendar))
        XCTAssertEqual(Macros(values: goal.values), Macros(kcal: 1900, protein: 140, carbs: 210, fat: 55))
        XCTAssertEqual([goal.by, goal.makerID == person ? "person" : "other"], ["Robin", "person"])
    }
}
