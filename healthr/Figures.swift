import Foundation

/// Where each number comes from. With no Hermes, no home store and no Apple Health, Home is the demo, with invented history.
struct Figures {
    var health: HealthDays
    var reads: Set<HealthKind>
    var snapshot: Snapshot
    var now = Date()
    var calendar = Calendar.current
    /// False when a read of Apple Health failed, as it does while the iPhone is locked.
    var complete = true
    /// False while the diary is the demo's, whose meals are invented.
    var real = false
    /// The first day this app counts the person's food, when it does.
    var countsFrom: String?
    /// Small pictures of the last meals that have a photo, newest first.
    var photos: [Data] = []
    /// True where a note about foods not counted already stands above the block drawn.
    var noted = false

    var demo: Bool { !real && reads.isEmpty }

    /// One source for a day, never a sum, so that a meal in both is counted once. Apple Health holds other
    /// apps' food only; it counts until this app counts the person's food, and the diary does from then on.
    func food(on day: Date) -> Macros? {
        food(dayKey(day, calendar: calendar),
             diary: snapshot.meals(on: day, calendar: calendar).isEmpty ? nil : snapshot.eaten(on: day, calendar: calendar))
    }

    private func food(_ day: String, diary: Macros?) -> Macros? {
        let others = reads.contains(.food) ? health.food[day] : nil
        if let countsFrom, day >= countsFrom { return diary ?? others }
        return others ?? diary
    }

    /// The foods missing from the day's food shown. Another app's total has none of the diary's meals in it.
    func uncounted(on day: Date) -> Int {
        foodIsAnothers(on: day) ? 0 : snapshot.meals(on: day, calendar: calendar).uncounted
    }

    func uncounted(on days: [Date]) -> Int { days.reduce(0) { $0 + uncounted(on: $1) } }

    /// The days behind a food number's trend or Pareto. A Pareto has no part for a day without a goal.
    func days(behind metric: Metric, face: String, last count: Int) -> [Date] {
        guard metric == .protein || metric == .kcal else { return [] }
        let past = fullDays(count, before: now, calendar: calendar)
        return face == "pareto" ? past.filter { target(metric, on: $0) != nil } : past
    }

    /// Whether the day's food shown is another app's, and so does not include the diary's meals.
    func foodIsAnothers(on day: Date) -> Bool {
        let key = dayKey(day, calendar: calendar)
        guard reads.contains(.food), health.food[key] != nil else { return false }
        if let countsFrom, key >= countsFrom { return snapshot.meals(on: day, calendar: calendar).isEmpty }
        return true
    }

    func values(_ metric: Metric) -> DayValues {
        var values: DayValues = demo ? Figures.invented(metric, now: now, calendar: calendar) : [:]
        switch metric {
        case .protein, .kcal:
            let part: Macro = metric == .kcal ? .kcal : .protein
            var diary: [String: Macros] = [:]
            for entry in snapshot.entries where entry.kind == "meal" {
                let day = dayKey(entry.time, calendar: calendar)
                diary[day] = (diary[day] ?? Macros()) + Macros(values: entry.values)
            }
            for day in Set(diary.keys).union(reads.contains(.food) ? Array(health.food.keys) : []) {
                values[day] = food(day, diary: diary[day]).map { Double($0[part]) }
            }
        case .meals:
            // A day without a meal counts as none, from the first day the diary has one.
            guard let first = snapshot.entries.filter({ $0.kind == "meal" }).map(\.time).min() else { return values }
            var day = first
            while calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) {
                values[dayKey(day, calendar: calendar)] = Double(snapshot.meals(on: day, calendar: calendar).count)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        case .sleep: if reads.contains(.sleep) { values = health.sleep }
        case .asleep: if reads.contains(.sleep) { values = health.asleep }
        case .steps: if reads.contains(.steps) { values = health.steps }
        case .weight: if reads.contains(.weight) { values = health.weight }
        }
        return values
    }

    /// The goal that counted, with invented ones in the demo where the person has set none.
    func target(_ metric: Metric, on day: Date) -> Target? {
        if let found = snapshot.target(metric, on: day, calendar: calendar) { return found }
        guard demo else { return nil }
        switch metric {
        // The demo's food goal is set the day before, so its invented history is judged by today's.
        case .protein, .kcal: return snapshot.target(metric, on: now, calendar: calendar)
        case .sleep: return Target(value: 7.75, atLeast: true)
        case .asleep: return Target(value: 23.25, atLeast: false)
        case .steps: return Target(value: 9000, atLeast: true)
        case .weight: return Target(value: 71.5, atLeast: false)
        case .meals: return Target(value: 3, atLeast: true)
        }
    }

    /// A year of made-up days. Today is left to the diary for food.
    static func invented(_ metric: Metric, now: Date, calendar: Calendar) -> DayValues {
        let pattern: [Double]
        switch metric {
        case .protein: pattern = [92, 108, 74, 115, 101, 88, 69, 112, 97, 118, 104, 83, 111]
        case .kcal: pattern = [2050, 1840, 2210, 1760, 1980, 2120, 2380, 1820, 1890, 2240, 1790, 2020, 1870]
        case .sleep: pattern = [6.6, 7.1, 6.4, 7.8, 7.2, 6.1, 8.0, 7.3, 7.9, 6.9, 7.8, 7.0, 6.5]
        case .asleep: pattern = [23.6, 23.2, 23.9, 23.1, 23.4, 24.2, 24.4, 23.2, 23.1, 23.5, 23.2, 23.7, 24.1]
        case .steps: pattern = [7200, 9400, 6100, 10200, 8800, 11600, 5200, 9100, 7700, 10400, 9600, 6800, 12100]
        case .weight, .meals: pattern = [3, 3, 2, 3, 3, 3, 1, 3, 3, 3, 2, 3, 3]
        }
        var values: DayValues = [:]
        for back in 0...365 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            var value = pattern[back % pattern.count]
            // Falls toward today, with two heavier stretches in the year.
            if metric == .weight { value = 72.3 + Double(back) * 0.01 + (60...90 ~= back || 150...175 ~= back ? 1.2 : 0) }
            if back == 0 && (metric == .protein || metric == .kcal || metric == .meals) { continue }
            values[dayKey(day, calendar: calendar)] = value
        }
        return values
    }
}

/// What the widgets draw from: a copy of the figures behind Home, in the app group.
struct WidgetData: Codable, Equatable {
    var health: HealthDays
    var reads: Set<HealthKind>
    var snapshot: WidgetDiary
    var real: Bool
    var countsFrom: String?
    var photos: [Data]

    /// `previous` is what was written last. Until Apple Health has been read in full, as while the iPhone
    /// is locked, a widget keeps the values it had.
    init(_ figures: Figures, previous: WidgetData?) {
        let kept = figures.complete || figures.reads.isEmpty ? nil : previous?.health
        health = kept ?? figures.health
        health.workouts = []
        reads = figures.reads
        snapshot = WidgetDiary(figures.snapshot)
        real = figures.real
        countsFrom = figures.countsFrom
        photos = figures.photos
    }

    func figures(now: Date = Date()) -> Figures {
        Figures(health: health, reads: reads, snapshot: snapshot.snapshot, now: now, real: real, countsFrom: countsFrom,
                photos: photos)
    }
}

/// Only what a block draws: no words, foods, cards or agents leave the diary.
struct WidgetDiary: Codable, Equatable {
    var entries: [Entry]
    var goals: [Goal]
    var blocks: [Block]

    init(_ snapshot: Snapshot) {
        entries = snapshot.entries.filter { $0.kind == "meal" }.map {
            var entry = $0
            // A nameless row for each food left out, so that a widget can say how many there are.
            entry.meal = entry.uncounted == 0 ? nil : [MealVersion(
                plate: Plate(items: Array(repeating: MealItem(name: "", grams: 0), count: entry.uncounted)),
                time: entry.time, makerID: entry.makerID)]
            (entry.words, entry.photos) = ("", [])
            return entry
        }
        goals = snapshot.goals
        blocks = snapshot.home
        if !blocks.contains(where: { $0.id == Block.goalID }) {
            var gone = Block.goal
            gone.face = Block.removed
            blocks.append(gone)
        }
    }

    var snapshot: Snapshot { Snapshot(entries: entries, blocks: blocks, goals: goals, homeSet: true) }
}
