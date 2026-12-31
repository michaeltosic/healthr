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
    /// An agent's comment on the meal, and the name of its key.
    var words: String? = nil
    var time: Date? = nil
    var by: String? = nil
}

struct Block: Codable, Equatable, Identifiable {
    var id: UUID
    var number: String?
    var face: String
    var size: Int
    var parts: [String]
    var homePosition: Int?
    var widget: Bool
    /// The name of the agent that offered it.
    var by: String? = nil
    /// The face its widget shows when not Home's, and whether the widget carries a button that opens Grab.
    var widgetFace: String? = nil
    var grab: Bool? = nil
}

struct Card: Codable, Equatable, Identifiable {
    var id: UUID
    var question: String?
    var result: String?
    var answer: String?
    var undoChangeID: UUID?
    /// The rest is set on a card an agent put up; `by` is the name of its key.
    var makerID: UUID? = nil
    var by: String? = nil
    var time: Date? = nil
    var choices: [String]? = nil
    var entryID: UUID? = nil
    var block: BlockShape? = nil
    /// The meal it is about and what a Yes would change, in the store's words.
    var detail: String? = nil
    /// That change as the store compares it, sent back untouched with the answer.
    var change: String? = nil
    /// "goal", "advice" or "insight" on a card for that place, of which each agent has at most one.
    var slot: String? = nil
    /// The goal an agent proposes. It counts once the person presses Set goal.
    var goal: [String: Double]? = nil
    /// The meal that advice is for.
    var mealTime: Date? = nil
}

struct Goal: Codable, Equatable, Identifiable {
    var id: UUID
    var areaID: UUID
    var values: [String: Double]
    var makerID: UUID
    var from: Date
    /// The name of the agent's key, when the person confirmed an agent's proposal.
    var by: String? = nil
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
    /// True once Home's blocks were changed; until then Home shows the first set.
    var homeSet: Bool?
}

/// What turns a list after a change back into the list before it.
struct ListPatch<Element: Codable & Equatable & Identifiable>: Codable, Equatable where Element.ID == UUID {
    struct Item: Codable, Equatable {
        var at: Int
        var value: Element
    }
    var drop: [UUID]
    var put: [Item]

    init?(from new: [Element], to old: [Element]) {
        guard new != old else { return nil }
        let now = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let kept = Set(old.map(\.id))
        drop = new.map(\.id).filter { !kept.contains($0) }
        put = old.enumerated().filter { now[$0.element.id] != $0.element }.map { Item(at: $0.offset, value: $0.element) }
        // Items that only changed places are not covered above, so then the whole list is replaced.
        if apply(to: new) != old {
            drop = new.map(\.id)
            put = old.enumerated().map { Item(at: $0.offset, value: $0.element) }
        }
    }

    func apply(to list: [Element]) -> [Element] {
        let gone = Set(drop + put.map(\.value.id))
        var result = list.filter { !gone.contains($0.id) }
        for item in put { result.insert(item.value, at: min(item.at, result.count)) }
        return result
    }
}

/// Only the parts of a snapshot that one change touched, as they were before it.
struct SnapshotPatch: Codable, Equatable {
    struct Memory: Codable, Equatable { var value: FoodMemory? }
    var areas: ListPatch<Area>?
    var entries: ListPatch<Entry>?
    var events: ListPatch<Event>?
    var blocks: ListPatch<Block>?
    var cards: ListPatch<Card>?
    var goals: ListPatch<Goal>?
    var agents: ListPatch<Agent>?
    var foodMemory: Memory?
    struct Flag: Codable, Equatable { var value: Bool? }
    var homeSet: Flag?

    init(from new: Snapshot, to old: Snapshot) {
        areas = ListPatch(from: new.areas, to: old.areas)
        entries = ListPatch(from: new.entries, to: old.entries)
        events = ListPatch(from: new.events, to: old.events)
        blocks = ListPatch(from: new.blocks, to: old.blocks)
        cards = ListPatch(from: new.cards, to: old.cards)
        goals = ListPatch(from: new.goals, to: old.goals)
        agents = ListPatch(from: new.agents, to: old.agents)
        foodMemory = new.foodMemory == old.foodMemory ? nil : Memory(value: old.foodMemory)
        homeSet = new.homeSet == old.homeSet ? nil : Flag(value: old.homeSet)
    }

    func apply(to snapshot: Snapshot) -> Snapshot {
        var result = snapshot
        if let areas { result.areas = areas.apply(to: result.areas) }
        if let entries { result.entries = entries.apply(to: result.entries) }
        if let events { result.events = events.apply(to: result.events) }
        if let blocks { result.blocks = blocks.apply(to: result.blocks) }
        if let cards { result.cards = cards.apply(to: result.cards) }
        if let goals { result.goals = goals.apply(to: result.goals) }
        if let agents { result.agents = agents.apply(to: result.agents) }
        if let foodMemory { result.foodMemory = foodMemory.value }
        if let homeSet { result.homeSet = homeSet.value }
        return result
    }
}

struct Change: Codable, Equatable, Identifiable {
    var id: UUID
    var time: Date
    var undo: SnapshotPatch
}
