import CryptoKit
import Foundation

/// What the home store may hold of a diary. It is saved inside the diary, so that an empty or restored
/// diary file never asks the store to remove anything. Connecting reads the store again, since it can lose records.
struct SyncState: Codable, Equatable {
    /// The store that `sent` speaks of.
    var store: String?
    /// The diary has taken in the store's records since this phone last connected.
    var read = false
    /// "kind/id" of each record the store may have, with a hash of what it confirmed. Empty until it confirms, and again after connecting.
    var sent: [String: String] = [:]
    /// When a sent record left the diary, so that its 30 days start then and not when it is sent.
    var removed: [String: Date] = [:]
    // Optional so that diaries saved before agents still open.
    /// The version of each record this phone last saw, which its writes name.
    var versions: [String: Int]?
    /// The store's newest change this phone has taken in.
    var mark: Int?
    /// Hashes of records that only had foods counted, which must not pass for the person's correction.
    var counted: [String: String]?
}

struct StoreLink: Codable, Equatable {
    var address: URL
    var key: String
    var store: String
}

enum StoreError: LocalizedError, Equatable {
    case link, code, key, unreachable
    case refused(Int)

    var errorDescription: String? {
        switch self {
        case .link: return "This link does not connect to a store. Ask your store for a new one."
        case .code: return "This link was used or has expired. Ask your store for a new one."
        case .key: return "Your store no longer accepts this phone. Connect again with a new link."
        case .unreachable: return "Your store cannot be reached. Changes wait and are sent later."
        case .refused(let status): return "Your store could not do this (error \(status))."
        }
    }
}

/// `healthr://connect?url=…&code=…`, printed by the store.
struct PairLink: Equatable {
    var address: URL
    var code: String

    init(_ url: URL) throws {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let value = { (name: String) in parts?.queryItems?.first { $0.name == name }?.value }
        // The same rule as for Hermes: the key only travels over HTTPS or a private link.
        guard url.scheme == "healthr", url.host == "connect", let code = value("code"), !code.isEmpty,
              let text = value("url"), let address = try? hermesURL(text) else { throw StoreError.link }
        self.address = address
        self.code = code
    }
}

struct StoreRecord {
    var kind: String
    var id: String
    /// Nil removes it.
    var json: Data?
    var removed: Date?
    var version = 0
    var base: Int?
    var counted = false

    var key: String { kind + "/" + id }
    var hash: String? { json.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } }
}

/// Records with no id of their own: what the person's words mean, and Home's blocks in their order.
private let memoryKey = "memory/food"
private let homeKey = "memory/home"
private struct HomeOrder: Codable { var order: [UUID] }

extension Snapshot {
    /// Agents are left out: the store, not the phone, decides who they are and what they may do.
    func records() throws -> [StoreRecord] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func list<Item: Encodable & Identifiable>(_ kind: String, _ items: [Item]) throws -> [StoreRecord] where Item.ID == UUID {
            try items.map { StoreRecord(kind: kind, id: $0.id.uuidString, json: try encoder.encode($0)) }
        }
        var result = try list("areas", areas)
        result += try list("entries", entries)
        result += try list("events", events)
        result += try list("blocks", blocks)
        result += try list("cards", cards)
        result += try list("goals", goals)
        if let foodMemory { result.append(StoreRecord(kind: "memory", id: "food", json: try encoder.encode(foodMemory))) }
        if homeSet == true {
            result.append(StoreRecord(kind: "memory", id: "home", json: try encoder.encode(HomeOrder(order: blocks.map(\.id)))))
        }
        return result
    }

    var recordKeys: Set<String> {
        func keys<Item: Identifiable>(_ kind: String, _ items: [Item]) -> [String] where Item.ID == UUID {
            items.map { kind + "/" + $0.id.uuidString }
        }
        return Set(keys("areas", areas) + keys("entries", entries) + keys("events", events) + keys("blocks", blocks)
                   + keys("cards", cards) + keys("goals", goals) + (foodMemory == nil ? [] : [memoryKey])
                   + (homeSet == true ? [homeKey] : []))
    }

    /// The store's version of one record, or with no `json` its removal.
    mutating func apply(_ record: StoreRecord) throws {
        func put<Item: Decodable & Identifiable>(_ list: inout [Item]) throws where Item.ID == UUID {
            guard let json = record.json else { return list.removeAll { $0.id.uuidString == record.id.uppercased() } }
            let item = try JSONDecoder().decode(Item.self, from: json)
            if let index = list.firstIndex(where: { $0.id == item.id }) { list[index] = item } else { list.append(item) }
        }
        switch record.kind {
        case "areas": try put(&areas)
        case "entries": try put(&entries)
        case "events": try put(&events)
        case "blocks": try put(&blocks)
        case "cards": try put(&cards)
        case "goals": try put(&goals)
        default: break
        }
    }

    /// The oldest card an agent put up that still waits. Home shows one at a time.
    var agentCard: Card? {
        cards.filter { $0.by != nil && $0.answer == nil && $0.slot != "advice" && $0.slot != "insight" }
            .min { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
    }

    /// The newest advice for a meal still ahead. It is over 90 minutes after that meal's usual time, as a
    /// reminder is, or once a meal is logged after it was written.
    func advice(at now: Date) -> Card? {
        cards.filter { card in
            guard card.slot == "advice", let written = card.time, let meal = card.mealTime,
                  now < meal.addingTimeInterval(90 * 60) else { return false }
            return !entries.contains { $0.kind == "meal" && ($0.meal?.first?.time ?? $0.time) > written }
        }.max { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
    }

    /// The newest sentence an agent wrote about the person's days.
    var agentInsight: Card? {
        cards.filter { $0.slot == "insight" }.max { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
    }

    mutating func answer(card id: UUID, _ answer: String) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].answer = answer
        if answer == "Add", let offer = cards[index].block {
            let maker = cards[index].by
            editHome { $0.append(Block(id: UUID(), number: offer.number, face: offer.face, size: offer.size,
                                       parts: [], homePosition: nil, widget: false, by: maker)) }
        }
    }

    func comments(on entry: UUID) -> [Event] {
        events.filter { $0.entryID == entry && $0.words != nil }
            .sorted { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
    }
}

extension LocalStore {
    /// An answer to an agent's card, and the goal it proposed where the answer sets it, as one step for undo.
    mutating func answer(card id: UUID, _ answer: String, area: UUID, maker: UUID, now: Date = Date(),
                         calendar: Calendar = .current) {
        update(at: now) { snapshot in
            snapshot.answer(card: id, answer)
            guard answer == "Set goal", let card = snapshot.cards.first(where: { $0.id == id }),
                  let values = card.goal else { return }
            // Noon, as for a goal the person sets.
            let from = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
            snapshot.goals.append(Goal(id: UUID(), areaID: area, values: values, makerID: maker, from: from, by: card.by))
        }
    }

    /// The records the store does not have as they are now, oldest first, then the removals.
    func waiting() throws -> [StoreRecord] {
        let state = synced ?? SyncState()
        let records = try snapshot.records()
        let present = Set(records.map(\.key))
        let gone = state.sent.keys.filter { !present.contains($0) }.sorted().map { key -> StoreRecord in
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            return StoreRecord(kind: parts[0], id: parts[1], json: nil, removed: state.removed[key])
        }
        return (records.filter { state.sent[$0.key] != $0.hash } + gone).map { record in
            var record = record
            record.base = state.versions?[record.key]
            record.counted = record.json != nil && state.counted?[record.key] == record.hash
            return record
        }
    }

    /// Before these go out: the store may keep them though its answer is lost, so a later removal or
    /// undo must still reach it.
    mutating func sending(_ records: [StoreRecord]) {
        var state = synced ?? SyncState()
        for record in records { state.sent[record.key] = "" }
        synced = state
    }

    /// The store confirmed these.
    mutating func sent(_ records: [StoreRecord], versions: [String: Int] = [:]) {
        var state = synced ?? SyncState()
        for record in records {
            state.sent[record.key] = record.hash
            if record.json == nil { state.removed[record.key] = nil }
            if let version = versions[record.key] { state.versions = (state.versions ?? [:]).merging([record.key: version]) { $1 } }
        }
        synced = state
    }

    /// Takes in what the store says changed, and returns the records it took. A record this phone changed
    /// and has not sent stays, and goes out with the version it last saw, so that the store decides.
    /// `forced` is the store's refusal of exactly that. It is not a step that undo takes back.
    @discardableResult
    mutating func take(_ records: [StoreRecord], forced: Bool = false) throws -> [StoreRecord] {
        var state = synced ?? SyncState()
        var versions = state.versions ?? [:]
        var next = snapshot
        let own = Dictionary(try snapshot.records().map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        // Before a phone changes Home, the store is sent none of its blocks. Once one has, the store's are all of them.
        if next.homeSet != true, records.contains(where: { $0.kind == "blocks" }), !records.contains(where: { $0.key == homeKey }) {
            next.editHome { _ in }
            next.blocks = next.home
            next.homeSet = true
        }
        var taken: [StoreRecord] = []
        var order: [UUID]?
        // What the store holds of the food memory, when the diary's is more than that.
        var memory: String??
        for record in records where record.kind != "health" {
            let key = record.key
            if !forced, let seen = versions[key], seen > 0, record.version <= seen { continue }
            if key == memoryKey {
                // One record holds everything learned about food, so the two are merged food by food.
                guard let json = record.json else { continue }
                let theirs = try JSONDecoder().decode(FoodMemory.self, from: json)
                var merged = next.foodMemory ?? theirs
                // Merging keeps this phone's amounts, so with nothing of its own to send it takes the store's,
                // or two phones would overwrite each other for good.
                if let mine = own[key], state.sent[key] == mine.hash { merged = theirs } else { merged.add(theirs) }
                next.foodMemory = merged
                var alone = Snapshot()
                alone.foodMemory = theirs
                memory = .some(try alone.records().first?.hash)
            } else {
                let changedHere = own[key].map { state.sent[key] != $0.hash } ?? (state.sent[key] != nil)
                if changedHere && !forced { continue }
                if key == homeKey {
                    order = try record.json.map { try JSONDecoder().decode(HomeOrder.self, from: $0).order }
                    next.homeSet = true
                } else {
                    try next.apply(record)
                }
            }
            versions[key] = record.version
            taken.append(record)
        }
        // The store lists records in the order they first arrived, not the order the person gave the blocks.
        if let order {
            let place = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            next.blocks.sort { place[$0.id, default: order.count] < place[$1.id, default: order.count] }
        }
        // Marked as sent in this phone's own encoding, so that nothing goes straight back.
        let now = Dictionary(try next.records().map { ($0.key, $0.hash) }, uniquingKeysWith: { first, _ in first })
        for record in taken {
            state.sent[record.key] = now[record.key] ?? nil
            state.removed[record.key] = nil
        }
        if let memory { state.sent[memoryKey] = memory }
        state.versions = versions
        replace(snapshot: next, synced: state)
        return taken
    }

    /// Merges the whole of a store into this diary, after connecting.
    @discardableResult
    mutating func restore(_ records: [StoreRecord], from store: String) throws -> [StoreRecord] {
        var state = synced ?? SyncState()
        // What was sent to another store says nothing about this one.
        if state.store != store { state = SyncState() }
        // The store may hold an older food memory than this phone sent, so the two are merged.
        state.sent[memoryKey] = nil
        synced = state
        let taken = try take(records)
        state = synced ?? state
        let have = Set(records.map(\.key)), new = Set(taken.map(\.key))
        // The store may have lost records or hold older ones, so only what it returned stays marked,
        // and what this phone already had is sent again.
        state.sent = state.sent.filter { have.contains($0.key) }
        for key in state.sent.keys where !new.contains(key) { state.sent[key] = "" }
        // A record this phone saw a newer version of and no longer holds was removed here: a store put back from
        // before that has it again, so the removal goes out again. Health days are never in the diary.
        let present = snapshot.recordKeys
        for record in records where record.json != nil && record.kind != "health"
            && !new.contains(record.key) && !present.contains(record.key) {
            state.sent[record.key] = ""
        }
        state.removed = state.removed.filter { have.contains($0.key) }
        state.store = store
        state.read = true
        synced = state
        return taken
    }

    /// Fills in the numbers of foods an agent only named, from this phone's table.
    mutating func count(_ taken: [StoreRecord], item: (Food) -> MealItem, by person: UUID) throws {
        var next = snapshot
        var filled: Set<String> = []
        for record in taken where record.kind == "entries" {
            guard let index = next.entries.firstIndex(where: { $0.id.uuidString == record.id.uppercased() }),
                  var meal = next.entries[index].meal, var version = meal.last, version.makerID != person else { continue }
            var found = false
            for row in version.plate.items.indices where version.plate.items[row].food == nil {
                let named = version.plate.items[row]
                guard let food = item(Food(name: named.name, grams: named.grams)).food else { continue }
                version.plate.items[row].food = food
                found = true
            }
            guard found else { continue }
            meal[meal.count - 1] = version
            next.entries[index].meal = meal
            next.entries[index].values = version.plate.values
            filled.insert(record.key)
        }
        guard !filled.isEmpty else { return }
        var state = synced ?? SyncState()
        var counted = state.counted ?? [:]
        for record in try next.records() where filled.contains(record.key) { counted[record.key] = record.hash }
        state.counted = counted
        replace(snapshot: next, synced: state)
    }
}

/// The agents the store lets in, and what they did in the last 30 days.
struct Agents: Decodable, Equatable {
    struct Agent: Decodable, Equatable, Identifiable {
        var id: Int
        var name: String
        /// Off refuses every action and keeps the key.
        var on: Bool
        var rights: [String]
        var wakes: Bool
    }
    struct Deed: Decodable, Equatable, Identifiable {
        var change: Int
        var agent: String
        var what: String
        var at: Double
        var undoable: Bool
        var undone: Bool
        var id: Int { change }
    }
    var agents: [Agent] = []
    var did: [Deed] = []
}

struct NewAgent: Decodable, Equatable {
    var key: String
    var wake_secret: String?

    /// All an agent needs to come in, as one text to hand it.
    func instructions(for store: URL) -> String {
        let text = ["healthr home store: \(store.absoluteString)",
                    "Send this header with every request: Authorization: Bearer \(key)",
                    "Read first: GET \(store.appending(path: "v1/agent/guide").absoluteString)",
                    "Over MCP (streamable HTTP): \(store.appending(path: "mcp").absoluteString), resource healthr://guide"]
            + (wake_secret.map { ["Wake secret: \($0)"] } ?? [])
        return text.joined(separator: "\n")
    }
}

/// The store's HTTP interface.
struct StoreClient {
    var send: HermesSend = hermesNetwork

    func pair(_ link: PairLink, name: String) async throws -> StoreLink {
        struct Answer: Decodable { var key: String; var store: String }
        let data = try await request(link.address, "v1/pair", key: nil,
                                     body: JSONSerialization.data(withJSONObject: ["code": link.code, "name": name]))
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        return StoreLink(address: link.address, key: answer.key, store: answer.store)
    }

    /// Everything, or with `since` what changed after that mark. A removal has no `json`.
    func records(_ link: StoreLink, since: Int = -1) async throws -> (mark: Int, records: [StoreRecord]) {
        let data = try await request(link.address, "v1/records", key: link.key, query: [URLQueryItem(name: "since", value: String(since))])
        guard let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = answer["records"] as? [[String: Any]] else { throw StoreError.refused(200) }
        let removed = answer["removed"] as? [[String: Any]] ?? []
        let records = try list.map { try record($0, removed: false) } + removed.map { try record($0, removed: true) }
        return (answer["mark"] as? Int ?? 0, records)
    }

    /// The versions the store gave, and its own copy of each record it did not let this phone replace.
    @discardableResult
    func write(_ records: [StoreRecord], to link: StoreLink) async throws -> (versions: [String: Int], kept: [StoreRecord]) {
        let list = try records.map { record -> [String: Any] in
            var item: [String: Any] = ["kind": record.kind, "id": record.id,
                                       "data": try record.json.map { try JSONSerialization.jsonObject(with: $0) } ?? NSNull()]
            if let removed = record.removed { item["removed"] = removed.timeIntervalSince1970 }
            if let base = record.base { item["base"] = base }
            if record.counted { item["counted"] = true }
            return item
        }
        let data = try await request(link.address, "v1/records", key: link.key,
                                     body: JSONSerialization.data(withJSONObject: ["records": list]))
        guard let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw StoreError.refused(200) }
        let kept = try (answer["kept"] as? [[String: Any]] ?? []).map { try record($0, removed: !($0["data"] is [String: Any])) }
        return (answer["versions"] as? [String: Int] ?? [:], kept)
    }

    private func record(_ item: [String: Any], removed: Bool) throws -> StoreRecord {
        guard let kind = item["kind"] as? String, let id = item["id"] as? String else { throw StoreError.refused(200) }
        var json: Data?
        if !removed {
            guard let object = item["data"] as? [String: Any] else { throw StoreError.refused(200) }
            json = try JSONSerialization.data(withJSONObject: object)
        }
        return StoreRecord(kind: kind, id: id, json: json, version: item["version"] as? Int ?? 0)
    }

    func agents(_ link: StoreLink) async throws -> Agents {
        try JSONDecoder().decode(Agents.self, from: await request(link.address, "v1/agents", key: link.key))
    }

    /// The key and wake secret, which the store shows only here.
    func addAgent(name: String, wake: String, to link: StoreLink) async throws -> NewAgent {
        let body = try JSONSerialization.data(withJSONObject: ["name": name, "wake": wake.isEmpty ? NSNull() : wake as Any])
        return try JSONDecoder().decode(NewAgent.self, from: await request(link.address, "v1/agents", key: link.key, body: body))
    }

    /// One right, or `connected` for the agent as a whole.
    func set(_ right: String, on: Bool, agent: Int, at link: StoreLink) async throws {
        _ = try await request(link.address, "v1/agents/\(agent)", key: link.key,
                              body: JSONSerialization.data(withJSONObject: ["right": right, "on": on] as [String: Any]))
    }

    func undo(change: Int, at link: StoreLink) async throws {
        _ = try await request(link.address, "v1/changes/\(change)/undo", key: link.key, method: "POST")
    }

    private func request(_ address: URL, _ path: String, key: String?, body: Data? = nil, query: [URLQueryItem] = [],
                         method: String? = nil) async throws -> Data {
        let url = address.appending(path: path)
        var request = URLRequest(url: query.isEmpty ? url : url.appending(queryItems: query))
        request.timeoutInterval = 30
        // Days begin and end for agents where the person is.
        request.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Time-Zone")
        if let method { request.httpMethod = method }
        if let key { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let answer: (Data, URLResponse)
        do { answer = try await send(request) } catch is URLError { throw StoreError.unreachable }
        let status = (answer.1 as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw StoreError.key }
        if status == 403 && key == nil { throw StoreError.code }
        guard status == 200 else { throw StoreError.refused(status) }
        return answer.0
    }
}

/// The health numbers the person allowed, one record a day.
struct StoreDays: HomeStore {
    var client = StoreClient()
    var link: StoreLink

    func countsFood(from day: String) async throws {
        try await client.write([record("counts-from", ["day": day])], to: link)
    }

    func put(_ days: [DayUpload]) async throws {
        try await client.write(days.map { try record($0.day, $0.values.isEmpty && $0.workouts == nil ? nil : $0) }, to: link)
    }

    private func record(_ id: String, _ value: (some Encodable)?) throws -> StoreRecord {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return StoreRecord(kind: "health", id: id, json: try value.map { try encoder.encode($0) })
    }
}
