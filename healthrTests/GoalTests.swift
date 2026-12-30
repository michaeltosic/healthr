import XCTest
@testable import healthr

final class GoalTests: XCTestCase {
    private let goal = Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55)

    private func split(_ kcal: Int, _ protein: Int, _ carbs: Int, _ fat: Int) -> GoalReply {
        .propose(Macros(kcal: kcal, protein: protein, carbs: carbs, fat: fat))
    }

    // The task asks for a fixed list of English goal sentences that give the expected splits.
    // "More protein" on this goal is the approved preview's step: 140 g protein, carbs down, energy and fat kept.
    func testGoalSentencesGiveTheirSplits() {
        let cases: [(String, GoalReply)] = [
            ("More protein", split(1900, 140, 210, 55)),
            ("I want more protein, please", split(1900, 140, 210, 55)),
            ("30 g more protein", split(1900, 140, 210, 55)),
            ("add 30g protein", split(1900, 140, 210, 55)),
            ("raise protein to 140 grams", split(1900, 140, 210, 55)),
            ("protein 140", split(1900, 140, 210, 55)),
            ("build muscle", split(1900, 140, 210, 55)),
            ("less carbs", split(1900, 110, 210, 68)),
            ("less fat", split(1900, 110, 263, 45)),
            ("1,800 kcal", split(1800, 110, 225, 50)),
            ("Set my goal to 1800 calories a day", split(1800, 110, 225, 50)),
            ("cut calories by 100", split(1800, 110, 225, 50)),
            ("100 kcal less", split(1800, 110, 225, 50)),
            ("I want to get lighter", split(1700, 110, 210, 50)),
            ("1800 kcal and more protein", split(1800, 140, 205, 45)),
            ("150 g protein, 200 g carbs and 60 g fat", split(1940, 150, 200, 60)),
            ("calories 2000, protein 150", split(2000, 150, 230, 55)),
            ("140 g protein, less fat", split(1900, 140, 232, 45)),
        ]
        for (sentence, expected) in cases {
            XCTAssertEqual(GoalRules.read(sentence, current: goal), expected, sentence)
        }
        XCTAssertEqual(GoalRules.read("2000 kcal", current: nil), split(2000, 125, 225, 65))
        XCTAssertEqual(GoalRules.read("1900", current: nil, asking: true),
                       .ask("1900 of what? For example: “1900 kcal” or “1900 g protein”."))
    }

    // The task asks that the rules ask instead of guessing.
    func testUnclearGoalSentencesAreAskedBack() {
        let unclear = [
            "change my goal", "set my goal to 1800", "more protein 150", "protein by 20", "protein",
            "no more carbs", "30% protein", "lose 1 kg a week", "1.800 kcal", "1700 kcal or 1800 kcal",
            "400 kcal", "900 g protein", "more protein and less protein", "more protein and less sugar",
            "protein 200 carbs", "1500 kcal, 200 g protein, 200 g carbs, 80 g fat", "my goal is to feel good",
        ]
        for sentence in unclear {
            guard case .ask = GoalRules.read(sentence, current: goal) else {
                XCTFail("\(sentence): \(GoalRules.read(sentence, current: goal))")
                continue
            }
        }
        // Without a goal there is nothing to add to.
        guard case .ask = GoalRules.read("more protein", current: nil) else { return XCTFail() }
    }

    // The field also logs meals, so a sentence about food must stay food.
    func testFoodSentencesAreNotGoals() {
        for sentence in ["oats with berries", "a protein bar", "I had 200 g low fat yogurt", "300 kcal of soup",
                         "2 eggs and toast", "a banana split", "1800"] {
            XCTAssertEqual(GoalRules.read(sentence, current: goal), .notGoal, sentence)
        }
    }

    // The task asks for steppers that do the same without words.
    func testSteppersFollowTheSameRules() {
        XCTAssertEqual(GoalRules.step(goal, .protein, up: true), Macros(kcal: 1900, protein: 115, carbs: 235, fat: 55))
        XCTAssertEqual(GoalRules.step(goal, .kcal, up: false), Macros(kcal: 1850, protein: 110, carbs: 235, fat: 55))
        XCTAssertNil(GoalRules.step(Macros(kcal: 1000, protein: 100, carbs: 100, fat: 20), .kcal, up: false))
    }

    // The task asks that a goal change leaves earlier days as they were.
    func testAGoalChangeLeavesEarlierDaysAsTheyWere() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let monday = Date(timeIntervalSince1970: 1_800_230_400 + 9 * 3600)
        let tuesday = monday.addingTimeInterval(86_400)
        let area = UUID(), me = UUID()
        var store = LocalStore()
        store.setGoal(goal, area: area, maker: me, now: monday, calendar: calendar)
        let more = Macros(kcal: 1900, protein: 140, carbs: 210, fat: 55)
        let id = store.setGoal(more, area: area, maker: me, now: tuesday, calendar: calendar)
        func split(_ day: Date) -> Macros? {
            store.snapshot.goal(on: day, calendar: calendar).map { Macros(values: $0.values) }
        }
        XCTAssertNil(split(monday.addingTimeInterval(-86_400)))
        XCTAssertEqual(split(monday), goal)
        XCTAssertEqual(split(tuesday), more)
        XCTAssertEqual(split(tuesday.addingTimeInterval(86_400)), more)
        XCTAssertEqual(store.snapshot.goal(on: tuesday, calendar: calendar)?.makerID, me)

        // A second change on one day counts until it is undone, and a meal logged meanwhile stays.
        let lighter = Macros(kcal: 1700, protein: 110, carbs: 205, fat: 50)
        let second = store.setGoal(lighter, area: area, maker: me, now: tuesday, calendar: calendar)
        XCTAssertEqual(split(tuesday), lighter)
        store.update { $0.entries.append(Entry(id: UUID(), areaID: area, time: tuesday, kind: "meal",
                                              values: ["kcal": 321, "protein": 11], words: "Oats", photos: [],
                                              makerID: me, earlierVersionID: nil)) }
        store.removeGoal(second)
        XCTAssertEqual(split(tuesday), more)
        XCTAssertEqual(store.snapshot.eaten(on: tuesday, calendar: calendar), Macros(kcal: 321, protein: 11))
        XCTAssertEqual(store.snapshot.eaten(on: monday, calendar: calendar), Macros())
        store.removeGoal(id)
        XCTAssertEqual(split(tuesday), goal)
    }

    // The task asks for one sentence about the day on Home.
    func testTheDaySentence() {
        XCTAssertEqual(daySentence(goal: goal, eaten: Macros(kcal: 373, protein: 17)),
                       "93 g of protein to go, and 1,527 kcal left.")
        XCTAssertEqual(daySentence(goal: goal, eaten: Macros(kcal: 1500, protein: 120)),
                       "Your protein is in, with 400 kcal left.")
        XCTAssertEqual(daySentence(goal: goal, eaten: Macros(kcal: 2000, protein: 90)),
                       "100 kcal over today’s goal, with 20 g of protein to go.")
    }
}
