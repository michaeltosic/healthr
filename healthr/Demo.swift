import Foundation

enum DemoCard: String {
    case camera, meal, answer, number, blocks, parts, profile, chats, diary, hermes, goal, health, about, store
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
        /// A streamed answer that stops after these words.
        case cut(String)
    }

    private var replies: [Reply]
    private var down = false
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply] = []) { self.replies = replies }

    func setDown(_ down: Bool) { self.down = down }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        var status = 200
        var body = Data()
        switch try take(request) {
        case .answer(let text), .cut(let text):
            body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": text]]]])
        case .status(let code):
            status = code
        case .silent:
            try await Task.sleep(for: .seconds(3600))
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    /// The same replies as a stream, in the lines a Hermes sends.
    func lines(_ request: URLRequest) async throws -> (URLResponse, AsyncThrowingStream<String, Error>) {
        var status = 200
        var lines: [String] = []
        var ends = true
        switch try take(request) {
        case .answer(let text):
            lines = try Self.chunks(text) + [#"data: {"choices":[{"delta":{},"finish_reason":"stop"}]}"#, "data: [DONE]"]
        case .cut(let text):
            lines = try Self.chunks(text)
            ends = false
        case .status(let code):
            status = code
        case .silent:
            try await Task.sleep(for: .seconds(3600))
        }
        let sent = lines, finishes = ends
        return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                AsyncThrowingStream { continuation in
                    for line in sent { continuation.yield(line) }
                    continuation.finish(throwing: finishes ? nil : URLError(.networkConnectionLost))
                })
    }

    private static func chunks(_ text: String) throws -> [String] {
        var rest = Substring(text)
        var lines = [": keepalive", #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#]
        while !rest.isEmpty {
            let piece = ["choices": [["delta": ["content": String(rest.prefix(12))]]]]
            lines.append("data: " + String(decoding: try JSONSerialization.data(withJSONObject: piece), as: UTF8.self))
            rest = rest.dropFirst(12)
        }
        return lines
    }

    private func take(_ request: URLRequest) throws -> Reply {
        requests.append(request)
        if down { throw URLError(.cannotConnectToHost) }
        if request.httpMethod == "POST", !replies.isEmpty { return replies.removeFirst() }
        return .answer(Self.invented(request.httpBody ?? Data()))
    }

    /// What the demo's host says when no reply is scripted.
    private static func invented(_ body: Data) -> String {
        let sent = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let messages = sent?["messages"] as? [[String: Any]] ?? []
        let system = messages.first?["content"] as? String ?? ""
        let words = (messages.last?["content"] as? String ?? "").lowercased()
        // Today's goal line ends this way; a meal's own line does not.
        let leftOut = system.range(of: #"\d+ foods? not counted(?= today)"#, options: .regularExpression).map { system[$0] }
        let asking = leftOut.map {
            #"{"card":{"kind":"suggest","title":"What was left out today?","why":"\#($0). Tell me first, then I can judge your day."}}"#
        }
        if system.contains("This is a check-in") {
            return asking ?? #"{"card":{"kind":"suggest","title":"Skyr with raspberries next?","why":"You are short on protein today.","foods":[{"name":"skyr","grams":250},{"name":"raspberries","grams":50}]}}"#
        }
        if system.contains("You are ") {
            if Spoken.asksForBlock(words) { return block(words) }
            if words.range(of: "weight|muscle|goal|calories a day", options: .regularExpression) != nil {
                return #"I would hold the energy a little lower and keep protein high. {"goal":{"kcal":1850,"protein":130,"carbs":190,"fat":60}}"#
            }
            if let leftOut, let asking { return "I cannot judge today yet: \(leftOut). What was left out? \(asking)" }
            return #"Protein is what you are short of today. Breakfast gave you little of it. {"followups":["What should I eat?","Show my protein trend"],"card":{"kind":"suggest","title":"Skyr with raspberries?","why":"About 25 g of protein.","foods":[{"name":"skyr","grams":250},{"name":"raspberries","grams":50}]}}"#
        }
        // A photo gets the foods of the bundled sample, a sentence a small breakfast.
        return body.range(of: Data("image_url".utf8)) != nil
            ? #"{"foods":[{"name":"chicken breast","grams":160},{"name":"cauliflower","grams":110},{"name":"cherry tomatoes","grams":90},{"name":"green pepper","grams":50},{"name":"red onion","grams":35}]}"#
            : #"{"foods":[{"name":"oats","grams":80},{"name":"raspberries","grams":50}]}"#
    }

    /// The demo's reading of a sentence about a block, by the words a part is named with.
    private static func block(_ words: String) -> String {
        if words.contains("blood") { return #"{"nopart":true}"# }
        let number = [("calorie", "kcal"), ("kcal", "kcal"), ("sleep", "sleep"), ("step", "steps"), ("weight", "weight")]
            .first { words.contains($0.0) }?.1 ?? "protein"
        let parts = [("gauge", "gauge:\(number)"), ("ring", "gauge:\(number)"), ("left", "left:\(number)"),
                     ("line", "line:\(number)"), ("photo", "photos"), ("goal", "goal")]
            .filter { words.range(of: "\\b\($0.0)", options: .regularExpression) != nil }.map { "\"\($0.1)\"" }
        let face = words.contains("pareto") ? "pareto" : words.contains("today") ? "today" : "trend"
        let shape = parts.isEmpty ? #""number":"\#(number)","face":"\#(face)","size":2"#
            : #""parts":[\#(parts.joined(separator: ","))],"size":2"#
        return #"Here it is. {"card":{"kind":"block",\#(shape),"why":"You asked for it."}}"#
    }

    nonisolated func reader(key: String = "made-up", language: String = "English",
                            chats: ChatBook = ChatBook(file: nil)) -> HermesReader {
        HermesReader(address: URL(string: "made-up://host")!, key: key, language: language, chats: chats,
                     send: { try await self.send($0) }, lines: { try await self.lines($0) })
    }
}
