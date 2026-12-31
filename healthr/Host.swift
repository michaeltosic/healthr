import Foundation
import Observation

/// Who answers: the name and color the person gave their host, or nobody.
struct HostChoice: Codable, Equatable {
    var name = ""
    var hue = 0
    var none = false
    /// The model name a connected host listed; a Hermes takes any.
    var model: String?
    /// Nil answers with the profile's default.
    var picked: ModelChoice?
    /// The person's user ID in Telegram, by which their chats there are told apart.
    var telegram: String?
}

/// Something a host offers. Nothing of it happens until the person says yes.
struct HostCard: Codable, Equatable {
    enum Kind: String, Codable { case correct, meal, suggest, block }
    var kind: Kind
    var title: String
    var why: String
    var foods: [Food] = []
    /// When a missed meal was eaten.
    var time: Date?
    /// The meal to correct, as the host saw it and as it would be.
    var entry: UUID?
    var before: Plate?
    var after: Plate?
    var block: BlockShape?
}

struct HostTurn: Codable, Equatable, Identifiable {
    var id = UUID()
    var you: Bool
    var text: String
    var followups: [String] = []
}

/// The last yes, while it can still be taken back.
struct HostUndo: Codable, Equatable {
    var said: String
    var entry: UUID?
    var plate: Plate?
    var block: UUID?
}

/// The one conversation of a person with their host.
struct Talk: Codable, Equatable {
    var session = "healthr-talk-" + UUID().uuidString
    var turns: [HostTurn] = []
    var card: HostCard?
    var done: HostUndo?
    var declined: [String] = []
    var checked: String?
    var checkedAt: Date?
}

/// What a host may put after its words. Anything that does not fit is refused whole.
enum HostForm {
    struct Offer: Equatable {
        var followups: [String] = []
        var card: HostCard?
        var goal: Macros?
        /// The person asked for a block that no part can show.
        var noPart = false
    }

    /// The words to show, and the form after them when there is one.
    static func split(_ reply: String) -> (text: String, form: String?) {
        let marks = [reply.range(of: "```"), reply.range(of: "{")].compactMap { $0?.lowerBound }
        guard let start = marks.min() else { return (reply.trimmingCharacters(in: .whitespacesAndNewlines), nil) }
        let rest = reply[start...]
        var form = String(rest)
        if let open = rest.firstIndex(of: "{"), let close = rest.lastIndex(of: "}"), open < close {
            form = String(rest[open...close])
        }
        return (String(reply[..<start]).trimmingCharacters(in: .whitespacesAndNewlines), form)
    }

    /// `meals` are those the host was shown, in the order of their numbers.
    static func read(_ form: String, meals: [Entry], now: Date, calendar: Calendar = .current,
                     item: (Food) -> MealItem) -> Offer? {
        guard var object = try? JSONSerialization.jsonObject(with: Data(form.utf8)) as? [String: Any] else { return nil }
        // Models copy a card's shape from the instructions without the "card" key around it.
        if object["kind"] != nil { object = ["card": object] }
        guard let top = fields(object, ["followups", "card", "goal", "nopart"]) else { return nil }
        var offer = Offer()
        if let value = top["nopart"] {
            guard value as? Bool == true, top["card"] == nil else { return nil }
            offer.noPart = true
        }
        if let followups = top["followups"] {
            guard let list = followups as? [String], list.count <= 3 else { return nil }
            for words in list {
                guard let words = text(words, 80) else { return nil }
                offer.followups.append(words)
            }
        }
        if let goal = top["goal"] {
            guard let goal = fields(goal, ["kcal", "protein", "carbs", "fat"]) else { return nil }
            var split = Macros()
            for part in Macro.allCases {
                guard let value = whole(goal[part.rawValue]), part.bounds.contains(value) else { return nil }
                split[part] = value
            }
            // A split that does not add up to its own energy is not a split.
            let energy = 4 * split.protein + 4 * split.carbs + 9 * split.fat
            guard abs(energy - split.kcal) * 10 <= split.kcal else { return nil }
            offer.goal = split
        }
        if let value = top["card"] {
            guard let card = card(value, meals: meals, now: now, calendar: calendar, item: item) else { return nil }
            offer.card = card
        }
        return offer
    }

    private static func card(_ value: Any, meals: [Entry], now: Date, calendar: Calendar,
                             item: (Food) -> MealItem) -> HostCard? {
        guard let name = (value as? [String: Any])?["kind"] as? String, let kind = HostCard.Kind(rawValue: name) else {
            return nil
        }
        let allowed: [HostCard.Kind: Set<String>] = [
            .correct: ["meal", "foods"], .meal: ["foods", "time"], .suggest: ["title", "foods"],
            .block: ["number", "face", "size", "parts"],
        ]
        guard let found = fields(value, allowed[kind]!.union(["kind", "why"])) else { return nil }
        var why = ""
        if let value = found["why"] {
            guard let value = text(value, 200) else { return nil }
            why = value
        }
        var foods: [Food] = []
        if let value = found["foods"] {
            guard let list = HermesReader.checked(list: value) else { return nil }
            foods = list
        }
        switch kind {
        case .correct:
            guard let number = whole(found["meal"]), meals.indices.contains(number - 1), !foods.isEmpty else { return nil }
            let entry = meals[number - 1]
            guard let before = entry.meal?.last?.plate else { return nil }
            var after = before
            // A food that stays keeps its numbers, such as those of a scanned product.
            after.items = foods.map { food in
                guard var kept = before.items.first(where: { $0.name.caseInsensitiveCompare(food.name) == .orderedSame })
                else { return item(food) }
                if kept.grams != food.grams { kept.usual = false }
                kept.grams = food.grams
                return kept
            }
            guard after != before else { return nil }
            let when = entry.time.formatted(.dateTime.weekday(.wide).hour().minute().locale(Locale(identifier: "en_US")))
            return HostCard(kind: kind, title: "Change your meal of \(when)?", why: why, entry: entry.id,
                            before: before, after: after)
        case .meal:
            guard !foods.isEmpty else { return nil }
            var time = now
            if let value = found["time"] {
                let parts = (value as? String)?.split(separator: ":").compactMap { Int($0) } ?? []
                guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]),
                      let at = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: now) else { return nil }
                time = min(at, now)
            }
            return HostCard(kind: kind, title: "Did you also eat \(foods.map(\.name).joined(separator: ", "))?", why: why,
                            foods: foods, time: time)
        case .suggest:
            guard let title = found["title"].flatMap({ text($0, 80) }) else { return nil }
            return HostCard(kind: kind, title: title, why: why, foods: foods)
        case .block:
            guard let size = whole(found["size"]) else { return nil }
            var shape = BlockShape(parts: [], size: size)
            if let value = found["parts"] {
                guard found["number"] == nil, found["face"] == nil, let parts = value as? [String] else { return nil }
                shape.parts = parts
            } else {
                guard let number = found["number"] as? String, let face = found["face"] as? String else { return nil }
                (shape.number, shape.face) = (number, face)
            }
            guard shape.isValid else { return nil }
            return HostCard(kind: kind, title: "Add this block to Home? \(shape.title)", why: why, block: shape)
        }
    }

    /// The object's values without nulls, or nil when it holds a key the form does not know.
    private static func fields(_ value: Any, _ allowed: Set<String>) -> [String: Any]? {
        guard let object = value as? [String: Any], Set(object.keys).isSubset(of: allowed) else { return nil }
        return object.filter { !($0.value is NSNull) }
    }

    private static func text(_ value: Any, _ limit: Int) -> String? {
        guard let words = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !words.isEmpty, words.count <= limit else { return nil }
        return words
    }

    private static func whole(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, number.doubleValue == number.doubleValue.rounded(),
              abs(number.doubleValue) < 100_000 else { return nil }
        return number.intValue
    }
}

/// What a host is told about blocks, so that a sentence becomes a description the app can draw.
enum BlockPrompt {
    static let text = [
        #"A block card puts a block or widget on their Home, when they ask for one. For one number today, as a trend "#
            + #"over two weeks or as a Pareto of its missed days: {"kind":"block","number":"protein","face":"today","size":1,"why":"..."}. "#
            + "face is today, trend or pareto.",
        #"When they name a part or want several things: {"kind":"block","parts":["gauge:protein","left:protein"],"size":1,"why":"..."} "#
            + "with one to three parts and no number or face. A part is number:N (today's value), gauge:N (a ring filling "
            + "toward the goal), left:N (what is left to the goal), line:N (a line chart of the last two weeks), "
            + "pareto:N, photos (their last meal photos), goal (their whole food goal, always alone) or note:your own "
            + "words of at most \(Part.noteLimit) characters. gauge and left do not work with asleep or weight.",
        "N and number are " + Metric.allCases.map(\.rawValue).joined(separator: ", ")
            + " (asleep is bedtime, meals is meals logged). Use exactly the parts they ask for. size 1 is small, 2 is wide; "
            + "three parts need 2.",
        #"When they ask for a block and no number or part can show what they want, send "nopart":true and no card."#,
    ].joined(separator: "\n")
}

/// How a sentence in the field is meant, read on the device by fixed rules.
enum Spoken {
    static func isQuestion(_ words: String) -> Bool {
        let words = words.lowercased()
        return words.hasSuffix("?")
            || words.range(of: #"^(what|how|why|when|which|who|should|can|could|did|do|does|is|am|are|show|suggest|help)\b"#,
                           options: .regularExpression) != nil
            || words.range(of: #"\b(block|widget|chart|pareto|trend)\b"#, options: .regularExpression) != nil
    }

    /// Asks for something on Home, so a host describes it or the list of parts opens.
    static func asksForBlock(_ words: String) -> Bool {
        !isMeal(words) && words.lowercased().range(
            of: #"\b(block|widget|tile|chart|graph|gauge|ring|pareto|trend)s?\b|\b(on|to) (my )?home\b|\bas an? line\b"#,
            options: .regularExpression) != nil
    }

    /// Says that something was eaten, so it is a meal even while a card waits for an answer.
    static func isMeal(_ words: String) -> Bool {
        words.lowercased().range(of: #"^(i (also )?(had|ate|drank)|had|ate)\b|^\d+\s?(g|ml)\b"#,
                                 options: .regularExpression) != nil
    }

    /// Nil when the words say more than yes or no.
    static func yes(_ words: String) -> Bool? {
        let words = words.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))
            .replacingOccurrences(of: #",? (please|thanks|thank you)$"#, with: "", options: .regularExpression)
        if ["yes", "yeah", "yep", "ok", "okay", "sure", "do it", "yes do it", "log it", "add it", "go ahead"].contains(words) {
            return true
        }
        if ["no", "nope", "not now", "not today", "no thanks", "leave it", "don't", "keep it as it is"].contains(words) {
            return false
        }
        return nil
    }
}

typealias HermesLines = @Sendable (URLRequest) async throws -> (URLResponse, AsyncThrowingStream<String, Error>)

/// When the host was last heard from.
private actor Heard {
    private var last = ContinuousClock.now
    func now() { last = .now }
    var silence: Duration { last.duration(to: .now) }
}

extension HermesReader {
    /// One turn of the kept conversation, handed to `update` as it is written. Hermes keeps the history of
    /// `session` itself and ignores `history`, which is for hosts that keep none.
    func talk(session: String, system: String, history: [HostTurn], words: String,
              update: @escaping @Sendable (String) async -> Void) async throws -> String {
        var request = request(.completions)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(session, forHTTPHeaderField: "X-Hermes-Session-Id")
        let earlier = history.map { ["role": $0.you ? "user" : "assistant", "content": $0.text] }
        var body: [String: Any] = [
            "model": picked?.model ?? model, "stream": true,
            "messages": [["role": "system", "content": system]] + earlier + [["role": "user", "content": words]],
        ]
        // Hermes takes a model from a request only together with its provider.
        if let picked { body["provider"] = picked.provider }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let heard = Heard(), lines = lines, limit = timeLimit, sent = request
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                do {
                    let (response, stream) = try await lines(sent)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 401 || status == 403 { throw ReaderError.wrongKey }
                    guard (200..<300).contains(status) else { throw ReaderError.refused(status) }
                    var answer = "", other = "", ended = false
                    for try await line in stream {
                        await heard.now()
                        // Hermes also sends comments and events of its own, which carry no words.
                        guard line.hasPrefix("data:") else {
                            if !line.hasPrefix(":") && !line.hasPrefix("event:") { other += line }
                            continue
                        }
                        let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if data == "[DONE]" { ended = true; break }
                        let chunk = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]
                        let choice = (chunk?["choices"] as? [[String: Any]])?.first
                        if let more = (choice?["delta"] as? [String: Any])?["content"] as? String, !more.isEmpty {
                            answer += more
                            await update(answer)
                        }
                        if let reason = choice?["finish_reason"] as? String {
                            guard reason == "stop" else { throw ReaderError.badAnswer }
                            ended = true
                        }
                    }
                    if ended { return answer }
                    // A host that does not stream answers with one whole completion.
                    let whole = try? JSONSerialization.jsonObject(with: Data(other.utf8)) as? [String: Any]
                    let message = (whole?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
                    guard let content = message?["content"] as? String else { throw ReaderError.lost }
                    await update(content)
                    return content
                } catch let error as URLError {
                    switch error.code {
                    case .timedOut: throw ReaderError.timedOut
                    case .networkConnectionLost: throw ReaderError.lost
                    default: throw ReaderError.unreachable
                    }
                }
            }
            group.addTask {
                // A long answer may take as long as it likes; only silence ends it.
                while await heard.silence < limit {
                    try await Task.sleep(for: limit - (await heard.silence))
                }
                throw ReaderError.timedOut
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

/// The person's host: its conversation, the one card it has open, and what a yes did.
@MainActor @Observable
final class HostChat {
    /// The maker of the versions a yes to the host writes.
    static let maker = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    static let needsHost = "That needs a host. Without one I log, count and draw."
    static let refused = "Your host sent something the app could not use, so nothing was changed."
    static let noPart = "No part shows that."

    private(set) var choice = HostChoice()
    private(set) var talk = Talk()
    /// The answer while it is being written, or nil.
    private(set) var writing: String?
    private(set) var problem: String?
    /// Counts the times a sentence asked for a block no part can show, so that the list of parts opens.
    private(set) var noParts = 0
    /// Hidden foods the host named for a draft, by the draft.
    private(set) var hidden: [UUID: [MealItem]] = [:]
    @ObservationIgnored private var asking: Task<HostForm.Offer?, Never>?
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var file: URL?
    @ObservationIgnored private let choiceFile: URL
    @ObservationIgnored private unowned let meals: Meals

    init(meals: Meals, support: URL) {
        self.meals = meals
        choiceFile = support.appendingPathComponent("host.json")
        if let data = try? Data(contentsOf: choiceFile), let saved = try? JSONDecoder().decode(HostChoice.self, from: data) {
            choice = saved
        }
    }

    var name: String { choice.name.isEmpty ? (meals.demo ? "Pip" : "Hermes") : choice.name }
    /// Whether there is anyone to ask.
    var there: Bool { meals.hostReader != nil }

    func choose(_ next: HostChoice) {
        if next.none && !choice.none { stop() }
        choice = next
        do { try JSONEncoder().encode(next).write(to: choiceFile, options: .atomic) }
        catch { problem = error.localizedDescription }
    }

    /// The demo's conversation and the person's own are never one.
    func open(_ file: URL) {
        guard file != self.file else { return }
        stop()
        self.file = file
        hidden = [:]
        problem = nil
        // A conversation that cannot be read starts over; it holds nothing the diary does not.
        talk = (try? JSONDecoder().decode(Talk.self, from: Data(contentsOf: file))) ?? Talk()
    }

    /// Another host, or none connected any more: what the last one said goes.
    func forget(model: String?) {
        stop()
        choice.model = model
        // Another Hermes has another list.
        choice.picked = nil
        choose(choice)
        hidden = [:]
        problem = nil
        talk = Talk()
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        do { try FileManager.default.removeItem(at: file) } catch { problem = error.localizedDescription }
    }

    func stop() {
        asking?.cancel()
        asking = nil
        writing = nil
    }

    private func keep() {
        guard let file else { return }
        do { try JSONEncoder().encode(talk).write(to: file, options: .atomic) }
        catch { problem = error.localizedDescription }
    }

    // MARK: Asking

    /// Puts the words into the conversation and writes the answer as it arrives.
    @discardableResult
    func ask(_ words: String) -> Task<HostForm.Offer?, Never>? {
        stop()
        problem = nil
        talk.turns.append(HostTurn(you: true, text: words))
        talk.turns = Array(talk.turns.suffix(40))
        keep()
        guard let reader = meals.hostReader else {
            say(meals.locked ? Meals.lockedProblem : Self.needsHost)
            return nil
        }
        writing = ""
        let shown = recentMeals()
        let session = talk.session, history = Array(talk.turns.dropLast().suffix(10))
        let system = prompt(shown)
        let task = Task { [weak self] () -> HostForm.Offer? in
            do {
                let reply = try await reader.talk(session: session, system: system, history: history, words: words) { [weak self] text in
                    await self?.write(HostForm.split(text).text)
                }
                return Task.isCancelled ? nil : self?.take(reply, meals: shown)
            } catch {
                if !Task.isCancelled { self?.fail(error) }
                return nil
            }
        }
        asking = task
        return task
    }

    /// The last words again, after the answer to them was lost or refused.
    func askAgain() {
        guard let last = talk.turns.lastIndex(where: \.you) else { return }
        let words = talk.turns[last].text
        talk.turns.removeSubrange(last...)
        ask(words)
    }

    /// Words while a card is open. A plain yes or no presses its button; anything else goes to the host,
    /// which may offer another card. Returns the draft a yes opened.
    func answer(_ words: String) -> UUID? {
        guard talk.card != nil, let yes = Spoken.yes(words) else {
            ask(words)
            return nil
        }
        stop()
        talk.turns.append(HostTurn(you: true, text: words))
        if yes {
            let draft = accept()
            say(talk.done?.said ?? problem ?? "Check it and log it.")
            return draft
        }
        decline()
        say("Fine. I will leave it.")
        return nil
    }

    /// A split for a goal sentence, or nil when the host is absent, silent or sent none that holds.
    func proposeGoal(_ words: String) async -> Macros? {
        guard there else { return nil }
        return await ask(words)?.value?.goal
    }

    private func write(_ text: String) {
        if writing != nil && !Task.isCancelled { writing = text }
    }

    private func say(_ text: String, followups: [String] = []) {
        talk.turns.append(HostTurn(you: false, text: text, followups: followups))
        keep()
    }

    private func take(_ reply: String, meals shown: [Entry]) -> HostForm.Offer? {
        writing = nil
        let (text, form) = HostForm.split(reply)
        let offer = form.flatMap { read($0, meals: shown) }
        if form != nil && offer == nil { problem = Self.refused }
        if let card = offer?.card {
            talk.card = card
            talk.done = nil
        }
        if offer?.noPart == true { noParts += 1 }
        let words = offer?.noPart == true ? Self.noPart : !text.isEmpty ? text : offer?.card?.title ?? offer?.goal.map { "I propose \(Macro.kcal.text($0.kcal)) a day." } ?? ""
        if !words.isEmpty { say(words, followups: offer?.followups ?? []) }
        keep()
        return offer
    }

    private func fail(_ error: Error) {
        // What arrived stays readable; no form is taken from part of an answer.
        if let partial = writing, !partial.isEmpty { say(partial) }
        writing = nil
        problem = error.localizedDescription
    }

    private func read(_ form: String, meals shown: [Entry]) -> HostForm.Offer? {
        HostForm.read(form, meals: shown, now: Date(), item: meals.item)
    }

    // MARK: On its own

    /// Asks once whether there is one thing worth a card. A missed check is silent: nothing was asked
    /// for, and the next change to the day asks again.
    func checkIn(now: Date = Date()) async {
        guard !checking, writing == nil, talk.card == nil, talk.done == nil, let reader = meals.hostReader,
              let snapshot = meals.store?.snapshot else { return }
        let today = snapshot.meals(on: now)
        let day = dayKey(now) + today.map { "\($0.id)\($0.meal?.count ?? 0)" }.joined()
        // A real host is asked at most every ten minutes; the made-up one costs nothing.
        guard day != talk.checked, meals.demo || now.timeIntervalSince(talk.checkedAt ?? .distantPast) >= 600 else { return }
        checking = true
        defer { checking = false }
        talk.checkedAt = now
        keep()
        let shown = recentMeals()
        let asked = file
        let system = prompt(shown) + " This is a check-in, not a question: answer with JSON only, "
            + #"{"card":...} with the one card most worth the person's attention now, or {} when there is none."#
        guard let reply = try? await reader.ask(system, "Look at my diary.") else { return }
        // The connection or the card may have changed while the host was thinking.
        guard asked == file, talk.card == nil, talk.done == nil else { return }
        talk.checked = day
        if let form = HostForm.split(reply).form, let card = read(form, meals: shown)?.card,
           !talk.declined.contains(key(card)), !isOnHome(card) {
            talk.card = card
        }
        keep()
    }

    /// Up to three foods the host thinks a draft may hide, from its names and earlier meals.
    func findHidden(in plate: Plate, for draft: UUID) async {
        guard hidden[draft] == nil, !plate.items.isEmpty, let reader = meals.hostReader, !meals.demo else { return }
        hidden[draft] = []
        let earlier = recentMeals().prefix(20).compactMap { $0.meal?.last?.plate.title }.joined(separator: "; ")
        let system = "Use no tools. A meal photo was read. Name up to three foods that may be hidden in it, such as "
            + "oil, sauce or what lies underneath, judging by the foods listed and earlier meals. Answer with JSON only: "
            + #"{"foods":[{"name":"...","grams":0}]}."# + " Earlier meals: \(earlier)."
        guard let reply = try? await reader.ask(system, plate.title), let foods = HermesReader.checked(reply) else {
            // Asked again the next time the card opens.
            hidden[draft] = nil
            return
        }
        hidden[draft] = foods.prefix(3).map(meals.item)
    }

    // MARK: Yes, no and undo

    /// Does what the open card says. Returns the draft to show, when the card was about a meal to log.
    @discardableResult
    func accept() -> UUID? {
        guard let card = talk.card else { return nil }
        problem = nil
        var draft: UUID?
        switch card.kind {
        case .correct:
            guard let id = card.entry, let after = card.after,
                  meals.store?.snapshot.entries.first(where: { $0.id == id })?.meal?.last?.plate == card.before else {
                let said = "That meal has changed since, so nothing was changed."
                problem = said
                talk.done = HostUndo(said: said)
                break
            }
            guard meals.save({ $0.change(id, to: after, makerID: Self.maker, by: name) }) else { return nil }
            talk.done = HostUndo(said: "Changed.", entry: id, plate: after)
        case .block:
            guard let offered = card.block else { break }
            let block = Block(shape: offered, by: name)
            guard meals.save({ $0.update { $0.editHome { $0.insert(block, at: 0) } } }) else { return nil }
            talk.done = HostUndo(said: "It is on your Home now.", block: block.id)
        case .meal, .suggest:
            guard !card.foods.isEmpty else { break }
            guard meals.change({ draft = try $0.add(offered: card.foods.map(meals.item), time: card.time ?? Date()) }) else {
                problem = meals.problem
                return nil
            }
        }
        talk.card = nil
        keep()
        return draft
    }

    func decline() {
        guard let card = talk.card else { return }
        talk.declined = Array((talk.declined + [key(card)]).suffix(10))
        talk.card = nil
        keep()
    }

    func undo() {
        guard let done = talk.done else { return }
        problem = nil
        if let id = done.entry {
            guard meals.store?.snapshot.entries.first(where: { $0.id == id })?.meal?.last?.plate == done.plate else {
                let said = "That meal has changed since. Undo it on the meal itself."
                problem = said
                talk.done = HostUndo(said: said)
                return keep()
            }
            guard meals.save({ $0.undoMealChange(id) }) else { return }
        }
        if let id = done.block {
            guard meals.save({ $0.update { $0.editHome { $0.removeAll { $0.id == id } } } }) else { return }
        }
        talk.done = nil
        keep()
    }

    func dismiss() {
        talk.done = nil
        keep()
    }

    private func key(_ card: HostCard) -> String {
        ([card.title] + (card.after?.items ?? []).map { "\($0.name) \($0.grams) g" }).joined(separator: ", ")
    }

    private func isOnHome(_ card: HostCard) -> Bool {
        guard let block = card.block else { return false }
        return meals.store?.snapshot.home.contains {
            $0.number == block.number && $0.face == block.face && $0.parts == block.parts
        } == true
    }

    // MARK: What the host is told

    /// The meals the host sees, newest first; their place in this list is the number it names them by.
    private func recentMeals(now: Date = Date()) -> [Entry] {
        let since = now.addingTimeInterval(-14 * 86400)
        return Array((meals.store?.snapshot.entries ?? []).filter { $0.kind == "meal" && $0.time > since }
            .sorted { $0.time > $1.time }.prefix(30))
    }

    private func prompt(_ shown: [Entry], now: Date = Date()) -> String {
        var lines = [
            "You are \(name), the host of one person's food diary in the app healthr. Use no tools. Answer in "
                + "\(meals.hostReader?.language ?? "English"), in at most three short sentences; the first is the answer. "
                + "Say only what the diary below shows. You cannot change anything yourself. To offer something, end with "
                + "one JSON object and nothing after it, with only the keys you use, such as "
                + #"{"followups":["..."],"card":{...}}. followups are up to three short questions the person may ask next."#,
            "A card is one of these, and the person decides with a button. why is one short sentence.",
            #"{"kind":"correct","meal":1,"foods":[{"name":"...","grams":0}],"why":"..."} replaces the food list of the numbered meal."#,
            #"{"kind":"meal","foods":[...],"time":"13:00","why":"..."} for a meal of today they ate and did not log."#,
            #"{"kind":"suggest","title":"...","foods":[...],"why":"..."} for one thing to eat or to do."#,
            BlockPrompt.text,
            #"When the person asks for a different goal, add "goal":{"kcal":0,"protein":0,"carbs":0,"fat":0}, a full day "#
                + "in kcal and grams whose energy adds up.",
        ]
        lines.append(diary(shown, now: now))
        if let card = talk.card {
            lines.append("Your card that is still open: \(key(card)). If their words change it, send the card as it should be.")
        }
        if !talk.declined.isEmpty { lines.append("They said no to: \(talk.declined.joined(separator: "; ")).") }
        return lines.joined(separator: "\n")
    }

    /// The goal and the numbered meals: what an answer about the person's food needs. Apple Health numbers
    /// are never put into it.
    func diary(_ shown: [Entry]? = nil, now: Date = Date()) -> String {
        let shown = shown ?? recentMeals(now: now)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE d MMM HH:mm"
        var lines = ["Now: \(format.string(from: now))."]
        if let snapshot = meals.store?.snapshot, let goal = snapshot.goal(on: now) {
            let goal = Macros(values: goal.values)
            let left = goal - snapshot.eaten(on: now)
            let missing = snapshot.meals(on: now).uncounted
            lines.append("Goal a day: \(goal.kcal) kcal, \(goal.split). Left today: \(left.kcal) kcal, \(left.split)"
                + (missing == 0 ? "." : ", less what was eaten of \(uncountedNote(missing)) today."))
        }
        lines.append("A meal with foods not counted holds more than its numbers. Never call it, or its day, light or "
            + "short of protein: ask what those foods are first.")
        lines.append("Meals of the last 14 days, newest first:")
        lines += shown.enumerated().map { index, entry in
            let numbers = Macros(values: entry.values)
            let foods = entry.meal?.last?.plate.items.map { "\($0.name) \($0.grams) g" }.joined(separator: ", ") ?? entry.words
            let share = entry.meal?.last?.plate.share ?? 1
            return "\(index + 1). \(format.string(from: entry.time)): \(foods)"
                + (share == 1 ? "" : " (eaten \(Plate.shareText(share)))") + " | \(numbers.kcal) kcal, \(numbers.split)"
                + (entry.meal?.last.map { version in
                    let missing = version.plate.uncounted.map { version.plate.items[$0].name }
                    return missing.isEmpty ? "" : " | \(uncountedNote(missing.count)): \(missing.joined(separator: ", "))"
                } ?? "")
        }
        if shown.isEmpty { lines.append("None.") }
        return lines.joined(separator: "\n")
    }
}
