import XCTest
@testable import healthr

/// Intent for this file: the reminders part of the approved plan. With a set clock, the diary and the
/// goal give the expected schedule and numbers, and a meal logged early or "Not now" ends a reminder.
final class ReminderTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    /// 2027-01-18 00:00 UTC.
    private let today = Date(timeIntervalSince1970: 1_800_230_400)

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        today.addingTimeInterval(TimeInterval(day * 86_400 + hour * 3600 + minute * 60))
    }

    /// The invented breakfast of the plan's preview.
    private func meal(_ time: Date, _ values: Macros = Macros(kcal: 373, protein: 17, carbs: 54, fat: 8)) -> Entry {
        Entry(id: UUID(), areaID: UUID(), time: time, kind: "meal", values: values.values, words: "Meal",
              photos: [], makerID: UUID(), earlierVersionID: nil)
    }

    private func diary(_ entries: [Entry], goal: Macros? = Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55)) -> Snapshot {
        Snapshot(entries: entries, goals: goal.map {
            [Goal(id: UUID(), areaID: UUID(), values: $0.values, makerID: UUID(), from: at(-20, 12))]
        } ?? [])
    }

    private func reminders(_ diary: Snapshot, _ now: Date, notNow: Set<String> = []) -> [Reminder] {
        diary.reminders(now: now, notNow: notNow, calendar: calendar)
    }

    // The task: one reminder 20 minutes before each meal, with what it should carry; only a few pending.
    func testASetClockGivesTheExpectedSchedule() {
        let found = reminders(diary([meal(at(0, 8))]), at(0, 9))
        XCTAssertEqual(found.map(\.id), ["2027-01-18 lunch", "2027-01-18 snack", "2027-01-18 dinner",
                                         "2027-01-19 breakfast", "2027-01-19 lunch", "2027-01-19 snack",
                                         "2027-01-19 dinner", "2027-01-20 breakfast"])
        XCTAssertEqual(found.prefix(4).map(\.fire), [at(0, 12, 10), at(0, 15, 40), at(0, 18, 40), at(1, 7, 40)])
        XCTAssertEqual(found[0].title(at: found[0].fire), "Lunch in about 20 minutes")
        XCTAssertEqual(found[0].title(at: at(0, 12, 30)), "Time for lunch")
        XCTAssertEqual(found[0].body, "Aim for about 31 g of protein and 509 kcal.")
        // Nothing eaten yet that day: a quarter of the goal.
        XCTAssertEqual(found[3].body, "Aim for about 28 g of protein and 475 kcal.")
    }

    // The task: usual times are learned from the last 14 days, with fixed times until there are enough.
    func testUsualTimesComeFromTheLastTwoWeeks() {
        let learned = diary((1...4).flatMap { [meal(at(-$0, 10)), meal(at(-$0, 14)), meal(at(-$0, 21))] }
            + (15...20).map { meal(at(-$0, 17)) })
        XCTAssertEqual(reminders(learned, at(0, 6)).prefix(3).map(\.fire), [at(0, 9, 40), at(0, 13, 40), at(0, 20, 40)])
        XCTAssertEqual(reminders(diary([meal(at(-1, 10))]), at(0, 6)).prefix(4).map(\.fire),
                       [at(0, 7, 40), at(0, 12, 10), at(0, 15, 40), at(0, 18, 40)])
    }

    // The task: a meal logged early cancels its reminder, and the others carry what is left.
    func testAMealLoggedEarlyCancelsItsReminder() {
        for early in [at(0, 11, 50), at(0, 10, 30)] {
            let found = reminders(diary([meal(at(0, 8)), meal(early)]), early)
            XCTAssertEqual(found.prefix(2).map(\.id), ["2027-01-18 snack", "2027-01-18 dinner"])
            XCTAssertEqual(found[0].body, "Aim for about 38 g of protein and 577 kcal.")
        }
    }

    // The task: "Not now" ends reminders for that meal today.
    func testNotNowEndsOnlyThatMealToday() {
        let found = reminders(diary([meal(at(0, 8))]), at(0, 12, 15), notNow: ["2027-01-18 lunch"])
        XCTAssertEqual(found.first?.id, "2027-01-18 snack")
        XCTAssertTrue(found.contains { $0.id == "2027-01-19 lunch" })
    }

    // The task: Home shows the same reminder, so a due one is kept until the meal is over.
    func testADueReminderStaysForNinetyMinutes() {
        let breakfast = diary([meal(at(0, 8))])
        XCTAssertEqual(reminders(breakfast, at(0, 13, 59)).first?.id, "2027-01-18 lunch")
        XCTAssertEqual(reminders(breakfast, at(0, 14)).first?.id, "2027-01-18 snack")
    }

    // The task: the numbers follow the goal, and a usual meal that fits is named.
    func testTheGoalSetsTheNumbersAndAUsualMealThatFitsIsNamed() throws {
        let table = try FoodTable.bundled()
        // A plate the advice tests show to fit a third of what is left after this breakfast.
        let items = [("chicken breast", 160), ("rice", 180), ("cauliflower", 120)].map {
            table.item(Food(name: $0.0, grams: $0.1), memory: FoodMemory(), known: [])
        }
        var store = LocalStore()
        store.log(Plate(items: items), areaID: UUID(), makerID: UUID(), time: at(-1, 19))
        var diary = store.snapshot
        diary.entries.append(meal(at(0, 8)))
        diary.goals = self.diary([]).goals
        XCTAssertEqual(reminders(diary, at(0, 16)).first?.body,
                       "Aim for about 47 g of protein and 764 kcal. Your usual chicken breast, rice, cauliflower fits.")
        diary.goals = []
        XCTAssertEqual(reminders(diary, at(0, 16)).first?.body, "Set a goal to see what this meal should carry.")
    }
}
