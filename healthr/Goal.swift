import Foundation

/// Energy in kcal and the macros in grams: a goal, a day's food, or what is left of a day.
struct Macros: Equatable {
    var kcal = 0, protein = 0, carbs = 0, fat = 0

    subscript(part: Macro) -> Int {
        get { self[keyPath: part.path] }
        set { self[keyPath: part.path] = newValue }
    }

    static func + (a: Macros, b: Macros) -> Macros {
        Macros(kcal: a.kcal + b.kcal, protein: a.protein + b.protein, carbs: a.carbs + b.carbs, fat: a.fat + b.fat)
    }

    static func - (a: Macros, b: Macros) -> Macros {
        Macros(kcal: a.kcal - b.kcal, protein: a.protein - b.protein, carbs: a.carbs - b.carbs, fat: a.fat - b.fat)
    }
}

enum Macro: String, CaseIterable {
    case kcal, protein, carbs, fat

    var path: WritableKeyPath<Macros, Int> {
        switch self {
        case .kcal: return \.kcal
        case .protein: return \.protein
        case .carbs: return \.carbs
        case .fat: return \.fat
        }
    }

    var title: String { self == .kcal ? "Energy" : rawValue.capitalized }
    var unit: String { self == .kcal ? "kcal" : "g" }
    fileprivate var kcalPerGram: Int { self == .fat ? 9 : 4 }
    /// Outside these the rules ask instead of proposing.
    fileprivate var bounds: ClosedRange<Int> {
        switch self {
        case .kcal: return 1000...6000
        case .protein: return 20...400
        case .carbs: return 20...800
        case .fat: return 20...300
        }
    }
    func text(_ value: Int) -> String { "\(value.grouped) \(unit)" }
    func left(_ value: Int) -> String { value < 0 ? "\(text(-value)) over" : "\(text(value)) left" }
}

extension Int {
    // The first version is in English throughout, whatever the device's region.
    var grouped: String { formatted(.number.locale(Locale(identifier: "en_US"))) }
}

extension Macros {
    /// A meal entry and a goal keep their numbers under the same keys.
    init(values: [String: Double]) {
        for part in Macro.allCases {
            let value = values[part.rawValue] ?? 0
            self[part] = value.isFinite ? Int(value.rounded()) : 0
        }
    }

    var values: [String: Double] {
        Dictionary(uniqueKeysWithValues: Macro.allCases.map { ($0.rawValue, Double(self[$0])) })
    }

    var split: String { "\(protein) g protein, \(carbs) g carbs, \(fat) g fat" }
}

extension Snapshot {
    func meals(on day: Date, calendar: Calendar = .current) -> [Entry] {
        entries.filter { $0.kind == "meal" && calendar.isDate($0.time, inSameDayAs: day) }.sorted { $0.time < $1.time }
    }

    func eaten(on day: Date, calendar: Calendar = .current) -> Macros {
        meals(on: day, calendar: calendar).reduce(Macros()) { $0 + Macros(values: $1.values) }
    }

    /// The goal that counted on that day. Of two set on one day, the later one counts.
    func goal(on day: Date, calendar: Calendar = .current) -> Goal? {
        let day = calendar.startOfDay(for: day)
        var found: Goal?
        for goal in goals where calendar.startOfDay(for: goal.from) <= day && goal.from >= (found?.from ?? .distantPast) {
            found = goal
        }
        return found
    }
}

extension Snapshot {
    /// What the meal card compares a plate with. `time` is when it was eaten; `id` is the diary entry the plate
    /// is, or will replace, so that it is not counted twice. A day that is over has no "after" to show.
    func plateDay(_ plate: Macros, at time: Date, replacing id: UUID? = nil, logged: Bool,
                  now: Date = Date(), calendar: Calendar = .current) -> (goal: Macros?, eaten: Macros, logged: Bool) {
        let entry = entries.first { $0.id == id }
        let time = entry?.time ?? time
        let before = eaten(on: time, calendar: calendar) - (entry.map { Macros(values: $0.values) } ?? Macros())
        let counted = logged || !calendar.isDate(time, inSameDayAs: now)
        return (goal(on: time, calendar: calendar).map { Macros(values: $0.values) }, counted ? before + plate : before, counted)
    }
}

extension LocalStore {
    /// Counts from today on; every earlier record stays, so earlier days keep their goal.
    @discardableResult
    mutating func setGoal(_ split: Macros, area: UUID, maker: UUID, now: Date = Date(), calendar: Calendar = .current) -> UUID {
        // Noon, so that a change of time zone does not move the goal to another day.
        let from = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        let goal = Goal(id: UUID(), areaID: area, values: split.values, makerID: maker, from: from)
        update(at: now) { $0.goals.append(goal) }
        return goal.id
    }

    /// Undoes one goal without touching what was logged since.
    mutating func removeGoal(_ id: UUID) {
        update { $0.goals.removeAll { $0.id == id } }
    }
}

func daySentence(goal: Macros?, eaten: Macros) -> String {
    guard let goal else {
        return eaten.kcal == 0 ? "No goal yet. Tell me one, such as 1,900 kcal." : "\(eaten.kcal.grouped) kcal so far, and no goal yet."
    }
    let left = goal - eaten
    if left.kcal < 0 {
        return "\(Macro.kcal.text(-left.kcal)) over today’s goal" + (left.protein > 0 ? ", with \(left.protein) g of protein to go." : ".")
    }
    if left.protein > 0 { return "\(left.protein) g of protein to go, and \(Macro.kcal.left(left.kcal))." }
    return "Your protein is in, with \(Macro.kcal.left(left.kcal))."
}

enum GoalReply: Equatable {
    /// The sentence is not about the goal; the field treats it as food.
    case notGoal
    case ask(String)
    case propose(Macros)
}

/// Fixed rules that turn an English sentence or a stepper press into a full split.
/// No model takes part, and whatever cannot be read for certain is asked back.
enum GoalRules {
    enum Change: Equatable {
        case to(Int)
        case by(Int)
    }

    /// Where the steppers start before there is a goal.
    static let starting = Macros(kcal: 2000, protein: 125, carbs: 225, fat: 65)
    private static let shares = Macros(kcal: 100, protein: 25, carbs: 45, fat: 30)

    /// `asking` is true while the goal card is open, where a bare number is an answer and not food.
    static func read(_ sentence: String, current: Macros?, asking: Bool = false) -> GoalReply {
        let tokens = tokens(sentence)
        let about = tokens.contains { Macro(rawValue: $0) != nil || $0 == "lighter" || $0 == "heavier" }
        let named = !goalWords.isDisjoint(with: tokens)
        let known = tokens.allSatisfy { vocabulary.contains($0) || $0.first?.isNumber == true }
        if !(known && (about || named || asking && !tokens.isEmpty)) {
            // "More protein and less sugar" opens like a goal even though the rest is unknown.
            let words = tokens.filter { !filler.contains($0) }
            let opens = words.count > 1 && ["more", "less"].contains(words[0]) && Macro(rawValue: words[1]) != nil
            return named || opens ? .ask("I did not understand that. Say it like “more protein” or “1,800 kcal”.") : .notGoal
        }
        if !["not", "no", "dont", "without", "never", "stop"].allSatisfy({ !tokens.contains($0) }) {
            return .ask("Say what you want, not what to leave as it is. For example: “less fat”.")
        }
        if tokens.contains("%") || tokens.contains("kg") || tokens.contains("kj") || tokens.contains("week") {
            return .ask("I set energy in kcal a day and macros in grams. For example: “1,800 kcal”.")
        }
        switch changes(tokens.filter { !filler.contains($0) }) {
        case .failure(let question): return .ask(question.text)
        case .success(let changes): return propose(changes, from: current)
        }
    }

    /// Nil where one more press would leave what the rules allow.
    static func step(_ split: Macros, _ part: Macro, up: Bool) -> Macros? {
        let size = part == .kcal ? 50 : 5
        if case .propose(let next) = propose([part: .by(up ? size : -size)], from: split) { return next }
        return nil
    }

    static func propose(_ changes: [Macro: Change], from current: Macros?) -> GoalReply {
        if changes.isEmpty { return .ask("What should change? For example: “more protein” or “1,800 kcal”.") }
        var next = current ?? Macros()
        for (part, change) in changes {
            switch change {
            case .to(let value): next[part] = value
            case .by(let delta):
                guard current != nil else { return .ask("How much energy a day? For example: “1,900 kcal”.") }
                next[part] += delta
            }
        }
        let parts: [Macro] = [.protein, .carbs, .fat]
        var fixed = parts.filter { changes[$0] != nil }
        if current == nil && changes[.kcal] == nil {
            guard fixed.count == 3 else { return .ask("How much energy a day? For example: “1,900 kcal”.") }
        }
        if changes[.kcal] != nil {
            // Protein is what a body needs, so new energy moves carbs and fat.
            if current != nil && !fixed.contains(.protein) && !(fixed.contains(.carbs) && fixed.contains(.fat)) {
                fixed.append(.protein)
            }
            let free = parts.filter { !fixed.contains($0) }
            let ratio = current ?? shares
            let rest = next.kcal - fixed.reduce(0) { $0 + next[$1] * $1.kcalPerGram }
            let total = free.reduce(0) { $0 + ratio[$1] * (current == nil ? 1 : $1.kcalPerGram) }
            for part in free {
                let weight = ratio[part] * (current == nil ? 1 : part.kcalPerGram)
                next[part] = Int((Double(rest * weight) / Double(total * part.kcalPerGram) / 5).rounded()) * 5
            }
            if free.isEmpty && abs(rest) > 50 {
                return .ask("Those macros come to \(Macro.kcal.text(next.kcal - rest)), not \(Macro.kcal.text(next.kcal)). Which should count?")
            }
        } else if fixed.count == 3 {
            next.kcal = parts.reduce(0) { $0 + next[$1] * $1.kcalPerGram }
        } else if let current, let balance = [Macro.carbs, .fat, .protein].first(where: { !fixed.contains($0) }) {
            // The energy stays, so one macro nobody named gives or takes the difference.
            let added = fixed.reduce(0) { $0 + (next[$1] - current[$1]) * $1.kcalPerGram }
            next[balance] -= Int((Double(added) / Double(balance.kcalPerGram)).rounded())
        }
        for part in Macro.allCases where !part.bounds.contains(next[part]) {
            return .ask("That makes \(part.title.lowercased()) \(part.text(next[part])). I set \(part.bounds.lowerBound.grouped) to \(part.text(part.bounds.upperBound)). Say another amount.")
        }
        if next == current { return .ask("That is your goal already.") }
        return .propose(next)
    }

    private struct Question: Error {
        var text: String
        init(_ text: String) { self.text = text }
    }

    private static func changes(_ tokens: [String]) -> Result<[Macro: Change], Question> {
        var found: [Macro: Change] = [:]
        var trend: Int?
        var i = 0
        func at(_ offset: Int) -> String { tokens.indices.contains(i + offset) ? tokens[i + offset] : "" }
        func part(_ offset: Int) -> Macro? { Macro(rawValue: at(offset)) }
        func sign(_ offset: Int) -> Int? { at(offset) == "more" ? 1 : at(offset) == "less" ? -1 : nil }
        func usual(_ part: Macro) -> Int { part == .kcal ? 200 : part == .fat ? 10 : 30 }
        func set(_ part: Macro, _ change: Change) -> Bool {
            if let old = found[part], old != change { return false }
            found[part] = change
            return true
        }
        let twice = Result<[Macro: Change], Question>.failure(Question("You gave two amounts for one thing. Which should count?"))

        while i < tokens.count {
            var match: (Macro, Change, length: Int)?
            if let direction = sign(0) {
                // "cut 200 kcal", "cut to 1800 kcal", "add 30 g protein"
                var j = 1
                let joint = at(j)
                if joint == "to" || joint == "by" { j += 1 }
                if let number = Int(at(j)) {
                    let k = at(j + 1) == "g" ? j + 2 : j + 1
                    if let named = part(k) {
                        match = (named, joint == "to" ? .to(number) : .by(direction * number), k + 1)
                    }
                }
            }
            if match == nil, let number = Int(at(0)) {
                let j = at(1) == "g" ? 2 : 1
                if let direction = sign(j), let named = part(j + 1) {
                    // "30 g more protein"
                    match = (named, .by(direction * number), j + 2)
                } else if let named = part(j) {
                    // "200 kcal less", but in "140 g protein less carbs" the less belongs to the carbs.
                    if let direction = sign(j + 1), part(j + 2) == nil {
                        match = (named, .by(direction * number), j + 2)
                    } else {
                        match = (named, .to(number), j + 1)
                    }
                }
            }
            if match == nil {
                // "protein to 140 g", "raise protein by 30", "calories 1800"
                let before = sign(0)
                var j = before == nil ? 0 : 1
                if at(j) == "g" { j += 1 }
                if let named = part(j) {
                    j += 1
                    let direction = before ?? sign(j)
                    if before == nil && sign(j) != nil { j += 1 }
                    let joint = at(j)
                    if joint == "to" || joint == "by" { j += 1 }
                    if let number = Int(at(j)) {
                        if joint == "by" {
                            guard let direction else { return .failure(Question("\(number.grouped) more or less \(named.title.lowercased())?")) }
                            match = (named, .by(direction * number), j + 1)
                        } else if joint == "to" || direction == nil {
                            match = (named, .to(number), j + 1)
                        } else {
                            return .failure(Question("Is \(named.text(number)) the new \(named.title.lowercased()), or the change?"))
                        }
                        if at(j + 1) == "g" { match?.length += 1 }
                    } else if let direction {
                        match = (named, .by(direction * usual(named)), before == nil ? j : j - (joint == "to" || joint == "by" ? 1 : 0))
                    } else {
                        return .failure(Question("How much \(named.title.lowercased())? For example: “\(named.text(named == .kcal ? 1800 : 100))”."))
                    }
                }
            }
            if let match {
                if !set(match.0, match.1) { return twice }
                i += match.length
                continue
            }
            if at(0) == "lighter" || at(0) == "heavier" {
                let direction = at(0) == "lighter" ? -1 : 1
                if let trend, trend != direction { return twice }
                trend = direction
            } else if Int(at(0)) != nil {
                return .failure(Question("\(at(0)) of what? For example: “\(at(0)) kcal” or “\(at(0)) g protein”."))
            } else if at(0).first?.isNumber == true {
                return .failure(Question("Use whole numbers, such as “1,800 kcal”."))
            } else if sign(0) != nil {
                return .failure(Question("More or less of what: energy, protein, carbs or fat?"))
            }
            i += 1
        }
        // A named energy says more than "lighter" does.
        if let trend, found[.kcal] == nil { found[.kcal] = .by(trend * 200) }
        return .success(found)
    }

    private static let phrases = [("build muscle", "more protein"), ("gain muscle", "more protein"),
                                  ("lose weight", "lighter"), ("gain weight", "heavier"), ("bulk up", "heavier")]
    private static let synonyms: [String: String] = [
        "calories": "kcal", "calorie": "kcal", "cals": "kcal", "cal": "kcal", "kcals": "kcal", "energy": "kcal",
        "proteins": "protein", "carb": "carbs", "carbohydrates": "carbs", "carbohydrate": "carbs", "fats": "fat",
        "gram": "g", "grams": "g", "gr": "g", "percent": "%", "kgs": "kg", "weekly": "week",
        "fewer": "less", "lower": "less", "reduce": "less", "cut": "less", "drop": "less", "decrease": "less",
        "increase": "more", "raise": "more", "higher": "more", "boost": "more", "add": "more",
        "extra": "more", "additional": "more", "leaner": "lighter", "lose": "lighter", "bulk": "heavier",
    ]
    private static let goalWords: Set<String> = ["goal", "goals", "target", "targets", "macro", "macros"]
    private static let filler = goalWords.union([
        ",", "i", "id", "im", "am", "want", "would", "like", "need", "please", "my", "the", "a", "an", "set", "change",
        "make", "put", "me", "it", "of", "at", "is", "be", "should", "in", "on", "per", "each", "day", "daily", "today",
        "from", "now", "diet", "eat", "eating", "get", "have", "for", "some", "bit", "little", "can", "you", "lets",
        "new", "intake", "just", "go", "give", "aim", "will", "trying", "that", "this", "weight", "split",
    ])
    private static let vocabulary = filler.union([
        "kcal", "protein", "carbs", "fat", "g", "more", "less", "to", "by", "lighter", "heavier",
        "not", "no", "dont", "without", "never", "stop", "%", "kg", "kj", "week", "or",
    ])
    /// Words that join two wishes keep a number on its own side of them.
    private static let joins: Set<String> = [",", ".", ";", ":", "!", "?", "and", "with", "but"]

    private static func tokens(_ sentence: String) -> [String] {
        var text = sentence.lowercased()
            .replacingOccurrences(of: "[’']", with: "", options: .regularExpression)
            // "1,800" is one number; "1.800" stays unreadable and is asked about.
            .replacingOccurrences(of: #"(?<=\d),(?=\d{3}(?!\d))"#, with: "", options: .regularExpression)
        for (phrase, meaning) in phrases { text = text.replacingOccurrences(of: phrase, with: meaning) }
        let pattern = #/\d+(?:[.,]\d+)*|\p{L}+|[%,.;:!?]/#
        return text.matches(of: pattern).map { match in
            let word = String(match.output)
            return joins.contains(word) ? "," : synonyms[word] ?? word
        }
    }
}

/// What the goal card shows beside the goal in force.
struct GoalDraft: Equatable {
    /// Proposed and not yet counted.
    var split: Macros?
    var question: String?
    /// The sentence this came from, so that it can still be logged as food.
    var words: String?
    /// The goal just set, which the card can undo.
    var setID: UUID?

    init() {}

    init?(_ reply: GoalReply, words: String) {
        switch reply {
        case .notGoal: return nil
        case .ask(let question): self.question = question
        case .propose(let split): self.split = split
        }
        self.words = words
    }
}
