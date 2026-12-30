import Foundation

enum DemoCard: String {
    case camera, meal, answer, number, blocks, profile, chats, diary
}

struct DemoFlow {
    var stack: [DemoCard] = []

    mutating func open(_ card: DemoCard) { stack.append(card) }
    mutating func close() { if !stack.isEmpty { stack.removeLast() } }
    mutating func finish() { stack.removeAll() }
}

struct DemoMeal {
    var rows = [("Oats", 80), ("Berries", 50)]
    var amountIndex = 9.0
    let shares = (1...10).map { Double($0) / 10 } + (3...20).map { Double($0) / 2 }

    var amount: Double { shares[Int(amountIndex)] }
    var calories: Int { Int(Double(rows.reduce(0) { $0 + rowCalories($1) }) * amount) }

    func rowCalories(_ row: (String, Int)) -> Int {
        let factors = ["Oats": 3.7, "Berries": 0.5, "Yogurt": 0.65]
        return Int(Double(row.1) * (factors[row.0] ?? 0))
    }

    mutating func adjust(_ index: Int, direction: Int) {
        guard rows.indices.contains(index) else { return }
        let grams = rows[index].1
        let step = grams <= 50 && !(grams == 50 && direction > 0) ? 5 : 10
        let next = max(0, grams + direction * step)
        if next == 0 { rows.remove(at: index) } else { rows[index].1 = next }
    }
}
