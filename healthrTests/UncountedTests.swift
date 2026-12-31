import XCTest
@testable import healthr

/// Intent for this file: the task "Say on a meal when foods are not counted", and for trends, Paretos and the
/// demo's host its follow-up "Show uncounted foods in the trend block and Pareto view". A total that leaves
/// foods out says so wherever it is read, and advice asks for those foods instead of judging the meal.
@MainActor
final class UncountedTests: XCTestCase {
    private static let table = Result { try FoodTable.bundled() }
    private let goal = Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55)

    /// The draft that was reported: 62 kcal, since two of its five foods have no row. The rows are set here,
    /// not matched by name, so that better matching does not change what this file is about.
    private func draft() throws -> Plate {
        let table = try Self.table.get()
        let rows: [(String, Int, String?)] = [("diced chicken breast", 140, nil), ("cauliflower", 90, "G311100"),
                                              ("cherry tomatoes", 70, "G561100"), ("red onion", 45, "G480100"),
                                              ("green bell pepper", 35, nil)]
        return Plate(items: rows.map { MealItem(name: $0.0, grams: $0.1, food: $0.2.flatMap(table.food(id:))) })
    }

    private func logged(_ plates: [Plate], at time: Date = Date()) -> Snapshot {
        var store = LocalStore()
        for plate in plates { store.log(plate, areaID: Meals.food, makerID: Meals.person, time: time) }
        return store.snapshot
    }

    private var whole: Plate { get throws { Plate(items: Array(try draft().items[1...3])) } }

    func testADraftNamesTheFoodsItsTotalLeavesOut() throws {
        let draft = try draft()
        XCTAssertEqual(draft.values["kcal"], 62)
        XCTAssertEqual(draft.uncounted, [0, 4])
        XCTAssertEqual(uncountedNote(draft.uncounted.count), "2 foods not counted")
        XCTAssertEqual(uncountedNote(1), "1 food not counted")
    }

    // The diary row and the Log confirmation read the saved plate, so a meal logged earlier says it too.
    func testALoggedMealSaysWhatItsNumbersLeaveOut() throws {
        let entries = logged([try draft(), try whole]).entries
        XCTAssertEqual(entries.map(\.uncounted), [2, 0])
        XCTAssertEqual(entries.map(\.loggedLine), ["Logged 62 kcal, 2 foods not counted.", "Logged 62 kcal."])
    }

    func testADaysTotalCountsTheFoodsAllItsMealsLeaveOut() throws {
        let now = Date()
        let snapshot = logged([try draft(), try draft(), try whole], at: now)
        XCTAssertEqual(snapshot.entries.uncounted, 4)
        // A plate compared with its day is told of the other meals only; it has its own count.
        XCTAssertEqual(snapshot.meals(beside: snapshot.entries[0].id, at: now).uncounted, 2)
        var figures = Figures(health: HealthDays(), reads: [], snapshot: snapshot, now: now, real: true)
        XCTAssertEqual(figures.uncounted(on: now), 4)
        // Another app's total for the day holds none of these meals.
        figures.health.food[dayKey(now, calendar: figures.calendar)] = Macros(kcal: 1800)
        figures.reads = [.food]
        XCTAssertEqual(figures.uncounted(on: now), 0)
    }

    func testAWidgetKeepsTheCountAndNoFoodNames() throws {
        let data = WidgetData(Figures(health: HealthDays(), reads: [], snapshot: logged([try draft()]), real: true),
                              previous: nil)
        XCTAssertEqual(data.figures().uncounted(on: Date()), 2)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(data), as: UTF8.self).contains("chicken"))
    }

    func testAdviceAsksForTheFoodsBeforeItJudgesAMeal() throws {
        let table = try Self.table.get()
        func advice(_ plate: Plate) -> Advice? {
            Advice(plate: plate, goal: goal, eaten: Macros(), meals: 3, memory: FoodMemory(), food: table.food(id:))
        }
        let asked = advice(try draft())
        XCTAssertEqual(asked?.line, "Before you eat: 2 foods not counted. Say what they are or pick a match first, "
            + "then this plate can be judged.")
        XCTAssertEqual(asked?.suggestions, [])
        // A target these numbers would meet, so only the foods left out keep it from fitting.
        let held = Macros(values: try draft().values)
        XCTAssertTrue(Advice.fits(try whole, target: held, goal: goal))
        XCTAssertFalse(Advice.fits(try draft(), target: held, goal: goal))
    }

    func testAReminderSaysWhatTodaysTotalLeavesOut() throws {
        let calendar = Calendar.current
        let morning = try XCTUnwrap(calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date()))
        var snapshot = logged([try draft()], at: morning)
        snapshot.goals = [Goal(id: UUID(), areaID: Meals.food, values: goal.values, makerID: Meals.person,
                               from: calendar.startOfDay(for: morning))]
        let body = try XCTUnwrap(snapshot.reminders(now: morning, notNow: []).first?.body)
        XCTAssertTrue(body.contains("2 foods not counted today."), body)
    }

    func testTheHostIsToldWhatATotalLeavesOut() async throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: support.path) { try FileManager.default.removeItem(at: support) }
        }
        let host = MadeUpHost([.answer("What was the chicken?")])
        let meals = Meals(support: support, saved: { (URL(string: "made-up://host")!, "made-up") }, savedStore: { nil },
                          reach: { reader in
                              var reader = reader
                              reader.send = { try await host.send($0) }
                              reader.lines = { try await host.lines($0) }
                              return reader
                          })
        let plate = try draft()
        XCTAssertTrue(meals.save {
            $0.log(plate, areaID: Meals.food, makerID: Meals.person, time: Date())
            $0.update { $0.goals = [Goal(id: UUID(), areaID: Meals.food, values: self.goal.values, makerID: Meals.person,
                                         from: .distantPast)] }
        })
        _ = await meals.host.ask("Was lunch light?")?.value
        let requests = await host.requests
        let sent = try JSONSerialization.jsonObject(with: try XCTUnwrap(requests.first?.httpBody)) as? [String: Any]
        let system = try XCTUnwrap((sent?["messages"] as? [[String: Any]])?.first?["content"] as? String)
        XCTAssertTrue(system.contains("| 62 kcal, "), system)
        XCTAssertTrue(system.contains("| 2 foods not counted: diced chicken breast, green bell pepper"), system)
        XCTAssertTrue(system.contains("less what was eaten of 2 foods not counted today."), system)
        XCTAssertTrue(system.contains("ask what those foods are first."), system)
    }

    /// Two foods left out today and 3, 10 and 20 days ago, with a food goal set 5 days ago.
    private func month() throws -> Figures {
        let calendar = Calendar.current
        let noon = try XCTUnwrap(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        func ago(_ days: Int) throws -> Date { try XCTUnwrap(calendar.date(byAdding: .day, value: -days, to: noon)) }
        var store = LocalStore()
        for days in [0, 3, 10, 20] {
            store.log(try draft(), areaID: Meals.food, makerID: Meals.person, time: try ago(days))
        }
        store.setGoal(goal, area: Meals.food, maker: Meals.person, now: try ago(5))
        return Figures(health: HealthDays(), reads: [], snapshot: store.snapshot, now: noon, real: true)
    }

    func testATrendSaysWhatTheDaysItAveragesLeaveOut() throws {
        let figures = try month()
        func missing(_ metric: Metric, _ days: Int) -> Int {
            figures.uncounted(on: figures.days(behind: metric, face: "trend", last: days))
        }
        XCTAssertEqual(missing(.protein, 14), 4)
        XCTAssertEqual(missing(.kcal, 28), 6)
        XCTAssertEqual(missing(.steps, 28), 0)
    }

    // A day before the goal has no gap, so it has no part in a share.
    func testAParetoSaysWhatTheDaysItJudgesLeaveOut() throws {
        let figures = try month()
        XCTAssertEqual(figures.uncounted(on: figures.days(behind: .protein, face: "pareto", last: 28)), 2)
    }

    func testTheDemoHostAsksForTodaysFoodsBeforeItCallsProteinShort() async throws {
        for (plate, title, answer) in [
            (try draft(), "What was left out today?",
             "I cannot judge today yet: 2 foods not counted. What was left out?"),
            (try whole, "Skyr with raspberries next?", "Skyr with raspberries?"),
        ] {
            let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            addTeardownBlock {
                if FileManager.default.fileExists(atPath: support.path) { try FileManager.default.removeItem(at: support) }
            }
            let host = MadeUpHost()
            let meals = Meals(support: support, saved: { (URL(string: "made-up://host")!, "made-up") },
                              savedStore: { nil },
                              reach: { reader in
                                  var reader = reader
                                  reader.send = { try await host.send($0) }
                                  reader.lines = { try await host.lines($0) }
                                  return reader
                              })
            XCTAssertTrue(meals.save {
                $0.log(plate, areaID: Meals.food, makerID: Meals.person, time: Date())
                $0.setGoal(Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55), area: Meals.food, maker: Meals.person)
            })
            await meals.host.checkIn()
            XCTAssertEqual(meals.host.talk.card?.title, title)
            _ = await meals.host.ask("How am I doing?")?.value
            if plate.uncounted.isEmpty {
                XCTAssertEqual(meals.host.talk.card?.title, answer)
            } else {
                XCTAssertEqual(meals.host.talk.turns.last?.text, answer)
                XCTAssertEqual(meals.host.talk.card?.title, title)
                XCTAssertEqual(meals.host.talk.card?.foods, [])
            }
        }
    }
}
