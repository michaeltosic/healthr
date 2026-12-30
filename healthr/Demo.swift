import Foundation

enum DemoCard: String {
    case camera, meal, answer, number, blocks, profile, chats, diary, hermes, reading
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

/// Answers like a Hermes host, for demo mode and tests. Nothing leaves the device.
actor MadeUpHost {
    enum Reply {
        case answer(String)
        case status(Int)
        case silent
    }

    private var replies: [Reply]
    private var down = false
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply] = []) { self.replies = replies }

    func setDown(_ down: Bool) { self.down = down }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        if down { throw URLError(.cannotConnectToHost) }
        var reply = Reply.answer(#"{"foods":[{"name":"oats","grams":80},{"name":"berries","grams":50}]}"#)
        if request.httpMethod == "POST", !replies.isEmpty { reply = replies.removeFirst() }
        var status = 200
        var body = Data()
        switch reply {
        case .answer(let text):
            body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]])
        case .status(let code):
            status = code
        case .silent:
            try await Task.sleep(for: .seconds(3600))
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    nonisolated func reader(key: String = "made-up", language: String = "English",
                            chats: ChatBook = ChatBook(file: nil)) -> HermesReader {
        HermesReader(address: URL(string: "made-up://host")!, key: key, language: language, chats: chats,
                     send: { try await self.send($0) })
    }
}
