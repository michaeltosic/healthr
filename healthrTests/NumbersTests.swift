import XCTest
@testable import healthr

private actor StandInStore: HomeStore {
    private(set) var held: [String: DayUpload] = [:]
    private(set) var puts: [DayUpload] = []
    private(set) var countsFrom: String?

    func countsFood(from day: String) async throws { countsFrom = day }

    func put(_ day: DayUpload) async throws {
        puts.append(day)
        held[day.day] = day
    }
}

final class NumbersTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    private let area = UUID(), me = UUID()

    private func date(_ day: String, _ hour: Double = 12) -> Date {
        let parts = day.split(separator: "-").map { Int($0)! }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))!.addingTimeInterval(hour * 3600)
    }

    /// Values for consecutive days from Monday 4 January 2027.
    private func days(_ values: [Double]) -> DayValues {
        var found: DayValues = [:]
        for (i, value) in values.enumerated() {
            found[dayKey(date("2027-01-04").addingTimeInterval(Double(i) * 86_400), calendar: calendar)] = value
        }
        return found
    }

    private func meal(_ day: String, _ kcal: Double, _ protein: Double) -> Entry {
        Entry(id: UUID(), areaID: area, time: date(day), kind: "meal", values: ["kcal": kcal, "protein": protein],
              words: "Oats", photos: [], makerID: me, earlierVersionID: nil)
    }

    // The task asks that a Pareto match the Agent OS page for the same days. The expected counts are what that
    // page's `health.page` gives for these invented days and targets; protein's target falls to 90 on 25 January.
    func testMissedDaysMatchTheAgentOSPage() {
        let protein: [Double] = [92, 108, 74, 115, 101, 88, 69, 112, 97, 118, 104, 83, 111, 41]
        let steps: [Double] = [7200, 9400, 6100, 10200, 8800, 11600, 5200, 9100, 7700, 10400, 9600, 6800, 12100, 6300]
        var walked = days(steps + steps)
        walked["2027-01-09"] = nil
        var snapshot = Snapshot()
        snapshot.goals = [("2026-01-01", ["protein": 110.0, "kcal": 1900]), ("2027-01-25", ["protein": 90, "kcal": 1900]),
                          ("2026-01-01", ["steps": 9000])]
            .map { Goal(id: UUID(), areaID: area, values: $0.1, makerID: me, from: date($0.0)) }
        func missed(_ metric: Metric, _ values: DayValues) -> Int {
            Pareto.byWeekday(values, days: 28, now: date("2027-02-01"), calendar: calendar) {
                snapshot.target(metric, on: $0, calendar: self.calendar)
            }.missed
        }
        XCTAssertEqual(missed(.protein, days(protein + protein)), 18)
        XCTAssertEqual(missed(.steps, walked), 14)
    }

    // The task asks for the gap to the goal by weekday, largest first, with the running share; full days only.
    func testTheGapByWeekday() {
        // Monday to Sunday against 100 g; Monday the 11th is today and must not count.
        let values = days([70, 100, 90, 130, 100, 40, 100, 0])
        let pareto = Pareto.byWeekday(values, days: 14, now: date("2027-01-11"), calendar: calendar) { _ in
            Target(value: 100, atLeast: true)
        }
        XCTAssertEqual(pareto.counted, 7)
        XCTAssertEqual(pareto.bars, [
            .init(label: "Sat", value: 60, share: 0.6, running: 0.6),
            .init(label: "Mon", value: 30, share: 0.3, running: 0.9),
            .init(label: "Wed", value: 10, share: 0.1, running: 1),
        ])
        let trend = Trend(values, days: 14, now: date("2027-01-11"), calendar: calendar) { _ in Target(value: 100, atLeast: true) }
        XCTAssertEqual(trend.points.count, 14)
        XCTAssertEqual(trend.points.last?.day, "2027-01-10")
        XCTAssertEqual(trend.measured, 7)
        XCTAssertEqual(trend.onTarget, 4)
        XCTAssertEqual(trend.average!, 90, accuracy: 0.001)
    }

    // The task asks for weight by month, largest first.
    func testWeightByMonth() {
        let values = ["2026-10-02": 70.0, "2026-10-30": 71.0, "2026-11-28": 70.5, "2026-12-29": 72.5]
        let pareto = Pareto.byMonth(values, now: date("2027-01-10"), gaining: true, calendar: calendar)
        XCTAssertEqual(pareto.counted, 3)
        XCTAssertEqual(pareto.bars.map(\.label), ["Dec", "Oct"])
        XCTAssertEqual(pareto.bars.map(\.value), [2, 1])
        XCTAssertEqual(pareto.bars.last?.running, 1)
    }

    // The task asks for Apple Health's sleep and bedtime: sources overlap, and a nap is not bedtime.
    func testNights() {
        func interval(_ from: Date, _ hours: Double) -> DateInterval { DateInterval(start: from, duration: hours * 3600) }
        let found = nights([
            interval(date("2027-01-04", 17), 0.5),
            interval(date("2027-01-05", 0.5), 3), interval(date("2027-01-05", 1), 3),
            interval(date("2027-01-05", 4.25), 2.75),
        ], calendar: calendar)
        XCTAssertEqual(found.sleep, ["2027-01-05": 6.75])
        XCTAssertEqual(found.asleep, ["2027-01-05": 24.5])
        XCTAssertEqual(Metric.asleep.text(24.5), "12:30 AM")
        XCTAssertEqual(Metric.sleep.text(6.75), "6 h 45")
    }

    // The task asks that Apple Health is read live and that no meal counts twice.
    func testFoodIsAppleHealthsOrTheDiarys() {
        var snapshot = Snapshot()
        snapshot.entries = [meal("2027-01-05", 500, 30), meal("2027-01-06", 400, 20)]
        var health = HealthDays()
        health.food = ["2027-01-05": Macros(kcal: 1800, protein: 100)]
        let figures = Figures(health: health, reads: [.food], snapshot: snapshot, now: date("2027-01-07"), calendar: calendar)
        XCTAssertEqual(figures.values(.kcal), ["2027-01-05": 1800, "2027-01-06": 400])
        XCTAssertEqual(figures.values(.meals), ["2027-01-05": 1, "2027-01-06": 1, "2027-01-07": 0])
        XCTAssertEqual(figures.values(.steps), [:], "a kind that is off shows nothing, never invented numbers")
    }

    // The task asks that a number not allowed never leaves the device and a day sent twice is stored once.
    func testOnlyAllowedNumbersLeaveAndEachDayOnce() async throws {
        var health = HealthDays()
        health.steps = ["2027-01-05": 8000, "2027-01-07": 900]
        health.weight = ["2027-01-05": 71]
        health.sleep = ["2027-01-06": 7]
        health.workouts = [Workout(start: date("2027-01-05", 18), type: "Running", minutes: 30, kcal: 300, km: 5)]
        let figures = Figures(health: health, reads: [.steps, .weight, .sleep, .workouts], snapshot: Snapshot(),
                              now: date("2027-01-07"), calendar: calendar)
        XCTAssertEqual(uploads(figures, allowed: []), [])

        let store = StandInStore()
        for _ in 1...2 {
            for day in uploads(figures, allowed: ["steps"]) { try await store.put(day) }
        }
        let puts = await store.puts
        let held = await store.held
        XCTAssertEqual(puts.count, 4)
        XCTAssertEqual(held, [
            "2027-01-05": DayUpload(day: "2027-01-05", complete: true, values: ["steps": 8000], workouts: nil),
            "2027-01-07": DayUpload(day: "2027-01-07", complete: false, values: ["steps": 900], workouts: nil),
        ])
        XCTAssertEqual(uploads(figures, allowed: ["workouts"]).map(\.workouts), [health.workouts])
    }

    // The task asks to send the daily numbers. A locked iPhone cannot be read, and since a day replaces
    // the stored one, sending then would take numbers away from the store.
    func testNothingIsSentAfterAFailedRead() {
        var snapshot = Snapshot()
        snapshot.entries = [meal("2027-01-06", 400, 20)]
        let figures = Figures(health: HealthDays(), reads: [.steps], snapshot: snapshot, now: date("2027-01-07"),
                              calendar: calendar, complete: false, real: true)
        XCTAssertEqual(uploads(figures, allowed: ["protein", "steps"]), [])
    }

    // The task asks that only numbers of the person's own reach the store: the demo diary's meals are invented,
    // also once Apple Health is read.
    func testTheDemoDiaryIsNotSent() {
        var snapshot = Snapshot()
        snapshot.entries = [meal("2027-01-06", 400, 20)]
        var figures = Figures(health: HealthDays(), reads: [.steps], snapshot: snapshot, now: date("2027-01-07"), calendar: calendar)
        XCTAssertEqual(uploads(figures, allowed: ["protein", "meals"]), [])
        figures.real = true
        XCTAssertEqual(uploads(figures, allowed: ["protein"]).map(\.values), [["protein": 20]])
    }

    // The task asks that with "This app counts my food" on, writing starts with the first day that has no food
    // from another app.
    func testTheFirstDayWithoutAnotherAppsFood() {
        let since = date("2027-01-04", 20)
        func first(_ taken: Set<String>) -> String? {
            firstFreeDay(since: since, now: date("2027-01-06", 8), taken: taken, calendar: calendar)
        }
        XCTAssertEqual(first([]), "2027-01-04")
        XCTAssertEqual(first(["2027-01-04"]), "2027-01-05")
        XCTAssertNil(first(["2027-01-04", "2027-01-05", "2027-01-06"]))
    }

    // The task asks that confirmed meals are written from that day, changed or deleted when corrected or undone,
    // and that no meal is written twice.
    func testAppleHealthFollowsTheDiary() {
        var store = LocalStore()
        let before = meal("2027-01-04", 500, 30), after = meal("2027-01-05", 400, 20)
        store.update { $0.entries = [before, after] }
        func writes(_ written: [String: WrittenMeal], from: String? = "2027-01-05") -> (save: [String: WrittenMeal], delete: [String]) {
            mealWrites(store.snapshot.entries, written: written, from: from, calendar: calendar)
        }
        let first = writes([:])
        XCTAssertEqual(first.save, [after.id.uuidString: WrittenMeal(time: date("2027-01-05"),
                                                                     values: ["kcal": 400, "protein": 20, "carbs": 0, "fat": 0])])
        XCTAssertEqual(first.delete, [])
        XCTAssertEqual(writes(first.save).save, [:])

        store.update { $0.entries[1].values["kcal"] = 450 }
        // A correction still follows once the switch is off, and nothing new is added.
        XCTAssertEqual(writes(first.save, from: nil).save[after.id.uuidString]?.values["kcal"], 450)
        XCTAssertEqual(writes([:], from: nil).save, [:])

        store.remove(entry: after.id)
        XCTAssertEqual(writes(first.save).delete, [after.id.uuidString])
        XCTAssertEqual(writes(first.save).save, [:])
    }

    // The task asks that no meal counts twice once this app writes them, and that the store is told the day.
    func testFromTheDayTheAppCountsItsDiaryIsTheSource() async throws {
        var snapshot = Snapshot()
        snapshot.entries = [meal("2027-01-05", 500, 30), meal("2027-01-06", 400, 20)]
        var health = HealthDays()
        health.food = ["2027-01-05": Macros(kcal: 1800), "2027-01-06": Macros(kcal: 1700)]
        let figures = Figures(health: health, reads: [.food], snapshot: snapshot, now: date("2027-01-07"),
                              calendar: calendar, real: true, countsFrom: "2027-01-06")
        XCTAssertEqual(figures.values(.kcal), ["2027-01-05": 1800, "2027-01-06": 400])
        XCTAssertTrue(figures.foodIsAnothers(on: date("2027-01-05")))
        XCTAssertFalse(figures.foodIsAnothers(on: date("2027-01-06")))

        let store = StandInStore()
        try await deliver([], countsFrom: figures.countsFrom, to: store)
        let told = await store.countsFrom
        XCTAssertEqual(told, "2027-01-06")
    }

    // The task says everything starts off, and demo numbers are invented.
    func testTheDemoIsNeverSent() {
        let figures = Figures(health: HealthDays(), reads: [], snapshot: Snapshot(), now: date("2027-01-07"), calendar: calendar)
        XCTAssertFalse(figures.values(.steps).isEmpty)
        XCTAssertEqual(uploads(figures, allowed: Set(Metric.allCases.map(\.rawValue))), [])
    }

    // The task asks for the Pareto on Home, which the demo shows from its invented history, though its goal is new.
    func testTheDemosParetoHasDaysToJudge() {
        var store = LocalStore()
        store.setGoal(Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55), area: area, maker: me,
                      now: date("2027-01-31"), calendar: calendar)
        let figures = Figures(health: HealthDays(), reads: [], snapshot: store.snapshot, now: date("2027-02-01"), calendar: calendar)
        let pareto = Pareto.byWeekday(figures.values(.protein), days: 14, now: figures.now, calendar: calendar) {
            figures.target(.protein, on: $0)
        }
        XCTAssertEqual(pareto.counted, 14)
    }

    // The task asks that Home starts with the preview's blocks, can be edited, and start over has an undo.
    func testEditingHomeAndStartingOver() {
        var store = LocalStore()
        let first = store.snapshot.home
        XCTAssertEqual(first.map { "\($0.number!) \($0.face) \($0.size)" },
                       ["protein today 1", "kcal today 1", "sleep trend 2", "protein pareto 2",
                        "steps today 1", "asleep today 1", "weight trend 2"])
        store.update { $0.editHome { $0.removeAll() } }
        XCTAssertEqual(store.snapshot.home, [])
        store.update { $0.editHome { $0 = Snapshot.firstHome } }
        XCTAssertEqual(store.snapshot.home, first)
        store.undo()
        XCTAssertEqual(store.snapshot.home, [])
    }

    // The task asks that the food goal comes from the goal in words and the others are set on their card.
    func testANumbersGoalLeavesTheFoodGoal() {
        var store = LocalStore()
        store.setGoal(Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55), area: area, maker: me,
                      now: date("2027-01-04"), calendar: calendar)
        store.setTarget(.steps, 8500, area: area, maker: me, now: date("2027-01-05"), calendar: calendar)
        store.setTarget(.steps, 9000, area: area, maker: me, now: date("2027-01-05"), calendar: calendar)
        let snapshot = store.snapshot
        XCTAssertEqual(snapshot.goals.count, 2)
        XCTAssertEqual(snapshot.goal(on: date("2027-01-06"), calendar: calendar).map { Macros(values: $0.values).protein }, 110)
        XCTAssertEqual(snapshot.target(.steps, on: date("2027-01-06"), calendar: calendar), Target(value: 9000, atLeast: true))
        XCTAssertNil(snapshot.target(.steps, on: date("2027-01-04"), calendar: calendar))
    }
}
