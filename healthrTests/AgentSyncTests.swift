import XCTest
@testable import healthr

/// What an agent writes shows in the app with its name, one card at a time, and the person's own change is not
/// overwritten: the store takes a phone's write over an agent's and refuses it over another phone's newer one.
/// The store's answers below are its own, for an invented meal.
@MainActor
final class AgentSyncTests: XCTestCase {
    private let link = StoreLink(address: URL(string: "made-up://store")!, key: "made-up", store: "first")
    private let meal = "151DA5DA-6ECD-4703-90D6-FD76F894BA45"

    private var answer: String {
        """
        {"store":"first","mark":4,"records":[\
        {"kind":"entries","id":"\(meal)","data":{"areaID":"00000000-0000-0000-0000-000000000001","id":"\(meal)",\
        "kind":"meal","makerID":"A9E00000-0000-4000-8000-000000000002","meal":[{"by":"Robin",\
        "makerID":"A9E00000-0000-4000-8000-000000000002","plate":{"items":[{"grams":180,"name":"rice","usual":false}],\
        "share":1},"time":820411045.16}],"photos":[],"time":799583400.0,\
        "values":{"carbs":0.0,"fat":0.0,"kcal":0.0,"protein":0.0},"words":"rice"},"version":1},\
        {"kind":"events","id":"85DB524A-6161-40E9-8CD7-DCD126FBDB3C","data":{"by":"Robin",\
        "changeID":"252AC3E0-D91C-4313-80C5-9E62AB378026","entryID":"\(meal)",\
        "id":"85DB524A-6161-40E9-8CD7-DCD126FBDB3C","makerID":"A9E00000-0000-4000-8000-000000000002",\
        "time":820411045.17,"words":"A light lunch."},"version":2},\
        {"kind":"cards","id":"695211D4-2ABA-4259-8884-3B1D4B1D20D5","data":{"by":"Robin",\
        "id":"695211D4-2ABA-4259-8884-3B1D4B1D20D5","makerID":"A9E00000-0000-4000-8000-000000000002",\
        "result":"Two meals logged.","time":820411045.19},"version":4},\
        {"kind":"cards","id":"26FCAAA2-E802-4112-84BD-9211CC82781A","data":{"block":{"face":"trend",\
        "number":"steps","size":2},"by":"Robin","choices":["Add","Not now"],\
        "id":"26FCAAA2-E802-4112-84BD-9211CC82781A","makerID":"A9E00000-0000-4000-8000-000000000002",\
        "question":"Add a Steps block to Home?","time":820411045.18},"version":3}],"removed":[]}
        """
    }

    private actor Writes {
        private(set) var items: [[String: Any]] = []
        func add(_ body: Data) throws {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            items += try XCTUnwrap(object["records"] as? [[String: Any]])
        }
    }

    private actor Flag {
        private(set) var on = false
        func set() { on = true }
    }

    private func records() async throws -> [StoreRecord] {
        let answer = Data(answer.utf8)
        let client = StoreClient(send: { (answer, HTTPURLResponse(url: $0.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) })
        return try await client.records(link).records
    }

    private func connected() async throws -> LocalStore {
        var store = LocalStore()
        try store.restore(try await records(), from: "first")
        return store
    }

    private func record(_ kind: String, _ id: String, _ version: Int, _ value: some Encodable) throws -> StoreRecord {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return StoreRecord(kind: kind, id: id, json: try encoder.encode(value), version: version)
    }

    func testAnAgentsMealIsCountedByThePhoneAndOnlyThatGoesBack() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let writes = Writes(), answer = Data(answer.utf8), link = link
        let meals = Meals(support: folder, saved: { nil }, savedStore: { link }, client: StoreClient(send: { request in
            if let body = request.httpBody { try await writes.add(body) }
            return (request.httpBody == nil ? answer : Data("{}".utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }))
        await meals.sync()
        let diary = try XCTUnwrap(meals.store).snapshot
        XCTAssertEqual(diary.entries.first?.values["kcal"], 202)
        XCTAssertEqual(diary.entries.first?.meal?.first?.by, "Robin")
        XCTAssertEqual(diary.comments(on: try XCTUnwrap(UUID(uuidString: meal))).map(\.words), ["A light lunch."])
        let sent = await writes.items
        XCTAssertEqual(sent.map { $0["id"] as? String }, [meal])
        XCTAssertEqual(sent.first?["base"] as? Int, 1)
        XCTAssertEqual(sent.first?["counted"] as? Bool, true)
    }

    func testOneCardWaitsAtATimeAndAddPutsTheOfferedBlockOnHome() async throws {
        var store = try await connected()
        let offer = try XCTUnwrap(store.snapshot.agentCard)
        XCTAssertEqual(offer.question, "Add a Steps block to Home?")
        store.update { $0.answer(card: offer.id, "Add") }
        XCTAssertEqual(store.snapshot.home.count, 8)
        XCTAssertEqual(store.snapshot.home.last.map { [$0.number, $0.face] }, ["steps", "trend"])
        XCTAssertEqual(try store.waiting().first { $0.key == "cards/" + offer.id.uuidString }?.base, 3)
        let result = try XCTUnwrap(store.snapshot.agentCard)
        XCTAssertEqual(result.result, "Two meals logged.")
        store.update { $0.answer(card: result.id, "Got it") }
        XCTAssertNil(store.snapshot.agentCard)
    }

    func testABlockFromAnOfferNamesTheAgent() async throws {
        var store = try await connected()
        let offer = try XCTUnwrap(store.snapshot.agentCard)
        store.update { $0.answer(card: offer.id, "Add") }
        XCTAssertEqual(store.snapshot.home.last?.by, "Robin")
    }

    func testTwoPhonesSettleOnTheNewerUsualAmount() async throws {
        var older = FoodMemory(), newer = FoodMemory()
        older.record(grams: 100, of: "C352000")
        newer.record(grams: 150, of: "C352000")
        var first = LocalStore()
        first.update { $0.foodMemory = older }
        first.sent(try first.waiting())
        try first.take([try record("memory", "food", 5, newer)])
        XCTAssertEqual(first.snapshot.foodMemory?.usualGrams(of: "C352000"), 150)
        XCTAssertTrue(try first.waiting().isEmpty)
    }

    func testARemovalGoesOutAgainToAStorePutBackFromBeforeIt() async throws {
        var store = try await connected()
        store.remove(entry: try XCTUnwrap(UUID(uuidString: meal)))
        // The store confirmed the removal, at version 9.
        store.sent(try store.waiting(), versions: ["entries/" + meal: 9])
        XCTAssertTrue(try store.waiting().isEmpty)
        // Put back, it holds the meal again.
        try store.restore(try await records(), from: "first")
        let again = try XCTUnwrap(try store.waiting().first { $0.key == "entries/" + meal })
        XCTAssertNil(again.json)
        XCTAssertEqual(again.base, 9)
        XCTAssertTrue(store.snapshot.entries.isEmpty)
    }

    func testAStorePutBackFromABackupIsReadWholeAndGetsBackWhatItLost() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let writes = Writes(), asked = Writes(), whole = Data(answer.utf8), link = link
        // The store now counts from mark 2 and holds only the card an agent put up since it was put back.
        let after = Data("""
        {"store":"first","mark":2,"records":[{"kind":"cards","id":"11111111-2222-4333-8444-555555555555",\
        "data":{"by":"Robin","id":"11111111-2222-4333-8444-555555555555",\
        "makerID":"A9E00000-0000-4000-8000-000000000002","result":"Back again.","time":820411045.2},\
        "version":2}],"removed":[]}
        """.utf8)
        let putBack = Flag()
        let meals = Meals(support: folder, saved: { nil }, savedStore: { link }, client: StoreClient(send: { request in
            let back = await putBack.on
            var body = Data("{}".utf8)
            if let sent = request.httpBody { try await writes.add(sent) }
            else {
                let since = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
                try await asked.add(Data("{\"records\":[{\"since\":\"\(since ?? "")\"}]}".utf8))
                body = !back ? whole : since == "-1" ? after : Data(#"{"store":"first","mark":2,"records":[],"removed":[]}"#.utf8)
            }
            return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }))
        await meals.sync()
        await putBack.set()
        let before = await writes.items.count
        await meals.sync()
        let since = await asked.items.compactMap { $0["since"] as? String }
        XCTAssertEqual(since, ["-1", "4", "-1"])
        XCTAssertTrue(try XCTUnwrap(meals.store).snapshot.cards.contains { $0.result == "Back again." })
        // Everything the store lost goes back to it.
        let again = await writes.items.dropFirst(before).compactMap { $0["id"] as? String }
        XCTAssertTrue(again.contains(meal))
    }

    func testWhatANewAgentIsHandedNamesTheStoreTheKeyAndTheGuide() throws {
        let store = try XCTUnwrap(URL(string: "made-up://store"))
        let text = NewAgent(key: "hra_made-up").instructions(for: store)
        XCTAssertTrue(text.contains("Authorization: Bearer hra_made-up"))
        XCTAssertTrue(text.contains("made-up://store/v1/agent/guide"))
        XCTAssertTrue(text.contains("made-up://store/mcp"))
    }

    func testAnUnsentChangeStaysUntilTheStoreRefusesIt() async throws {
        var store = try await connected()
        var mine = try XCTUnwrap(store.snapshot.entries.first)
        var theirs = mine
        mine.words = "rice bowl"
        theirs.words = "rice from the other phone"
        store.update { $0.entries[0] = mine }
        let newer = try record("entries", meal, 9, theirs)
        try store.take([newer])
        XCTAssertEqual(store.snapshot.entries.first?.words, "rice bowl")
        // The store is told what this phone last saw, so it can tell that the other phone came after.
        XCTAssertEqual(try store.waiting().first { $0.key == newer.key }?.base, 1)
        try store.take([newer], forced: true)
        XCTAssertEqual(store.snapshot.entries.first?.words, "rice from the other phone")
        XCTAssertFalse(try store.waiting().contains { $0.key == newer.key })
    }

    func testAMealRemovedElsewhereLeavesThisPhoneAndIsNotSentBack() async throws {
        var store = try await connected()
        try store.take([StoreRecord(kind: "entries", id: meal, json: nil, version: 9)])
        XCTAssertTrue(store.snapshot.entries.isEmpty)
        XCTAssertFalse(try store.waiting().contains { $0.key == "entries/" + meal })
    }

    func testAnAgentsChangeToAFirstBlockKeepsTheOthersOnHome() async throws {
        var store = try await connected()
        var block = Snapshot.firstHome[0]
        block.face = "trend"
        try store.take([try record("blocks", block.id.uuidString, 9, block)])
        XCTAssertEqual(store.snapshot.home.map(\.id), Snapshot.firstHome.map(\.id))
        XCTAssertEqual(store.snapshot.home.first?.face, "trend")
    }
}
