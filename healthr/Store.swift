import Foundation

struct Area: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var color: String
    var kinds: [String]
}

struct Entry: Codable, Equatable, Identifiable {
    var id: UUID
    var areaID: UUID
    var time: Date
    var kind: String
    var values: [String: Double]
    var words: String
    var photos: [UUID]
    var makerID: UUID
    var earlierVersionID: UUID?
    /// The food list of a meal, oldest first; `values` holds the totals of the last one.
    var meal: [MealVersion]? = nil
}

struct Event: Codable, Equatable, Identifiable {
    var id: UUID
    var entryID: UUID
    var makerID: UUID
    var changeID: UUID
}

struct Block: Codable, Equatable, Identifiable {
    var id: UUID
    var number: String?
    var face: String
    var size: Int
    var parts: [String]
    var homePosition: Int?
    var widget: Bool
}

struct Card: Codable, Equatable, Identifiable {
    var id: UUID
    var question: String?
    var result: String?
    var answer: String?
    var undoChangeID: UUID?
}

struct Goal: Codable, Equatable, Identifiable {
    var id: UUID
    var areaID: UUID
    var values: [String: Double]
    var makerID: UUID
    var from: Date
}

struct Agent: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var fingerprint: String?
    var rights: [String]
    var wakeAddress: String?
    var isHost: Bool
}

struct Snapshot: Codable, Equatable {
    var areas: [Area] = []
    var entries: [Entry] = []
    var events: [Event] = []
    var blocks: [Block] = []
    var cards: [Card] = []
    var goals: [Goal] = []
    var agents: [Agent] = []
    // Optional so that stores saved before it existed still open.
    var foodMemory: FoodMemory?
}

struct Change: Codable, Equatable, Identifiable {
    var id: UUID
    var time: Date
    var before: Snapshot
}

struct LocalStore: Codable {
    private(set) var snapshot = Snapshot()
    private(set) var changes: [Change] = []

    mutating func update(at time: Date = Date(), _ edit: (inout Snapshot) -> Void) {
        let before = snapshot
        var next = before
        edit(&next)
        guard next != before else { return }
        changes.append(Change(id: UUID(), time: time, before: before))
        snapshot = next
    }

    @discardableResult
    mutating func undo(at now: Date = Date()) -> Bool {
        guard let change = changes.last,
              now >= change.time,
              now.timeIntervalSince(change.time) <= 30 * 24 * 60 * 60 else { return false }
        snapshot = change.before
        changes.removeLast()
        return true
    }

    func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func load(from url: URL) throws -> LocalStore {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}
