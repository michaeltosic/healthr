import Foundation

/// Advice before eating: fixed arithmetic on the food table, never a model.

extension Snapshot {
    /// The times, in minutes after midnight, at which this person usually eats: over the two
    /// weeks before today, those with a meal on at least half of the days that had any.
    func usualMealTimes(now: Date, calendar: Calendar = .current) -> [Int] {
        let today = calendar.startOfDay(for: now)
        let from = calendar.date(byAdding: .day, value: -14, to: today) ?? today
        let meals = entries.filter { $0.kind == "meal" && $0.time >= from && $0.time < today }
            .map { (day: calendar.startOfDay(for: $0.time), minute: minuteOfDay($0.time, calendar)) }
            .sorted { $0.minute < $1.minute }
        let days = Set(meals.map(\.day)).count
        // Breakfast, lunch, snack and dinner until there are three days to learn from.
        let starting = [8 * 60, 12 * 60 + 30, 16 * 60, 19 * 60]
        guard days >= 3 else { return starting }
        var groups: [[(day: Date, minute: Int)]] = []
        for meal in meals {
            // Two hours from the first of a group, so that snacks do not chain the whole day into one meal.
            if let first = groups.last?.first, meal.minute - first.minute <= 120 { groups[groups.count - 1].append(meal) }
            else { groups.append([meal]) }
        }
        let usual = groups.filter { Set($0.map(\.day)).count * 2 >= days }.map { $0[$0.count / 2].minute }
        return usual.isEmpty ? starting : usual
    }

    /// The meal eaten at `time`, and each usual one more than 90 minutes after it.
    func mealsToCome(at time: Date, calendar: Calendar = .current) -> Int {
        let minute = minuteOfDay(time, calendar)
        return 1 + usualMealTimes(now: time, calendar: calendar).filter { $0 > minute + 90 }.count
    }

    private func minuteOfDay(_ date: Date, _ calendar: Calendar) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }
}

extension Reading {
    /// A meal for now: not an old photo read again, and not one eaten more than two hours ago or on another day.
    func isBeforeEating(now: Date, calendar: Calendar = .current) -> Bool {
        replaces == nil && now.timeIntervalSince(eaten) <= 2 * 3600 && calendar.isDate(eaten, inSameDayAs: now)
    }
}

struct Suggestion: Equatable {
    var title: String
    /// What to say once it is pressed.
    var done: String
    var changes: String
    var items: [MealItem]
}

struct Advice: Equatable {
    var line: String
    /// At most one swap, one smaller amount and one added food, the closest first.
    var suggestions: [Suggestion]

    /// What one meal should carry: what is left of the goal today, shared by the meals still to come.
    static func target(goal: Macros, eaten: Macros, meals: Int) -> Macros {
        var target = Macros()
        for part in Macro.allCases {
            target[part] = Int((Double(max(0, goal[part] - eaten[part])) / Double(max(1, meals))).rounded())
        }
        return target
    }

    /// How far a plate is from its target: protein it lacks, and energy, carbs and fat above it,
    /// each as a fraction of the target.
    private static func gaps(_ plate: Plate, _ target: Macros, _ goal: Macros) -> [Macro: Double] {
        let values = Macros(values: plate.values)
        return Dictionary(uniqueKeysWithValues: Macro.allCases.map { part in
            let miss = part == .protein ? target[part] - values[part] : values[part] - target[part]
            // A tenth of the day at least, so that a used-up macro does not outweigh all the others.
            return (part, Double(max(0, miss)) / Double(max(target[part], goal[part] / 10, 1)))
        })
    }

    private static let fitting = 0.1, worthwhile = 0.04

    /// Whether the meal card would say of this plate that it fits.
    static func fits(_ plate: Plate, target: Macros, goal: Macros) -> Bool {
        gaps(plate, target, goal).values.reduce(0, +) < fitting
    }

    /// Nil when nothing on the plate is counted.
    init?(plate: Plate, goal: Macros, eaten: Macros, meals: Int, memory: FoodMemory, food: (String) -> FoodFacts?) {
        guard plate.items.contains(where: { $0.food != nil }) else { return nil }
        let target = Self.target(goal: goal, eaten: eaten, meals: meals)
        let before = Self.gaps(plate, target, goal)
        let distance = before.values.reduce(0, +)
        let values = Macros(values: plate.values)
        suggestions = []
        if distance < Self.fitting {
            line = plate.items.allSatisfy { $0.food != nil } ? "This plate fits your goal." : "What is counted here fits your goal."
            return
        }
        // Ties go to the earlier macro, so that the same plate always reads the same.
        let worst = Macro.allCases.reduce(Macro.kcal) { before[$1]! > before[$0]! ? $1 : $0 }
        let here = worst == .kcal ? worst.text(values.kcal) : "\(worst.text(values[worst])) of \(worst.rawValue)"
        line = target[worst] > 0 ? "Before you eat: \(here) here. About \(worst.text(target[worst])) keeps you on your goal."
            : "Before you eat: \(here) here, and today’s \(worst.title.lowercased()) is used up."

        var best: [(Suggestion, gain: Double)?] = [nil, nil, nil]
        func offer(_ kind: Int, _ title: String, _ done: String, _ items: [MealItem]) {
            let next = Plate(items: items, share: plate.share)
            let after = Self.gaps(next, target, goal)
            let gain = distance - after.values.reduce(0, +)
            guard gain >= Self.worthwhile, gain > best[kind]?.gain ?? 0 else { return }
            var parts = Array(Macro.allCases.filter { before[$0]! - after[$0]! > 0.01 }
                .sorted { before[$0]! - after[$0]! > before[$1]! - after[$1]! }.prefix(2))
            // One improvement alone hides what else moves; energy tells that.
            if parts.count < 2 && !parts.contains(.kcal) { parts.append(.kcal) }
            let then = Macros(values: next.values)
            let changes = parts.compactMap { part -> String? in
                let change = then[part] - values[part]
                guard change != 0 else { return nil }
                return "\(part.text(abs(change))) \(change > 0 ? "more" : "less")" + (part == .kcal ? "" : " \(part.rawValue)")
            }
            best[kind] = (Suggestion(title: title, done: done, changes: changes.joined(separator: ", "), items: items), gain)
        }

        func portion(_ option: Option, or grams: Int) -> MealItem? {
            guard let row = food(option.id), !plate.items.contains(where: { $0.food?.id == option.id || Said.sameName($0.name, option.name) })
            else { return nil }
            let usual = memory.usualGrams(of: option.id).map { Int($0.rounded()) }
            return MealItem(name: option.name, grams: usual ?? option.grams ?? grams, food: row, usual: usual != nil)
        }

        for (index, item) in plate.items.enumerated() {
            guard let id = item.food?.id else { continue }
            let name = item.name.lowercased()
            for option in Self.swaps[id] ?? [] {
                guard let other = portion(option, or: item.grams) else { continue }
                var items = plate.items
                items[index] = other
                offer(0, "Swap the \(name) for \(option.name)", "Swapped the \(name) for \(option.name).", items)
            }
            var items = plate.items
            if items.count > 1 {
                items.remove(at: index)
                offer(1, "Leave out the \(name)", "Left out the \(name).", items)
            }
            if item.grams >= 20 {
                items = plate.items
                items[index].grams = (item.grams + 1) / 2
                items[index].usual = false
                offer(1, "Take half the \(name)", "Took half the \(name).", items)
            }
        }
        for option in Self.additions {
            guard let extra = portion(option, or: 0) else { continue }
            offer(2, "Add \(option.name), \(extra.grams) g", "Added \(option.name), \(extra.grams) g.", plate.items + [extra])
        }
        suggestions = best.compactMap { $0 }.sorted { $0.gain > $1.gain }.map(\.0)
    }

    private struct Option {
        var name: String
        var id: String
        /// Nil keeps the grams of the food it replaces.
        var grams: Int?
    }

    // Close matches are listed by hand: the table's own neighbours of a name are its raw, dried and
    // flour rows, which nobody puts on a plate instead.
    private static let beans = Option(name: "kidney beans", id: "H742132", grams: 80)
    private static let rice = Option(name: "rice", id: "X820162")
    private static let brownRice = Option(name: "brown rice", id: "C351032")
    private static let potatoes = Option(name: "potatoes", id: "X610042")
    private static let skyr = Option(name: "skyr", id: "M710100")
    private static let quark = Option(name: "quark", id: "M713300")
    private static let yogurt = Option(name: "yogurt", id: "M141300")
    private static let feta = Option(name: "feta", id: "M012200")
    private static let tomato = Option(name: "tomatoes", id: "G561100", grams: 80)

    private static let additions = [beans, Option(name: skyr.name, id: skyr.id, grams: 150),
                                    Option(name: "chicken breast", id: "V416182", grams: 120),
                                    Option(name: "egg", id: "E111132", grams: 60)]

    private static let swaps: [String: [Option]] = [
        "C546000": [beans], "K280100": [beans],                             // tortilla chips, crisps
        "K130592": [potatoes],                                              // fries
        "X820162": [brownRice, potatoes, beans], "C351032": [rice, potatoes],
        "E401032": [potatoes, rice], "X610042": [rice],                     // pasta, potatoes
        "B311000": [Option(name: "wholemeal bread", id: "B111000"), potatoes],
        "M172900": [skyr, yogurt], "M172700": [skyr, yogurt], "M172500": [skyr, yogurt],  // sour cream
        "M303700": [feta], "M402600": [feta],                               // cheddar, gouda
        "X372012": [tomato], "X3A7010": [tomato],                           // pesto
        "Q991000": [yogurt],                                                // mayonnaise
        "M141300": [skyr, quark], "M141500": [skyr, quark], "M710100": [quark, yogurt], "M713300": [skyr, yogurt],
        "W415082": [Option(name: "ham", id: "W424000")],
        "N330000": [Option(name: "water", id: "N110000")],
    ]
}

/// Presses on suggestions, so that each can be taken back.
struct AdviceHistory {
    private var presses: [(before: [MealItem], after: [MealItem], done: String)] = []

    /// What the last press did, while the rows are still as it left them.
    func done(_ plate: Plate) -> String? {
        presses.last.flatMap { $0.after == plate.items ? $0.done : nil }
    }

    mutating func press(_ suggestion: Suggestion, on plate: Plate) -> Plate {
        presses.append((plate.items, suggestion.items, suggestion.done))
        var plate = plate
        plate.items = suggestion.items
        return plate
    }

    /// The dial stays where it is now; only the rows go back.
    mutating func undo(_ plate: Plate) -> Plate {
        guard done(plate) != nil else { return plate }
        var plate = plate
        plate.items = presses.removeLast().before
        return plate
    }
}
