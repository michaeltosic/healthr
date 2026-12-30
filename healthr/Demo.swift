import Foundation

enum DemoCard: String {
    case camera, meal, answer, number, blocks, profile, chats, diary, hermes, goal, health, about, store
}

struct DemoFlow {
    var stack: [DemoCard] = []

    mutating func open(_ card: DemoCard) { stack.append(card) }
    mutating func close() { if !stack.isEmpty { stack.removeLast() } }
    mutating func finish() { stack.removeAll() }
}

extension LocalStore {
    /// Invented earlier meals, a goal, today's breakfast and an insight.
    mutating func addDemoMeals(table: FoodTable, areaID: UUID, makerID: UUID, now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let porridge = [Food(name: "oats", grams: 60), Food(name: "banana", grams: 115), Food(name: "milk", grams: 200)]
        let meals: [(time: Date, foods: [Food])] = [
            (today.addingTimeInterval((8 - 48) * 3600), porridge),
            (today.addingTimeInterval((19 - 48) * 3600), [Food(name: "chicken breast", grams: 150), Food(name: "rice", grams: 180), Food(name: "cauliflower", grams: 120)]),
            (today.addingTimeInterval((8 - 24) * 3600), porridge),
            (now, [Food(name: "oats", grams: 80), Food(name: "raspberries", grams: 50)]),
        ]
        for meal in meals {
            let items = meal.foods.map { table.item($0, memory: FoodMemory(), known: []) }
            log(Plate(items: items), areaID: areaID, makerID: makerID, time: meal.time, at: meal.time)
        }
        setGoal(Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55), area: areaID, maker: makerID,
                now: calendar.date(byAdding: .day, value: -1, to: now) ?? now, calendar: calendar)
        update(at: now) {
            $0.cards.append(Card(id: UUID(), question: nil,
                                 result: "With 30 g of protein at lunch you reached your goal on 5 of 6 days.",
                                 answer: nil, undoChangeID: nil))
        }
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
        // A photo gets the foods of the bundled sample, a sentence a small breakfast.
        let photo = request.httpBody?.range(of: Data("image_url".utf8)) != nil
        var reply = Reply.answer(photo
            ? #"{"foods":[{"name":"chicken breast","grams":160},{"name":"cauliflower","grams":110},{"name":"cherry tomatoes","grams":90},{"name":"green pepper","grams":50},{"name":"red onion","grams":35}]}"#
            : #"{"foods":[{"name":"oats","grams":80},{"name":"raspberries","grams":50}]}"#)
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
