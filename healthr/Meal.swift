import Foundation

struct MealItem: Codable, Equatable {
    var name: String
    var grams: Int
    /// A copy of the table row or product, so a logged meal keeps its numbers. Nil is not counted.
    var food: FoodFacts?
    /// The app filled in the person's usual amount.
    var usual = false

    var words: [String] { name.split(separator: " ").map { FoodTable.key(String($0)) }.filter { !$0.isEmpty } }

    /// "chicken" and "grilled chicken breast" may be one food; "rice" and "rice milk" are not.
    func isSame(as other: MealItem) -> Bool {
        if let food, food.id == other.food?.id { return true }
        return Said.sameName(name, other.name)
    }
}

struct Plate: Codable, Equatable {
    var items: [MealItem] = []
    /// How much of the listed food was eaten.
    var share = 1.0

    static let shares = (1...10).map { Double($0) / 10 } + (3...20).map { Double($0) / 2 }

    /// 10 g a step, 5 g up to 50 g; zero means take it out.
    static func step(_ grams: Int, _ direction: Int) -> Int {
        let size = grams < 50 || (grams == 50 && direction < 0) ? 5 : 10
        return max(0, grams + direction * size)
    }

    static func calories(_ item: MealItem) -> Int? {
        item.food?.per100g.portion(grams: Double(item.grams)).kcal.map { Int($0.rounded()) }
    }

    /// Whole numbers after the dial. The total is the sum of the rows as shown.
    var values: [String: Double] {
        let portions = items.compactMap { $0.food?.per100g.portion(grams: Double($0.grams)) }
        func total(_ value: (Nutrients) -> Double?) -> Double {
            (portions.reduce(0) { $0 + (value($1) ?? 0).rounded() } * share).rounded()
        }
        return ["kcal": total(\.kcal), "protein": total(\.protein), "carbs": total(\.carbs), "fat": total(\.fat)]
    }

    var title: String {
        items.isEmpty ? "No food" : items.map(\.name).joined(separator: ", ")
    }

    /// Words win: a food said again takes the new amount, a new one is added.
    mutating func merge(_ said: [MealItem]) {
        for item in said {
            if let index = items.firstIndex(where: { $0.isSame(as: item) }) {
                items[index].grams = item.grams
                items[index].usual = item.usual
            } else {
                items.append(item)
            }
        }
    }

    mutating func leaveOut(_ names: [String]) {
        items.removeAll { item in names.contains { Said.sameName(item.name, $0) } }
    }

    static func changes(from old: Plate, to new: Plate) -> [String] {
        var lines: [String] = []
        var left = new.items
        for item in old.items {
            if let index = left.firstIndex(where: { $0.name == item.name }) {
                if left[index].grams != item.grams { lines.append("\(item.name): \(item.grams) g to \(left[index].grams) g") }
                if left[index].food?.id != item.food?.id { lines.append("\(item.name): counted as \(left[index].food?.name ?? "nothing")") }
                left.remove(at: index)
            } else {
                lines.append("Took out \(item.name)")
            }
        }
        lines += left.map { "Added \($0.name), \($0.grams) g" }
        if old.share != new.share { lines.append("Ate \(shareText(old.share)) to \(shareText(new.share))") }
        return lines
    }

    static func shareText(_ share: Double) -> String {
        share.formatted(.number.precision(.fractionLength(0...1))) + "×"
    }
}

extension FoodTable {
    func item(_ food: Food, memory: FoodMemory, known: [FoodFacts]) -> MealItem {
        var item = MealItem(name: food.name, grams: food.grams)
        if case .found(let row, _) = match(food.name, memory: memory, known: known) { item.food = row }
        return item
    }
}

/// What a typed or spoken sentence says beyond its foods. Read on the device, never by a model.
enum Said {
    private static let amounts = ["half": 0.5, "a half": 0.5, "a third": 0.3, "a quarter": 0.3, "two thirds": 0.7,
                                  "three quarters": 0.8, "twice": 2, "double": 2, "all": 1]
    private static let end = #"(?=\s*(?:$|[.,;!?]|and\b|but\b))"#

    /// How much of the meal was eaten, and the sentence without that phrase, so that a reader
    /// does not halve the grams a second time.
    static func share(_ text: String) -> (share: Double?, rest: String) {
        let amount = #"(half|a half|a third|a quarter|two thirds|three quarters|twice|double|all)"#
        let whole = #"(?: of)?(?: (?:it|this|that|the (?:meal|plate|bowl|portion)))"#
        // "Half a banana" is an amount of one food: without "of it" nothing may follow the number.
        let pattern = #"(?i)(?:\b(?:but )?(?:i )?(?:only |just )?(?:ate|had|finished)(?: only| just| about)? "# + amount
            + "(?:" + whole + ")?" + end + #"|\b"# + amount + whole + end + ")"
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let found = Range(match.range, in: text),
              let group = Range(match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1), in: text)
        else { return (nil, text) }
        var rest = text
        rest.removeSubrange(found)
        return (amounts[text[group].lowercased()], rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;!?")))
    }

    /// Foods the sentence says were not eaten.
    static func leftOut(_ text: String) -> [String] {
        groups(#"(?i)\b(?:no|without|not the|left out the|left the|skipped the)\s+([a-z]+(?:\s+(?!and\b|but\b)[a-z]+)?)"# + end, in: text)
    }

    /// Nil when the sentence names no time. Never later than now.
    static func time(_ text: String, now: Date, calendar: Calendar = .current) -> Date? {
        let text = text.lowercased()
        func has(_ pattern: String) -> Bool { text.range(of: #"\b(?:"# + pattern + #")\b"#, options: .regularExpression) != nil }
        let yesterday = has("yesterday|last night")
        var hours: [(Int, Int)] = []
        let clock = groups(#"\bat (\d{1,2}(?::\d{2})?(?:\s*[ap]m)?)\b(?!\s*(?:g\b|%))"#, in: text).first
        if let clock {
            let parts = clock.filter { $0.isNumber || $0 == ":" }.split(separator: ":").compactMap { Int($0) }
            let minute = parts.count > 1 ? parts[1] : 0
            if let hour = parts.first, hour < 24, minute < 60 {
                if clock.hasSuffix("pm") { hours = [(hour % 12 + 12, minute)] }
                else if clock.hasSuffix("am") { hours = [(hour % 12, minute)] }
                else if hour < 12 { hours = [(hour + 12, minute), (hour, minute)] }
                else { hours = [(hour, minute)] }
            }
        }
        if hours.isEmpty {
            if has("breakfast|this morning|yesterday morning") { hours = [(8, 0)] }
            else if has("lunch|noon") { hours = [(12, 30)] }
            else if has("dinner|tonight|last night|evening") { hours = [(19, 0)] }
        }
        guard yesterday || !hours.isEmpty,
              let day = calendar.date(byAdding: .day, value: yesterday ? -1 : 0, to: now) else { return nil }
        if hours.isEmpty { return day }
        let times = hours.compactMap { calendar.date(bySettingHour: $0.0, minute: $0.1, second: 0, of: day) }
        return times.first { $0 <= now } ?? now
    }

    enum Mark { case plain, caught, missed }

    private static let filler = Set("""
    a about also am an and at ate bite bowl bowls breakfast but cup cups dinner double drank eaten evening few finished for \
    five four g glass glasses gram grams had half handful have i in is it just kg large last left little lunch me ml morning \
    my night nine no noon not of on one only out piece pieces plate plus pm portion quarter seven side six skipped slice \
    slices small snack some spoon spoons tablespoon teaspoon ten that the then third three this to today tonight top \
    twice two under was we were with without yesterday eight
    """.split(separator: " ").map { FoodTable.key(String($0)) })

    /// The sentence cut into runs: words that became a food, words nothing was made of, and the rest.
    static func marks(_ sentence: String, names: [String]) -> [(text: String, mark: Mark)] {
        let caught = Set((names + leftOut(sentence)).flatMap { $0.split(separator: " ").map { FoodTable.key(String($0)) } })
        var runs: [(String, Mark)] = []
        var word = ""
        func close() {
            guard !word.isEmpty else { return }
            let key = FoodTable.key(word)
            let mark: Mark = key.isEmpty ? .plain : caught.contains(key) ? .caught : filler.contains(key) ? .plain : .missed
            runs.append((word, mark))
            word = ""
        }
        for character in sentence {
            if character.isLetter { word.append(character) } else { close(); runs.append((String(character), .plain)) }
        }
        close()
        return runs
    }

    /// Words for the cut or shape, which do not change what the food is.
    private static let parts: Set<String> = ["breast", "thigh", "fillet", "leg", "wing", "floret", "slice", "piece"]

    static func sameName(_ one: String, _ two: String) -> Bool {
        func words(_ name: String) -> [String] {
            var words = name.split(separator: " ").map { FoodTable.key(String($0)) }.filter { !$0.isEmpty }
            while words.count > 1, parts.contains(words[words.count - 1]) { words.removeLast() }
            return words
        }
        let a = words(one), b = words(two)
        // The last word names the food; the others only describe it.
        guard let last = a.last, last == b.last else { return false }
        return Set(a).isSubset(of: b) || Set(b).isSubset(of: a)
    }

    private static func groups(_ pattern: String, in text: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }
}

struct MealVersion: Codable, Equatable {
    var plate: Plate
    var time: Date
    var makerID: UUID
    /// The name of the agent's key, when an agent made this version.
    var by: String? = nil
}

struct UsualMeal: Equatable, Identifiable {
    var id: String
    var plate: Plate
}

extension Snapshot {
    private var plates: [(entry: Entry, plate: Plate)] {
        entries.compactMap { entry in entry.meal?.last.map { (entry, $0.plate) } }.sorted { $0.entry.time > $1.entry.time }
    }

    /// The meals logged most often, each as it was last eaten.
    var usualMeals: [UsualMeal] {
        var found: [String: (meal: UsualMeal, count: Int, order: Int)] = [:]
        for (order, item) in plates.enumerated() where !item.plate.items.isEmpty {
            let key = item.plate.items.map { $0.food?.id ?? FoodTable.key($0.name) }.sorted().joined(separator: "|")
            found[key, default: (UsualMeal(id: key, plate: item.plate), 0, order)].count += 1
        }
        return found.values.sorted { ($1.count, $0.order) < ($0.count, $1.order) }.prefix(3).map(\.meal)
    }

    /// Up to three foods that earlier meals like this one also had, with the usual amount.
    func maybeHidden(in plate: Plate) -> [MealItem] {
        var found: [(item: MealItem, count: Int)] = []
        for earlier in plates.map(\.plate) {
            guard earlier.items.contains(where: { item in plate.items.contains { $0.isSame(as: item) } }) else { continue }
            for item in earlier.items where !plate.items.contains(where: { $0.isSame(as: item) }) {
                if let index = found.firstIndex(where: { $0.item.isSame(as: item) }) { found[index].count += 1 }
                else { found.append((item, 1)) }
            }
        }
        // Stable order: more meals first, then the more recent one.
        return found.enumerated().sorted { ($1.element.count, $0.offset) < ($0.element.count, $1.offset) }.prefix(3).map {
            var item = $0.element.item
            if let id = item.food?.id, let grams = foodMemory?.usualGrams(of: id) { item.grams = Int(grams.rounded()) }
            item.usual = true
            return item
        }
    }
}

extension LocalStore {
    /// Does nothing when the id is already there, so a draft that was logged but not yet removed
    /// cannot count twice.
    mutating func log(_ plate: Plate, id: UUID = UUID(), areaID: UUID, makerID: UUID, time: Date,
                      words: String = "", photos: [UUID] = [], at now: Date = Date()) {
        update(at: now) { snapshot in
            guard !snapshot.entries.contains(where: { $0.id == id }) else { return }
            if !snapshot.areas.contains(where: { $0.id == areaID }) {
                snapshot.areas.append(Area(id: areaID, name: "Food", color: "pink", kinds: ["meal"]))
            }
            snapshot.entries.append(Entry(id: id, areaID: areaID, time: time, kind: "meal", values: plate.values,
                                          words: words, photos: photos, makerID: makerID, earlierVersionID: nil,
                                          meal: [MealVersion(plate: plate, time: now, makerID: makerID)]))
            snapshot.remember(plate)
        }
    }

    /// The earlier plate stays beside the new one.
    mutating func change(_ id: UUID, to plate: Plate, makerID: UUID, by: String? = nil, photos: [UUID]? = nil,
                         at now: Date = Date()) {
        update(at: now) { snapshot in
            guard let index = snapshot.entries.firstIndex(where: { $0.id == id }),
                  snapshot.entries[index].meal?.last?.plate != plate else { return }
            snapshot.entries[index].meal?.append(MealVersion(plate: plate, time: now, makerID: makerID, by: by))
            snapshot.entries[index].values = plate.values
            if let photos { snapshot.entries[index].photos = photos }
            snapshot.remember(plate)
        }
    }

    mutating func undoMealChange(_ id: UUID) {
        update { snapshot in
            guard let index = snapshot.entries.firstIndex(where: { $0.id == id }),
                  let versions = snapshot.entries[index].meal, versions.count > 1 else { return }
            snapshot.entries[index].meal?.removeLast()
            snapshot.entries[index].values = versions[versions.count - 2].plate.values
        }
    }

    mutating func remove(entry id: UUID) {
        update { $0.entries.removeAll { $0.id == id } }
    }
}

private extension Snapshot {
    mutating func remember(_ plate: Plate) {
        var memory = foodMemory ?? FoodMemory()
        for item in plate.items {
            if let id = item.food?.id { memory.record(grams: Double(item.grams), of: id) }
        }
        foodMemory = memory
    }
}
