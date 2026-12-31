import XCTest
@testable import healthr

/// Intent for this file: the advice-before-eating part of the approved plan. A fixed list of plates,
/// goals and days gives the expected suggestions, numbers come from the food table only, a plate that
/// fits gets none, and a press and its undo leave the diary exact.
final class AdviceTests: XCTestCase {
    private static let table = Result { try FoodTable.bundled() }
    private let goal = Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55)
    /// Eaten by the invented breakfast of the plan's preview.
    private let breakfast = Macros(kcal: 373, protein: 17, carbs: 54, fat: 8)

    private func plate(_ foods: [(String, Int)], share: Double = 1) throws -> Plate {
        let table = try Self.table.get()
        return Plate(items: foods.map { table.item(Food(name: $0.0, grams: $0.1), memory: FoodMemory(), known: []) }, share: share)
    }

    private func advice(_ plate: Plate, eaten: Macros? = nil, meals: Int,
                        memory: FoodMemory = FoodMemory()) throws -> Advice? {
        let table = try Self.table.get()
        return Advice(plate: plate, goal: goal, eaten: eaten ?? breakfast, meals: meals,
                      memory: memory, food: table.food(id:))
    }

    private func lines(_ advice: Advice?) -> [String] {
        advice?.suggestions.map { "\($0.title): \($0.changes)" } ?? []
    }

    // The task: what is left of the goal today, divided by the meals still to come.
    func testAMealCarriesItsShareOfWhatIsLeft() {
        XCTAssertEqual(Advice.target(goal: goal, eaten: breakfast, meals: 3),
                       Macros(kcal: 509, protein: 31, carbs: 62, fat: 16))
        XCTAssertEqual(Advice.target(goal: goal, eaten: Macros(kcal: 2100, protein: 40, carbs: 100, fat: 70), meals: 2),
                       Macros(kcal: 0, protein: 35, carbs: 70, fat: 0))
    }

    /// advice_cases.json, which the store's tests read too, so that an agent is told what the iPhone shows.
    private struct Cases: Decodable {
        struct Item: Decodable { var name: String; var grams: Int }
        struct PlateCase: Decodable {
            var name: String, items: [Item], eaten: [String: Double], meals: Int, line: String, suggestions: [String]
        }
        struct MealTimes: Decodable {
            struct Eaten: Decodable { var day: Int; var time: String }
            struct Next: Decodable { var meal: String; var day: Int; var time: String }
            var name: String, eaten: [Eaten], now: String, usual: [String], toCome: Int, next: Next
        }
        var goal: [String: Double], plates: [PlateCase], mealTimes: [MealTimes]

        static func load() throws -> Cases {
            let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("advice_cases.json")
            return try JSONDecoder().decode(Cases.self, from: Data(contentsOf: file))
        }
    }

    // The task: a fixed list of plates, goals and days gives the expected suggestions.
    func testFixedPlatesGoalsAndDaysGiveTheirSuggestions() throws {
        let cases = try Cases.load()
        XCTAssertEqual(Macros(values: cases.goal), goal)
        // Worked out from the table's rows: for one, 300 g of this chili and 25 g of chips are 655 kcal and
        // 35 g of fat, and half the chili makes that 387 kcal and 20 g.
        for item in cases.plates {
            let advice = try advice(try plate(item.items.map { ($0.name, $0.grams) }),
                                    eaten: Macros(values: item.eaten), meals: item.meals)
            XCTAssertEqual(advice?.line, item.line, item.name)
            XCTAssertEqual(lines(advice), item.suggestions, item.name)
        }
    }

    // The store's next meal is the meal of the app's next reminder, at the same time.
    func testTheSharedDaysGiveTheirMealTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let today = Date(timeIntervalSince1970: 1_800_230_400)
        func minutes(_ clock: String) -> Int { clock.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) } }
        func at(_ day: Int, _ clock: String) -> Date {
            today.addingTimeInterval(TimeInterval(day * 86_400 + minutes(clock) * 60))
        }
        for item in try Cases.load().mealTimes {
            let diary = Snapshot(entries: item.eaten.map {
                Entry(id: UUID(), areaID: UUID(), time: at($0.day, $0.time), kind: "meal", values: [:], words: "Meal",
                      photos: [], makerID: UUID(), earlierVersionID: nil)
            }, goals: [Goal(id: UUID(), areaID: UUID(), values: goal.values, makerID: UUID(), from: at(-20, "12:00"))])
            let now = at(0, item.now)
            XCTAssertEqual(diary.usualMealTimes(now: now, calendar: calendar), item.usual.map(minutes), item.name)
            XCTAssertEqual(diary.mealsToCome(at: now, calendar: calendar), item.toCome, item.name)
            let next = diary.reminders(now: now, notNow: [], calendar: calendar).first
            XCTAssertEqual(next?.meal, item.next.meal, item.name)
            XCTAssertEqual(next?.mealTime, at(item.next.day, item.next.time), item.name)
        }
    }

    // The task: when the plate fits, say so and offer nothing.
    func testAPlateThatFitsGetsNoSuggestion() throws {
        let advice = try advice(try plate([("chicken breast", 160), ("rice", 180), ("cauliflower", 120)]), meals: 2)
        XCTAssertEqual(advice?.line, "This plate fits your goal.")
        XCTAssertEqual(lines(advice), [])
    }

    // The task: a turn of the dial and a hidden food added later recount the advice.
    func testTheDialAndAnAddedFoodRecountTheAdvice() throws {
        var lunch = try plate([("chicken breast", 160), ("rice", 180), ("cauliflower", 120)])
        lunch.share = 2
        XCTAssertEqual(try advice(lunch, meals: 2)?.line,
                       "Before you eat: 926 kcal here. About 764 kcal keeps you on your goal.")
        lunch.share = 1
        lunch.items += try plate([("olive oil", 30)]).items
        XCTAssertEqual(try advice(lunch, meals: 2)?.line,
                       "Before you eat: 33 g of fat here. About 24 g keeps you on your goal.")
    }

    // The person's usual amount of a food is what the app suggests adding.
    func testTheUsualAmountIsSuggested() throws {
        var memory = FoodMemory()
        memory.record(grams: 200, of: "V416182")
        let advice = try advice(try plate([("oats", 80), ("raspberries", 50)]), eaten: Macros(), meals: 3, memory: memory)
        XCTAssertTrue(advice?.suggestions.contains { $0.title == "Add chicken breast, 200 g" } == true, "\(lines(advice))")
    }

    // The task "Say on a meal when foods are not counted": such a plate is asked about, not judged.
    func testAPlateWithNothingCountedIsAskedAbout() throws {
        let asked = try advice(Plate(items: [MealItem(name: "zzyzx", grams: 100)]), meals: 2)
        XCTAssertEqual(asked?.line, "Before you eat: 1 food not counted. Say what it is or pick a match first, "
                       + "then this plate can be judged.")
        XCTAssertEqual(asked?.suggestions, [])
        XCTAssertNil(try advice(Plate(), meals: 2))
    }

    // The task: one press changes the rows, and an undo puts them back and leaves the diary exact.
    func testAPressAndItsUndoLeaveTheDiaryExact() throws {
        let draft = try plate([("chili con carne", 300), ("tortilla chips", 25)])
        let first = try XCTUnwrap(try advice(draft, meals: 3)?.suggestions.first)
        var history = AdviceHistory()
        var pressed = history.press(first, on: draft)
        XCTAssertEqual(pressed.items, first.items)
        XCTAssertNotEqual(pressed.values, draft.values)
        XCTAssertEqual(history.done(pressed), first.done)

        // The dial turned after the press stays turned.
        pressed.share = 0.5
        var halved = draft
        halved.share = 0.5
        XCTAssertEqual(history.undo(pressed), halved)

        // A row changed by hand after a press is not overwritten by an undo.
        var edited = history.press(first, on: draft)
        edited.items[0].grams += 10
        XCTAssertNil(history.done(edited))
        XCTAssertEqual(history.undo(edited), edited)

        var again = AdviceHistory()
        let back = again.undo(again.press(first, on: draft))
        let area = UUID(), me = UUID(), id = UUID(), time = Date(timeIntervalSince1970: 1_800_000_000)
        var never = LocalStore(), undone = LocalStore()
        never.log(draft, id: id, areaID: area, makerID: me, time: time, at: time)
        undone.log(back, id: id, areaID: area, makerID: me, time: time, at: time)
        XCTAssertEqual(undone.snapshot, never.snapshot)
    }

    // The task: advice before eating, so only for a draft for now.
    func testOnlyAMealForNowIsAdvised() {
        // The device's calendar, which is the one that reads a named meal time.
        let calendar = Calendar.current
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_800_230_400))!
        XCTAssertTrue(Reading(time: noon).isBeforeEating(now: noon.addingTimeInterval(600)))
        XCTAssertFalse(Reading(time: noon).isBeforeEating(now: noon.addingTimeInterval(3 * 3600)))
        XCTAssertFalse(Reading(time: noon, replaces: UUID()).isBeforeEating(now: noon))
        // Said at noon about breakfast: already eaten.
        XCTAssertFalse(Reading(time: noon, words: "oats for breakfast").isBeforeEating(now: noon))
        let late = noon.addingTimeInterval(11.5 * 3600)
        XCTAssertFalse(Reading(time: late).isBeforeEating(now: late.addingTimeInterval(3600)))
    }

    // The task: the meals still to come are taken from the person's usual meal times.
    func testMealsStillToComeFollowTheUsualMealTimes() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let today = Date(timeIntervalSince1970: 1_800_230_400)
        func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            today.addingTimeInterval(TimeInterval(day * 86_400 + hour * 3600 + minute * 60))
        }
        func history(_ times: [Date]) -> Snapshot {
            Snapshot(entries: times.map {
                Entry(id: UUID(), areaID: UUID(), time: $0, kind: "meal", values: [:], words: "Meal", photos: [],
                      makerID: UUID(), earlierVersionID: nil)
            })
        }
        // Too little history: breakfast, lunch, snack and dinner at fixed times, as the reminders name them.
        let new = history([at(-1, 10)])
        XCTAssertEqual(new.usualMealTimes(now: at(0, 12), calendar: calendar), [480, 750, 960, 1140])
        XCTAssertEqual(new.mealsToCome(at: at(0, 7), calendar: calendar), 4)
        XCTAssertEqual(new.mealsToCome(at: at(0, 12), calendar: calendar), 3)
        XCTAssertEqual(new.mealsToCome(at: at(0, 18, 30), calendar: calendar), 1)

        // Four days of a late breakfast, a lunch, a late dinner and one stray snack.
        let learned = history((1...4).flatMap { [at(-$0, 10), at(-$0, 14), at(-$0, 21)] } + [at(-2, 17)])
        XCTAssertEqual(learned.usualMealTimes(now: at(0, 12), calendar: calendar), [600, 840, 1260])
        XCTAssertEqual(learned.mealsToCome(at: at(0, 10, 15), calendar: calendar), 3)
        XCTAssertEqual(learned.mealsToCome(at: at(0, 17), calendar: calendar), 2)
        XCTAssertEqual(learned.mealsToCome(at: at(0, 20, 45), calendar: calendar), 1)
    }
}
