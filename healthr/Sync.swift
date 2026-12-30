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

    /// Adds what the store has and this diary lacks. What the diary has stays as it is, and what
    /// it sent and then removed stays removed.
    mutating func restore(_ records: [StoreRecord], removedHere: Set<String>) throws {
        let have = recordKeys.union(removedHere)
        let decoder = JSONDecoder()
        var order: [UUID]?
        for record in records {
            guard let json = record.json else { continue }
            // One record holds everything learned about food, so the two are merged food by food.
            if record.key == memoryKey, var own = foodMemory {
                own.add(try decoder.decode(FoodMemory.self, from: json))
                foodMemory = own
            }
            if have.contains(record.key) { continue }
            switch record.kind {
            case "areas": areas.append(try decoder.decode(Area.self, from: json))
            case "entries": entries.append(try decoder.decode(Entry.self, from: json))
            case "events": events.append(try decoder.decode(Event.self, from: json))
            case "blocks": blocks.append(try decoder.decode(Block.self, from: json))
            case "cards": cards.append(try decoder.decode(Card.self, from: json))
            case "goals": goals.append(try decoder.decode(Goal.self, from: json))
            case "memory" where record.id == "home": order = try decoder.decode(HomeOrder.self, from: json).order
            case "memory": foodMemory = try decoder.decode(FoodMemory.self, from: json)
            default: continue
            }
        }
        // The store lists records in the order they first arrived, not the order the person gave the blocks.
        if let order {
            homeSet = true
            let place = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            blocks.sort { place[$0.id, default: order.count] < place[$1.id, default: order.count] }
        }
    }
}

extension LocalStore {
    /// The records the store does not have as they are now, oldest first, then the removals.
    func waiting() throws -> [StoreRecord] {
        let state = synced ?? SyncState()
        let records = try snapshot.records()
        let present = Set(records.map(\.key))
        let gone = state.sent.keys.filter { !present.contains($0) }.sorted().map { key -> StoreRecord in
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            return StoreRecord(kind: parts[0], id: parts[1], json: nil, removed: state.removed[key])
        }
        return records.filter { state.sent[$0.key] != $0.hash } + gone
    }

    /// Before these go out: the store may keep them though its answer is lost, so a later removal or
    /// undo must still reach it.
    mutating func sending(_ records: [StoreRecord]) {
        var state = synced ?? SyncState()
        for record in records { state.sent[record.key] = "" }
        synced = state
    }

    /// The store confirmed these.
    mutating func sent(_ records: [StoreRecord]) {
        var state = synced ?? SyncState()
        for record in records {
            state.sent[record.key] = record.hash
            if record.json == nil { state.removed[record.key] = nil }
        }
        synced = state
    }

    /// Merges a store's records into this diary. It is not a step that undo takes back.
    mutating func restore(_ records: [StoreRecord], from store: String) throws {
        var state = synced ?? SyncState()
        // What was sent to another store says nothing about this one.
        if state.store != store { state = SyncState() }
        let had = snapshot.recordKeys
        var next = snapshot
        try next.restore(records, removedHere: Set(state.sent.keys))
        let have = Set(records.map(\.key))
        // The store may have lost records or hold older ones, so only what it returned stays marked,
        // and what this phone already had is sent again.
        state.sent = state.sent.filter { have.contains($0.key) }.mapValues { _ in "" }
        state.removed = state.removed.filter { have.contains($0.key) }
        // Marked as sent in this phone's own encoding, so that nothing goes straight back.
        for record in try next.records() where have.contains(record.key) && !had.contains(record.key) {
            state.sent[record.key] = record.hash
        }
        state.store = store
        state.read = true
        replace(snapshot: next, synced: state)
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

    func records(_ link: StoreLink) async throws -> [StoreRecord] {
        let data = try await request(link.address, "v1/records", key: link.key, body: nil)
        guard let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = answer["records"] as? [[String: Any]] else { throw StoreError.refused(200) }
        return try list.map {
            guard let kind = $0["kind"] as? String, let id = $0["id"] as? String, let object = $0["data"] as? [String: Any]
            else { throw StoreError.refused(200) }
            return StoreRecord(kind: kind, id: id, json: try JSONSerialization.data(withJSONObject: object))
        }
    }

    func write(_ records: [StoreRecord], to link: StoreLink) async throws {
        let list = try records.map { record -> [String: Any] in
            var item: [String: Any] = ["kind": record.kind, "id": record.id,
                                       "data": try record.json.map { try JSONSerialization.jsonObject(with: $0) } ?? NSNull()]
            if let removed = record.removed { item["removed"] = removed.timeIntervalSince1970 }
            return item
        }
        _ = try await request(link.address, "v1/records", key: link.key,
                              body: JSONSerialization.data(withJSONObject: ["records": list]))
    }

    private func request(_ address: URL, _ path: String, key: String?, body: Data?) async throws -> Data {
        var request = URLRequest(url: address.appending(path: path))
        request.timeoutInterval = 30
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
