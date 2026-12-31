import Foundation

/// Grams per 100 g of food, or of a counted portion; energy in kcal.
/// nil means the source has no value, which is not the same as zero.
struct Nutrients: Codable, Equatable {
    var kcal, protein, carbs, fat, sugar, fiber: Double?

    func portion(grams: Double) -> Nutrients {
        let factor = grams / 100
        return Nutrients(kcal: kcal.map { $0 * factor }, protein: protein.map { $0 * factor },
                         carbs: carbs.map { $0 * factor }, fat: fat.map { $0 * factor },
                         sugar: sugar.map { $0 * factor }, fiber: fiber.map { $0 * factor })
    }
}

struct FoodFacts: Codable, Equatable, Identifiable {
    /// A BLS code, or a barcode for an Open Food Facts product.
    var id: String
    var name: String
    var per100g: Nutrients
}

/// Both licences ask for this wherever their numbers are shown.
enum FoodCredit {
    static let table = "Max Rubner-Institut (2025): Bundeslebensmittelschlüssel (BLS), Version 4.0. CC BY 4.0."
    static let barcodes = "Product data from Open Food Facts, under the Open Database License (ODbL)."
}

/// What the person taught the app: which food their words mean and how much they usually eat.
struct FoodMemory: Codable, Equatable {
    private(set) var choices: [String: String] = [:]
    private(set) var portions: [String: [Double]] = [:]

    mutating func remember(_ words: String, means foodID: String) {
        let key = FoodTable.key(words)
        if !key.isEmpty { choices[key] = foodID }
    }

    mutating func record(grams: Double, of foodID: String) {
        guard grams > 0, grams.isFinite else { return }
        // The middle of the last five, so that one unusual plate does not become the habit.
        portions[foodID] = Array(((portions[foodID] ?? []) + [grams]).suffix(5))
    }

    /// Adds what a store kept. This phone's wins where both know the words or the food.
    mutating func add(_ other: FoodMemory) {
        choices.merge(other.choices) { own, _ in own }
        portions.merge(other.portions) { own, _ in own }
    }

    func usualGrams(of foodID: String) -> Double? {
        guard let recent = portions[foodID]?.sorted(), !recent.isEmpty else { return nil }
        return (recent[(recent.count - 1) / 2] + recent[recent.count / 2]) / 2
    }

    func choice(for words: String) -> String? { choices[FoodTable.key(words)] }
}

enum FoodMatch: Equatable {
    case found(FoodFacts, close: [FoodFacts])
    /// Nothing is counted; the person is asked, with these as possible answers.
    case unknown(suggestions: [FoodFacts])
}

struct FoodTable {
    private struct Row {
        var food: FoodFacts
        var words: [(text: String, aside: Bool)]
        /// The first two words of the name, where BLS puts what the food is.
        var head: Set<String>
    }

    private var rows: [Row] = []
    private var index: [String: Int] = [:]

    var count: Int { rows.count }

    func food(id: String) -> FoodFacts? { index[id].map { rows[$0].food } }

    static func bundled() throws -> FoodTable {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "bls", withExtension: "tsv") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try FoodTable(tsv: String(contentsOf: url, encoding: .utf8))
    }

    init(tsv: String) throws {
        for line in tsv.split(separator: "\n") {
            let cells = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard cells.count == 8 else { throw CocoaError(.fileReadCorruptFile) }
            let values = cells[2...].map { Double($0) }
            let food = FoodFacts(id: cells[0], name: cells[1], per100g: Nutrients(
                kcal: values[0], protein: values[1], carbs: values[2],
                fat: values[3], sugar: values[4], fiber: values[5]))
            let words = Self.words(food.name)
            index[food.id] = rows.count
            rows.append(Row(food: food, words: words,
                            head: Set(words.filter { !$0.aside }.prefix(2).map(\.text))))
        }
    }

    /// `known` holds barcode products, so that a remembered correction can point at one.
    func match(_ words: String, memory: FoodMemory = FoodMemory(), known: [FoodFacts] = []) -> FoodMatch {
        let query = Set(Self.words(words).map(\.text))
        guard !query.isEmpty else { return .unknown(suggestions: []) }

        var full: [(row: Row, cost: Int)] = []
        var partial: [(row: Row, hits: Int, cost: Int)] = []
        for row in rows {
            let hits = query.intersection(row.words.map(\.text)).count
            guard hits > 0, !query.isDisjoint(with: row.head) else { continue }
            let cost = Self.cost(row, query: query)
            if hits == query.count { full.append((row, cost)) } else { partial.append((row, hits, cost)) }
        }
        full.sort { ($0.cost, $0.row.food.name.count, $0.row.food.id) < ($1.cost, $1.row.food.name.count, $1.row.food.id) }
        partial.sort { (-$0.hits, $0.cost, $0.row.food.id) < (-$1.hits, $1.cost, $1.row.food.id) }

        let remembered = memory.choice(for: words).flatMap { id in
            food(id: id) ?? known.first { $0.id == id }
        }
        let best = remembered
            ?? Self.defaults[Self.key(words)].flatMap { food(id: $0) }
            ?? full.first?.row.food
        let others = (full.map(\.row.food) + partial.map(\.row.food)).filter { $0.id != best?.id }
        guard let best else { return .unknown(suggestions: Array(others.prefix(3))) }
        return .found(best, close: Array(others.prefix(3)))
    }

    /// The same key for "Bananas", "a banana" and "banana".
    static func key(_ text: String) -> String {
        words(text).map(\.text).sorted().joined(separator: " ")
    }

    /// Lower is a plainer row: each word nobody said counts against it, preparation words least.
    private static func cost(_ row: Row, query: Set<String>) -> Int {
        var cost = 0
        for word in row.words where !query.contains(word.text) {
            switch word.text {
            case "raw", "mature", "fresh", "pasteurised": cost += 1
            case "boiled": cost += 2
            default: cost += word.aside ? 2 : 4
            }
        }
        if let first = row.words.first, !query.contains(first.text) { cost += 3 }
        return cost
    }

    private static let ignored: Set<String> = ["a", "an", "the", "of", "some", "my", "and", "with", "in", "min", "max"]
    private static let synonyms = ["yoghurt": "yogurt", "cooked": "boiled", "soy": "soya", "chilli": "chili"]

    private static func words(_ text: String) -> [(text: String, aside: Bool)] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var result: [(String, Bool)] = []
        var word = ""
        var depth = 0
        for character in folded + " " {
            if character.isLetter { word.append(character); continue }
            if !word.isEmpty {
                let stem = singular(word)
                if !ignored.contains(stem) { result.append((synonyms[stem] ?? stem, depth > 0)) }
                word = ""
            }
            if character == "(" { depth += 1 }
            if character == ")" { depth -= 1 }
        }
        return result
    }

    private static func singular(_ word: String) -> String {
        guard word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us") else { return word }
        if word.hasSuffix("ies") { return word.dropLast(3) + "y" }
        if word.hasSuffix("oes") { return String(word.dropLast(2)) }
        return String(word.dropLast())
    }

    /// Plain words whose everyday meaning is not the plainest row of the table: people who say
    /// "rice" or "egg" ate it cooked, and "milk" or "butter" is one particular row among many.
    private static let defaults: [String: String] = Dictionary(uniqueKeysWithValues: [
        ("almond", "H210100"), ("almond milk", "H800000"), ("bacon", "W415082"), ("beer", "P163000"),
        ("bell pepper", "G543100"), ("cherry tomatoes", "G561100"), ("cream cheese", "M710800"), ("ham", "W424000"),
        ("bread", "B311000"), ("brown rice", "C351032"), ("butter", "Q630000"), ("cheddar", "M303700"),
        ("chicken breast", "V416182"), ("chickpeas", "H720902"), ("chips", "K280100"), ("coffee", "N410100"),
        ("cola", "N330000"), ("couscous", "C119232"), ("egg", "E111132"), ("french fries", "K130592"),
        ("fried egg", "E111182"), ("greek yogurt", "M141500"), ("ice cream", "S241000"), ("ketchup", "R141100"),
        ("kidney beans", "H742132"), ("lentils", "H730132"), ("mayonnaise", "Q991000"), ("milk", "M111300"),
        ("mozzarella", "M032100"), ("muesli", "C512600"), ("mushroom", "K701100"), ("oat milk", "C660000"),
        ("oatmeal", "X9A2120"), ("oats", "C133000"), ("pasta", "E401032"), ("porridge", "X9A2120"),
        ("potato", "X610042"), ("quark", "M713300"), ("quinoa", "C118032"), ("raw rice", "C352000"), ("red onion", "G480100"),
        ("rice", "X820162"), ("salmon", "T410082"), ("soy milk", "H841100"), ("spaghetti", "E401032"),
        ("sugar", "S111000"), ("sweet potato", "K420132"), ("tea", "N630000"), ("tuna", "T121902"),
        ("water", "N110000"), ("white bread", "B311000"), ("whole milk", "M111300"),
        ("whole wheat bread", "B111000"), ("wine", "P2A3000"), ("yogurt", "M141300"),
    ].map { (key($0.0), $0.1) })
}
