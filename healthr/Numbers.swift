import Foundation

/// The seven numbers Home can show. Raw values are what blocks, goals and uploads are stored under.
enum Metric: String, CaseIterable, Codable {
    case protein, kcal, sleep, asleep, steps, weight, meals

    var title: String {
        switch self {
        case .protein: return "Protein"
        case .kcal: return "Calories"
        case .sleep: return "Sleep"
        case .asleep: return "Asleep by"
        case .steps: return "Steps"
        case .weight: return "Weight"
        case .meals: return "Meals logged"
        }
    }

    var nights: Bool { self == .sleep || self == .asleep }

    /// Sleep is in hours. "Asleep by" is in hours from the midnight before the night, so 24.5 is 12:30 AM.
    func text(_ value: Double) -> String {
        switch self {
        case .protein: return "\(Int(value.rounded()).grouped) g"
        case .kcal: return "\(Int(value.rounded()).grouped) kcal"
        case .sleep:
            let minutes = Int((value * 60).rounded())
            return "\(minutes / 60) h \(String(format: "%02d", minutes % 60))"
        case .asleep:
            let minutes = Int((value * 60).rounded()) % (24 * 60)
            let hour = minutes / 60
            return "\((hour + 11) % 12 + 1):\(String(format: "%02d", minutes % 60)) \(hour < 12 ? "AM" : "PM")"
        case .steps: return Int(value.rounded()).grouped
        case .weight: return String(format: "%.1f kg", value)
        case .meals: return value == value.rounded() ? "\(Int(value))" : String(format: "%.1f", value)
        }
    }

    /// The goals that are set on a number card. Protein and calories come from the goal in words.
    var goalSteps: (start: Double, step: Double, range: ClosedRange<Double>)? {
        switch self {
        case .protein, .kcal: return nil
        case .sleep: return (8, 0.25, 4...12)
        case .asleep: return (23, 0.25, 19...29)
        case .steps: return (8000, 500, 1000...40000)
        case .weight: return (70, 0.5, 30...250)
        case .meals: return (3, 1, 1...8)
        }
    }
}

struct Target: Equatable {
    var value: Double
    var atLeast: Bool

    func met(by measured: Double) -> Bool { atLeast ? measured >= value : measured <= value }
    func gap(_ measured: Double) -> Double { max(0, atLeast ? value - measured : measured - value) }
}

/// Days are "yyyy-MM-dd" in the person's calendar, so a value stays on its day when the time zone changes.
typealias DayValues = [String: Double]

func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
}

/// The `count` days that are over, oldest first. Today is never one of them.
func fullDays(_ count: Int, before now: Date, calendar: Calendar = .current) -> [Date] {
    let today = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
    return (1...count).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
}

/// Fewer measured days than this say nothing about a pattern.
let enoughDays = 7

struct Trend: Equatable {
    struct Point: Equatable {
        var day: String
        var value: Double?
    }

    var points: [Point]
    var measured: Int
    var average: Double?
    var onTarget: Int
    var judged: Int

    init(_ values: DayValues, days: Int, now: Date, calendar: Calendar = .current, target: (Date) -> Target?) {
        var points: [Point] = []
        var on = 0, judged = 0
        for date in fullDays(days, before: now, calendar: calendar) {
            let key = dayKey(date, calendar: calendar)
            points.append(Point(day: key, value: values[key]))
            if let value = values[key], let target = target(date) {
                judged += 1
                if target.met(by: value) { on += 1 }
            }
        }
        let found = points.compactMap(\.value)
        self.points = points
        measured = found.count
        average = found.isEmpty ? nil : found.reduce(0, +) / Double(found.count)
        onTarget = on
        self.judged = judged
    }
}

struct Pareto: Equatable {
    struct Bar: Equatable {
        var label: String
        var value: Double
        var share: Double
        /// The share of this bar and all before it.
        var running: Double
    }

    var bars: [Bar] = []
    /// Days (or months, for weight) that could be judged.
    var counted = 0
    /// Days that missed their goal: what the Agent OS Health page counts for a number.
    var missed = 0

    private init(_ sums: [(label: String, value: Double)], counted: Int, missed: Int) {
        self.counted = counted
        self.missed = missed
        let total = sums.reduce(0) { $0 + $1.value }
        guard total > 0 else { return }
        var running = 0.0
        // Largest first; equal bars keep the order they came in.
        bars = sums.enumerated().filter { $0.element.value > 0 }
            .sorted { $0.element.value != $1.element.value ? $0.element.value > $1.element.value : $0.offset < $1.offset }
            .map { item in
                running += item.element.value
                return Bar(label: item.element.label, value: item.element.value,
                           share: item.element.value / total, running: running / total)
            }
    }

    static let weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// The gap to each day's goal, added up by weekday.
    static func byWeekday(_ values: DayValues, days: Int, now: Date, calendar: Calendar = .current,
                          target: (Date) -> Target?) -> Pareto {
        var sums = [Double](repeating: 0, count: 7)
        var counted = 0, missed = 0
        for date in fullDays(days, before: now, calendar: calendar) {
            guard let value = values[dayKey(date, calendar: calendar)], let target = target(date) else { continue }
            counted += 1
            if !target.met(by: value) { missed += 1 }
            // Calendar weekdays start on Sunday as 1.
            sums[(calendar.component(.weekday, from: date) + 5) % 7] += target.gap(value)
        }
        return Pareto(Array(zip(weekdays, sums)).map { ($0.0, $0.1) }, counted: counted, missed: missed)
    }

    /// Kilograms that moved away from the goal, by month of the last year. `gaining` is the unwanted direction.
    static func byMonth(_ values: DayValues, now: Date, gaining: Bool, calendar: Calendar = .current) -> Pareto {
        var ends: [(month: String, first: Double, last: Double)] = []
        for date in fullDays(365, before: now, calendar: calendar) {
            let key = dayKey(date, calendar: calendar)
            guard let value = values[key] else { continue }
            let month = String(key.prefix(7))
            if ends.last?.month == month { ends[ends.count - 1].last = value } else { ends.append((month, value, value)) }
        }
        var sums: [(String, Double)] = []
        var previous: Double?
        for end in ends {
            let change = end.last - (previous ?? end.first)
            previous = end.last
            sums.append((months[Int(end.month.suffix(2))! - 1], max(0, gaining ? change : -change)))
        }
        return Pareto(sums.map { ($0.0, $0.1) }, counted: ends.count, missed: 0)
    }
}

extension Snapshot {
    /// Home before the person changes it, as the approved preview starts.
    static let firstHome: [Block] = [
        (Metric.protein, "today", 1), (.kcal, "today", 1), (.sleep, "trend", 2), (.protein, "pareto", 2),
        (.steps, "today", 1), (.asleep, "today", 1), (.weight, "trend", 2),
    ].enumerated().map { index, block in
        Block(id: UUID(uuidString: String(format: "00000000-0000-0000-0001-%012d", index))!, number: block.0.rawValue,
              face: block.1, size: block.2, parts: [], homePosition: nil, widget: false)
    }

    var home: [Block] { homeSet == true ? blocks : Snapshot.firstHome }

    mutating func editHome(_ edit: (inout [Block]) -> Void) {
        var next = home
        edit(&next)
        guard next != home else { return }
        blocks = next
        homeSet = true
    }

    /// The newest goal carrying this number that had started by that day.
    func latestGoal(_ key: String, on day: Date, calendar: Calendar = .current) -> Goal? {
        let day = calendar.startOfDay(for: day)
        var found: Goal?
        for goal in goals where goal.values[key] != nil && calendar.startOfDay(for: goal.from) <= day
            && goal.from >= (found?.from ?? .distantPast) {
            found = goal
        }
        return found
    }

    func target(_ metric: Metric, on day: Date, calendar: Calendar = .current) -> Target? {
        guard let goal = latestGoal(metric.rawValue, on: day, calendar: calendar),
              let value = goal.values[metric.rawValue] else { return nil }
        switch metric {
        case .kcal, .asleep: return Target(value: value, atLeast: false)
        case .protein, .sleep, .steps, .meals: return Target(value: value, atLeast: true)
        case .weight: return Target(value: value, atLeast: goal.values["gain"] == 1)
        }
    }
}

extension LocalStore {
    /// A goal set on a number card counts from today, like the goal in words. `gain` is for weight.
    mutating func setTarget(_ metric: Metric, _ value: Double, gain: Bool = false, area: UUID, maker: UUID,
                            now: Date = Date(), calendar: Calendar = .current) {
        let from = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        var values = [metric.rawValue: value]
        if gain { values["gain"] = 1 }
        update(at: now) {
            // One goal a day for a number: a stepper pressed ten times leaves one record.
            $0.goals.removeAll { $0.values[metric.rawValue] != nil && $0.values["kcal"] == nil && calendar.isDate($0.from, inSameDayAs: from) }
            $0.goals.append(Goal(id: UUID(), areaID: area, values: values, makerID: maker, from: from))
        }
    }
}
