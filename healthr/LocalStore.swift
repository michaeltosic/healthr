import Foundation

/// The diary as the app saves it. The widgets do not read it, so it is apart from what they compile.
struct LocalStore: Codable {
    private static let undoWindow: TimeInterval = 30 * 24 * 60 * 60
    private(set) var snapshot = Snapshot()
    private(set) var changes: [Change] = []
    /// Nil until the diary is connected to a home store.
    var synced: SyncState?

    init() {}

    init(from decoder: Decoder) throws {
        // Diaries saved before patches kept the whole earlier snapshot in `before`.
        struct Saved: Decodable {
            var id: UUID
            var time: Date
            var before: Snapshot?
            var undo: SnapshotPatch?
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        snapshot = try values.decode(Snapshot.self, forKey: .snapshot)
        synced = try values.decodeIfPresent(SyncState.self, forKey: .synced)
        var after = snapshot
        for saved in try values.decode([Saved].self, forKey: .changes).reversed() {
            guard let undo = saved.undo ?? saved.before.map({ SnapshotPatch(from: after, to: $0) }) else {
                throw DecodingError.dataCorruptedError(forKey: .changes, in: values, debugDescription: "A change cannot be undone.")
            }
            after = undo.apply(to: after)
            changes.append(Change(id: saved.id, time: saved.time, undo: undo))
        }
        changes.reverse()
    }

    /// Every photo the diary shows, or could show again after an undo.
    var photos: Set<UUID> {
        let earlier = changes.flatMap { $0.undo.entries?.put.map(\.value) ?? [] }
        return Set((snapshot.entries + earlier).flatMap(\.photos))
    }

    mutating func update(at time: Date = Date(), _ edit: (inout Snapshot) -> Void) {
        let before = snapshot
        var next = before
        edit(&next)
        guard next != before else { return }
        expire(at: time)
        let undo = SnapshotPatch(from: next, to: before)
        // A field added to Snapshot must be added to SnapshotPatch too, or undo would skip it.
        assert(undo.apply(to: next) == before)
        changes.append(Change(id: UUID(), time: time, undo: undo))
        snapshot = next
        noteRemovals(at: time)
    }

    /// A restore is not a step that undo could take back.
    mutating func replace(snapshot next: Snapshot, synced state: SyncState) {
        snapshot = next
        synced = state
    }

    private mutating func noteRemovals(at time: Date) {
        guard var state = synced else { return }
        let present = snapshot.recordKeys
        for key in state.sent.keys where !present.contains(key) && state.removed[key] == nil { state.removed[key] = time }
        state.removed = state.removed.filter { !present.contains($0.key) }
        synced = state
    }

    /// Drops the steps that are too old to be undone.
    mutating func expire(at now: Date) {
        changes.removeFirst(changes.prefix { now.timeIntervalSince($0.time) > Self.undoWindow }.count)
    }

    @discardableResult
    mutating func undo(at now: Date = Date()) -> Bool {
        guard let change = changes.last,
              now >= change.time,
              now.timeIntervalSince(change.time) <= Self.undoWindow else { return false }
        snapshot = change.undo.apply(to: snapshot)
        changes.removeLast()
        noteRemovals(at: now)
        return true
    }

    func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func load(from url: URL) throws -> LocalStore {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}

extension LocalStore {
    /// Counts from today on; every earlier record stays, so earlier days keep their goal.
    @discardableResult
    mutating func setGoal(_ split: Macros, area: UUID, maker: UUID, now: Date = Date(), calendar: Calendar = .current) -> UUID {
        // Noon, so that a change of time zone does not move the goal to another day.
        let from = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        let goal = Goal(id: UUID(), areaID: area, values: split.values, makerID: maker, from: from)
        update(at: now) { $0.goals.append(goal) }
        return goal.id
    }

    /// Undoes one goal without touching what was logged since.
    mutating func removeGoal(_ id: UUID) {
        update { $0.goals.removeAll { $0.id == id } }
    }
}

extension LocalStore {
    /// A goal set on a number card counts from today, like the goal in words. `gain` is for weight.
    mutating func setTarget(_ metric: Metric, _ value: Double, gain: Bool = false, area: UUID, maker: UUID,
                            now: Date = Date(), calendar: Calendar = .current) {
        let from = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now) ?? now
        var values = [metric.rawValue: value]
        if gain { values["gain"] = 1 }
        update(at: now) {
            // One goal a day for a number: a stepper pressed ten times leaves one record.
            $0.goals.removeAll { $0.values[metric.rawValue] != nil && $0.values["kcal"] == nil && calendar.isDate($0.from, inSameDayAs: from) }
            $0.goals.append(Goal(id: UUID(), areaID: area, values: values, makerID: maker, from: from))
        }
    }
}

extension LocalStore {
    /// Does nothing when the id is already there, so a draft that was logged but not yet removed
    /// cannot count twice.
    mutating func log(_ plate: Plate, id: UUID = UUID(), areaID: UUID, makerID: UUID, time: Date,
                      words: String = "", photos: [UUID] = [], at now: Date = Date()) {
        update(at: now) { snapshot in
            guard !snapshot.entries.contains(where: { $0.id == id }) else { return }
            if !snapshot.areas.contains(where: { $0.id == areaID }) {
                snapshot.areas.append(Area(id: areaID, name: "Food", color: "pink", kinds: ["meal"]))
            }
            snapshot.entries.append(Entry(id: id, areaID: areaID, time: time, kind: "meal", values: plate.values,
                                          words: words, photos: photos, makerID: makerID, earlierVersionID: nil,
                                          meal: [MealVersion(plate: plate, time: now, makerID: makerID)]))
            snapshot.remember(plate)
        }
    }

    /// The earlier plate stays beside the new one.
    mutating func change(_ id: UUID, to plate: Plate, makerID: UUID, by: String? = nil, photos: [UUID]? = nil,
                         at now: Date = Date()) {
        update(at: now) { snapshot in
            guard let index = snapshot.entries.firstIndex(where: { $0.id == id }),
                  snapshot.entries[index].meal?.last?.plate != plate else { return }
            snapshot.entries[index].meal?.append(MealVersion(plate: plate, time: now, makerID: makerID, by: by))
            snapshot.entries[index].values = plate.values
            if let photos { snapshot.entries[index].photos = photos }
            snapshot.remember(plate)
        }
    }

    mutating func undoMealChange(_ id: UUID) {
        update { snapshot in
            guard let index = snapshot.entries.firstIndex(where: { $0.id == id }),
                  let versions = snapshot.entries[index].meal, versions.count > 1 else { return }
            snapshot.entries[index].meal?.removeLast()
            snapshot.entries[index].values = versions[versions.count - 2].plate.values
        }
    }

    mutating func remove(entry id: UUID) {
        update { $0.entries.removeAll { $0.id == id } }
    }
}
