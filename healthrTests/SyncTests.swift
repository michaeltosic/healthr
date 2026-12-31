import XCTest
@testable import healthr

/// Intents are those of the task "build the home store": an offline day arrives without loss or doubles, a new
/// phone gets the same diary, one link connects it, and demo data never leaves. Meals are invented.
@MainActor
final class SyncTests: XCTestCase {
    private let area = UUID(), me = UUID()
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)
    private let link = StoreLink(address: URL(string: "made-up://store")!, key: "made-up", store: "first")

    /// Keeps what the app writes, as the store does: the latest data of each record, in order of arrival.
    private actor Shelf {
        enum State { case up, down, losesAnswers }
        var state = State.up
        private(set) var records: [(kind: String, id: String, data: Any?)] = []
        private(set) var written: [[String: Any]] = []

        func set(_ next: State) { state = next }
        /// As after an older backup was put back.
        func lose(_ key: String) { records.removeAll { $0.kind + "/" + $0.id == key } }
        /// The usual amounts in the store's one record of what was learned about food.
        func amounts() -> [Double] {
            let memory = records.first { $0.id == "food" }?.data as? [String: Any]
            return ((memory?["portions"] as? [String: [Double]]) ?? [:]).values.flatMap { $0 }.sorted()
        }
        var held: [String] { records.filter { $0.data != nil }.map { $0.kind + "/" + $0.id } }

        func send(_ request: URLRequest) throws -> (Data, URLResponse) {
            if state == .down { throw URLError(.cannotConnectToHost) }
            var answer: [String: Any] = [:]
            if let body = request.httpBody {
                let items = try XCTUnwrap((JSONSerialization.jsonObject(with: body) as? [String: Any])?["records"] as? [[String: Any]])
                for item in items {
                    written.append(item)
                    let kind = item["kind"] as! String, id = item["id"] as! String
                    let data = item["data"] is NSNull ? nil : item["data"]
                    if let index = records.firstIndex(where: { $0.kind == kind && $0.id == id }) { records[index].data = data }
                    else { records.append((kind, id, data)) }
                }
            } else {
                answer["records"] = records.filter { $0.data != nil }.map { ["kind": $0.kind, "id": $0.id, "data": $0.data!] }
            }
            if state == .losesAnswers { throw URLError(.networkConnectionLost) }
            return (try JSONSerialization.data(withJSONObject: answer),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        return url
    }

    private func phone(_ shelf: Shelf, at support: URL, connected: Bool = true) -> Meals {
        let link = link
        return Meals(support: support, saved: { nil }, savedStore: { connected ? link : nil },
                     client: StoreClient(send: { try await shelf.send($0) }))
    }

    private func plate(_ name: String, _ grams: Int) throws -> Plate {
        Plate(items: [try FoodTable.bundled().item(Food(name: name, grams: grams), memory: FoodMemory(), known: [])])
    }

    private func log(_ meals: Meals, _ name: String, _ grams: Int, after hours: Double = 0) throws -> UUID {
        let id = UUID(), plate = try plate(name, grams), time = noon.addingTimeInterval(hours * 3600)
        XCTAssertTrue(meals.save { $0.log(plate, id: id, areaID: area, makerID: me, time: time) })
        return id
    }

    private func expected(_ meals: Meals) throws -> [String] {
        try XCTUnwrap(meals.store).snapshot.records().map(\.key).sorted()
    }

    func testAnOfflineDayArrivesOnceAndWhole() async throws {
        let shelf = Shelf(), meals = phone(shelf, at: folder())
        await shelf.set(.down)
        let porridge = try log(meals, "oats", 60)
        let toRemove = try log(meals, "banana", 115, after: 1)
        let bigger = try plate("oats", 80)
        meals.save { $0.change(porridge, to: bigger, makerID: me) }
        meals.save { $0.remove(entry: toRemove) }
        _ = meals.setGoal(Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55))
        await meals.sync()
        XCTAssertNotNil(meals.storeProblem)

        // The store keeps the first send, but its answer never arrives.
        await shelf.set(.losesAnswers)
        await meals.sync()
        await shelf.set(.up)
        await meals.sync()
        XCTAssertNil(meals.storeProblem)
        let held = await shelf.held
        XCTAssertEqual(held.sorted(), try expected(meals))
        XCTAssertEqual(try meals.store?.waiting().count, 0)
        XCTAssertFalse(held.contains("entries/" + toRemove.uuidString))
        let sends = await shelf.written.count
        await meals.sync()
        let after = await shelf.written.count
        XCTAssertEqual(after, sends)

        // A pass that had nothing to send reached no one, so it says nothing new.
        let copied = meals.lastCopied
        await shelf.set(.down)
        await meals.sync()
        XCTAssertEqual(meals.lastCopied, copied)
    }

    func testARemovalOrUndoReachesTheStoreThatKeptAWriteButLostItsAnswer() async throws {
        let shelf = Shelf(), meals = phone(shelf, at: folder())
        await meals.sync()
        await shelf.set(.losesAnswers)
        let id = try log(meals, "oats", 60)
        await meals.sync()
        await shelf.set(.up)
        meals.save { $0.remove(entry: id) }
        await meals.sync()
        let removed = await shelf.held
        XCTAssertFalse(removed.contains("entries/" + id.uuidString))

        let kept = try log(meals, "rice", 180)
        await meals.sync()
        await shelf.set(.losesAnswers)
        meals.save { $0.remove(entry: kept) }
        await meals.sync()
        meals.save { $0.undo() }
        await shelf.set(.up)
        await meals.sync()
        let held = await shelf.held
        XCTAssertTrue(held.contains("entries/" + kept.uuidString))
    }

    func testConnectingAgainSendsWhatTheStoreLost() async throws {
        let shelf = Shelf(), meals = phone(shelf, at: folder())
        let id = try log(meals, "oats", 60)
        await meals.sync()
        await shelf.lose("entries/" + id.uuidString)
        try meals.adopt(link)
        await meals.sync()
        let held = await shelf.held
        XCTAssertEqual(held.sorted(), try expected(meals))
    }

    func testAQueueThatCannotBeOpenedLeavesTheDemoOutOfTheDiaryAndTheStore() async throws {
        let shelf = Shelf(), support = folder()
        let queue = support.appendingPathComponent("readings")
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: true)
        try Data("cut off".utf8).write(to: queue.appendingPathComponent("queue.json"))
        let meals = phone(shelf, at: support, connected: false)
        XCTAssertThrowsError(try meals.adopt(link))
        await meals.sync()
        XCTAssertNil(meals.store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: support.appendingPathComponent("diary.json").path))
        let written = await shelf.written
        XCTAssertEqual(written.count, 0)
    }

    func testANewPhoneGetsTheSameDiaryAndSendsNothingBack() async throws {
        let shelf = Shelf(), old = phone(shelf, at: folder())
        _ = try log(old, "oats", 60)
        _ = try log(old, "rice", 180, after: 6)
        _ = old.setGoal(Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55))
        _ = old.setGoal(Macros(kcal: 1800, protein: 120, carbs: 200, fat: 55))
        await old.sync()
        // Home is rearranged after the store already has its blocks.
        old.save { $0.update { $0.editHome { $0.reverse() } } }
        await old.sync()
        old.save { $0.update { $0.editHome { $0.swapAt(0, 1) } } }
        await old.sync()
        let sends = await shelf.written.count

        let new = phone(shelf, at: folder(), connected: false)
        try new.adopt(link)
        await new.sync()
        XCTAssertNil(new.storeProblem)
        XCTAssertEqual(new.store?.snapshot, old.store?.snapshot)
        let after = await shelf.written.count
        XCTAssertEqual(after, sends)
    }

    func testAMealOfTheNewPhoneStaysAndOneRemovedHereDoesNotReturn() async throws {
        let shelf = Shelf(), old = phone(shelf, at: folder())
        let kept = try log(old, "oats", 60), removed = try log(old, "banana", 115, after: 1)
        await old.sync()

        let support = folder(), new = phone(shelf, at: support)
        await shelf.set(.down)
        let own = try log(new, "rice", 180, after: 6)
        await shelf.set(.up)
        await new.sync()
        XCTAssertEqual(Set(try XCTUnwrap(new.store).snapshot.entries.map(\.id)), [kept, removed, own])
        let held = await shelf.held
        XCTAssertEqual(held.sorted(), try expected(new))
        let learned = try XCTUnwrap(new.store?.snapshot.foodMemory).portions.values.flatMap { $0 }
        XCTAssertEqual(learned.sorted(), [60, 115, 180])
        let amounts = await shelf.amounts()
        XCTAssertEqual(amounts, [60, 115, 180])

        await shelf.set(.down)
        new.save { $0.remove(entry: removed) }
        await new.sync()
        await shelf.set(.up)
        try new.adopt(link)
        await new.sync()
        XCTAssertEqual(Set(try XCTUnwrap(new.store).snapshot.entries.map(\.id)), [kept, own])
        let now = await shelf.held
        XCTAssertFalse(now.contains("entries/" + removed.uuidString))
    }

    func testAnAllowedNumberReachesTheStoreAndLeavesItWithItsMealOrItsSwitch() async throws {
        let shelf = Shelf()
        let store = StoreDays(client: StoreClient(send: { try await shelf.send($0) }), link: link)
        var diary = LocalStore(), holds = false
        diary.log(try plate("oats", 60), id: UUID(), areaID: area, makerID: me, time: noon, at: noon)
        func send(_ allowed: Set<String>) async throws {
            var figures = Figures(health: HealthDays(), reads: [], snapshot: diary.snapshot, now: noon, real: true)
            figures.countsFrom = dayKey(noon)
            try await deliver(figures, allowed: allowed, holds: &holds, to: store)
        }
        try await send([])
        var written = await shelf.written
        XCTAssertEqual(written.count, 0)

        try await send(["protein"])
        var held = await shelf.held
        XCTAssertEqual(held.sorted(), ["health/" + dayKey(noon), "health/counts-from"].sorted())

        // Switching the last number off takes the days back, one time, and tells the store nothing else.
        let before = await shelf.written.count
        try await send([])
        written = await shelf.written
        XCTAssertFalse(written.dropFirst(before).contains { $0["id"] as? String == "counts-from" })
        held = await shelf.held
        XCTAssertEqual(held, ["health/counts-from"])
        let sends = await shelf.written.count
        try await send([])
        written = await shelf.written
        XCTAssertEqual(written.count, sends)

        try await send(["protein"])
        diary.update(at: noon) { $0.entries.removeAll() }
        try await send(["protein"])
        held = await shelf.held
        XCTAssertEqual(held, ["health/counts-from"])
    }

    func testARemovalIsSentWithTheTimeItHappened() throws {
        var diary = LocalStore()
        let id = UUID()
        diary.log(try plate("oats", 60), id: id, areaID: area, makerID: me, time: noon, at: noon)
        diary.synced = SyncState()
        diary.sent(try diary.waiting())
        diary.update(at: noon.addingTimeInterval(3600)) { $0.entries.removeAll() }
        let removal = try XCTUnwrap(diary.waiting().first { $0.json == nil })
        XCTAssertEqual(removal.key, "entries/" + id.uuidString)
        XCTAssertEqual(removal.removed, noon.addingTimeInterval(3600))

        // The diary file carries it, so that a closed app does not forget when.
        let file = folder()
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        try diary.save(to: file.appendingPathComponent("diary.json"))
        let again = try LocalStore.load(from: file.appendingPathComponent("diary.json"))
        XCTAssertEqual(try again.waiting().first { $0.json == nil }?.removed, noon.addingTimeInterval(3600))
    }

    func testDemoMealsAreNeverSentAndAStoreAloneReadsNothingWithAMadeUpHost() async throws {
        let shelf = Shelf(), meals = phone(shelf, at: folder(), connected: false)
        XCTAssertTrue(meals.demo)
        XCTAssertFalse(try XCTUnwrap(meals.store).snapshot.entries.isEmpty)
        await meals.sync()
        let invented = folder()
        XCTAssertTrue(meals.exportDiary(to: invented))
        try meals.adopt(link)
        await meals.sync()
        XCTAssertFalse(meals.demo)
        // A store alone makes the diary the person's own, so the demo's file must not get in through an import.
        XCTAssertFalse(meals.importDiary(from: invented))
        XCTAssertEqual(meals.problem, DiaryFileError.demo.errorDescription)
        await meals.sync()
        let written = await shelf.written
        XCTAssertEqual(written.count, 0)

        XCTAssertNotNil(meals.add(words: "Two eggs"))
        await meals.readWaiting()
        XCTAssertEqual(meals.queue?.readings.map(\.waiting), [true])
        let words = await meals.read(words: "a banana")
        XCTAssertNil(words)
    }

    func testOnlyAStoreLinkWithAPrivateAddressConnects() throws {
        func parse(_ text: String) throws -> PairLink { try PairLink(XCTUnwrap(URL(string: text))) }
        let link = try parse("healthr://connect?url=store.example.ts.net&code=abc")
        XCTAssertEqual(link.address.host(), "store.example.ts.net")
        XCTAssertEqual(link.code, "abc")
        XCTAssertThrowsError(try parse("healthr://connect?url=http%3A%2F%2Fstore.example&code=abc"))
        XCTAssertThrowsError(try parse("healthr://connect?url=store.example"))
        XCTAssertThrowsError(try parse("healthr://erase?url=store.example&code=abc"))
    }
}
