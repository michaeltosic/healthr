import XCTest
@testable import healthr

/// Intents are the three gaps of the first diary that this change was asked to close.
@MainActor
final class StoreTests: XCTestCase {
    private let area = UUID(), me = UUID()
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day = 24.0 * 60 * 60

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        return url
    }

    private func plate(_ grams: Int) throws -> Plate {
        Plate(items: [try FoodTable.bundled().item(Food(name: "oats", grams: grams), memory: FoodMemory(), known: [])])
    }

    private var samplePhoto: Data {
        get throws {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            return try Data(contentsOf: root.appendingPathComponent("healthr/SampleMeal.jpg"))
        }
    }

    // A key that cannot be read at launch must hold back only the connection to the host.
    func testAnUnreadableKeyStillOpensWaitingMealsAndTheDiary() async throws {
        let support = folder()
        try ReadingQueue(folder: support.appendingPathComponent("readings")).add(words: "Two eggs")
        var diary = LocalStore()
        diary.log(try plate(80), areaID: area, makerID: me, time: start)
        try diary.save(to: support.appendingPathComponent("diary.json"))

        var readable = false
        let meals = Meals(support: support, saved: {
            guard readable else { throw CocoaError(.fileReadNoPermission) }
            return (URL(string: "made-up://host")!, "made-up")
        }, savedStore: { nil })
        XCTAssertEqual(meals.queue?.readings.map(\.words), ["Two eggs"])
        XCTAssertEqual(meals.store?.snapshot.entries, diary.snapshot.entries)
        XCTAssertTrue(meals.connected)
        XCTAssertNotNil(meals.problem)
        // The demo's made-up host must not answer for the person's own meals.
        await meals.readWaiting()
        XCTAssertEqual(meals.queue?.readings.map(\.waiting), [true])
        let words = await meals.read(words: "a banana")
        XCTAssertNil(words)

        readable = true
        await meals.readWaiting()
        XCTAssertEqual(meals.address, "made-up://host")
        XCTAssertEqual(meals.queue?.readings.map(\.words), ["Two eggs"])
    }

    // An undone or removed meal keeps its photo only while undo can bring the meal back.
    func testThePhotoOfARemovedMealGoesOnceUndoIsOver() throws {
        let support = folder()
        let meals = Meals(support: support, saved: { nil }, savedStore: { nil })
        let queue = try XCTUnwrap(meals.queue)
        func logPhoto() throws -> UUID {
            let id = try queue.add(photo: try samplePhoto)
            XCTAssertTrue(meals.log(try XCTUnwrap(queue.readings.last), try plate(80)))
            return id
        }
        func kept(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: meals.photo(id).path) }

        let undone = try logPhoto()
        meals.undoLog()
        let removed = try logPhoto()
        XCTAssertTrue(meals.save { $0.remove(entry: removed) })
        let shared = try logPhoto()
        XCTAssertTrue(meals.save { store in
            var copy = store.snapshot.entries.first { $0.id == shared }!
            copy.id = UUID()
            store.update { $0.entries.append(copy) }
            store.remove(entry: shared)
        })
        XCTAssertEqual([kept(undone), kept(removed), kept(shared)], [true, true, true])

        meals.tidy(at: Date().addingTimeInterval(31 * day))
        XCTAssertEqual([kept(undone), kept(removed), kept(shared)], [false, false, true])
    }

    // The file grows with the meals, not with the edits.
    func testTheDiaryDoesNotKeepACopyOfItselfForEveryChange() throws {
        var store = LocalStore()
        let porridge = try plate(80)
        for index in 0..<100 {
            store.log(porridge, areaID: area, makerID: me, time: start, at: start.addingTimeInterval(Double(index)))
        }
        let file = folder()
        try store.save(to: file)
        let whole = try JSONEncoder().encode(store.snapshot).count
        XCTAssertLessThan(try Data(contentsOf: file).count, 2 * whole)

        // Steps past the thirty days of undo leave the file.
        for index in 0..<200 {
            store.setGoal(Macros(kcal: 1900), area: area, maker: me, now: start.addingTimeInterval(Double(index) * 31 * day))
        }
        XCTAssertEqual(store.changes.count, 1)
    }

    // Undo stays exact, also across a restart, and so does the goal each earlier day had.
    func testUndoAfterReopeningRestoresEveryEarlierState() throws {
        var store = LocalStore()
        var states = [store.snapshot]
        func step(_ edit: (inout LocalStore) throws -> Void) rethrows {
            try edit(&store)
            states.append(store.snapshot)
        }
        let first = UUID(), second = UUID()
        let porridge = try plate(80), more = try plate(100)
        step { $0.log(porridge, id: first, areaID: area, makerID: me, time: start, at: start) }
        step { $0.setGoal(Macros(kcal: 1900), area: area, maker: me, now: start) }
        step { $0.log(porridge, id: second, areaID: area, makerID: me, time: start, at: start) }
        step { $0.change(first, to: more, makerID: me, at: start) }
        step { $0.update(at: start) { $0.entries.reverse() } }
        step { $0.update(at: start) { $0.entries.removeAll { $0.id == second }; $0.foodMemory = nil } }
        step { $0.setGoal(Macros(kcal: 1700), area: area, maker: me, now: start.addingTimeInterval(day)) }

        let file = folder()
        try store.save(to: file)
        var reopened = try LocalStore.load(from: file)
        while let expected = states.popLast() {
            XCTAssertEqual(reopened.snapshot, expected)
            XCTAssertEqual(reopened.undo(at: start.addingTimeInterval(day)), !states.isEmpty)
        }
    }

    // An existing diary opens unchanged. The file is what the previous version of the app wrote for an
    // invented meal that was logged, changed, and followed by a goal.
    func testADiaryWithWholeCopiesOpensUnchanged() throws {
        let saved = #"{"snapshot":{"entries":[{"time":821692800,"photos":["1AFF5D08-D90D-45D8-829A-C2D390F0035A"],"values":{"kcal":348,"protein":13,"carbs":53,"fat":7},"kind":"meal","areaID":"03B42DED-69CC-4FF6-BDB0-50BCE78F8231","makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","meal":[{"makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","plate":{"share":1,"items":[{"grams":80,"name":"oats","food":{"name":"Oat flakes","id":"C133000","per100g":{"sugar":0.74,"fat":6.65,"carbs":53.3,"fiber":10.983,"kcal":348,"protein":13.22}},"usual":false}]},"time":821692800},{"makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","plate":{"share":1,"items":[{"grams":100,"name":"oats","food":{"name":"Oat flakes","id":"C133000","per100g":{"sugar":0.74,"fat":6.65,"carbs":53.3,"fiber":10.983,"kcal":348,"protein":13.22}},"usual":false}]},"time":821692860}],"words":"","id":"C404D785-73D2-4BCB-9AA7-CC1CCCB9D67E"}],"foodMemory":{"portions":{"C133000":[80,100]},"choices":{}},"goals":[{"from":821703600,"makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","areaID":"03B42DED-69CC-4FF6-BDB0-50BCE78F8231","id":"1AE1BA27-6187-47A4-A2B1-0DB7F3494160","values":{"kcal":1900,"protein":110,"carbs":240,"fat":55}}],"events":[],"blocks":[],"areas":[{"name":"Food","kinds":["meal"],"id":"03B42DED-69CC-4FF6-BDB0-50BCE78F8231","color":"pink"}],"cards":[],"agents":[]},"changes":[{"id":"21D827B3-128D-4F4A-A8F5-769960E80B12","time":821692800,"before":{"entries":[],"goals":[],"events":[],"blocks":[],"areas":[],"cards":[],"agents":[]}},{"id":"AF96C638-11DF-4629-84B6-7DD336F04E36","time":821692860,"before":{"entries":[{"time":821692800,"photos":["1AFF5D08-D90D-45D8-829A-C2D390F0035A"],"kind":"meal","values":{"fat":5,"carbs":43,"kcal":278,"protein":11},"areaID":"03B42DED-69CC-4FF6-BDB0-50BCE78F8231","makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","meal":[{"time":821692800,"makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","plate":{"share":1,"items":[{"grams":80,"name":"oats","usual":false,"food":{"id":"C133000","name":"Oat flakes","per100g":{"fat":6.65,"sugar":0.74,"fiber":10.983,"protein":13.22,"carbs":53.3,"kcal":348}}}]}}],"words":"","id":"C404D785-73D2-4BCB-9AA7-CC1CCCB9D67E"}],"foodMemory":{"portions":{"C133000":[80]},"choices":{}},"goals":[],"events":[],"blocks":[],"areas":[{"name":"Food","color":"pink","id":"03B42DED-69CC-4FF6-BDB0-50BCE78F8231","kinds":["meal"]}],"cards":[],"agents":[]}},{"id":"E607CAB9-BE4C-4994-B955-6E843E94B2E1","time":821692920,"before":{"entries":[{"time":821692800,"photos":["1AFF5D08-D90D-45D8-829A-C2D390F0035A"],"kind":"meal","values":{"fat":7,"carbs":53,"kcal":348,"protein":13},"areaID":"03B42DED-69CC-4FF6-BDB0-50BCE78F8231","makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","meal":[{"time":821692800,"makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","plate":{"share":1,"items":[{"grams":80,"name":"oats","usual":false,"food":{"id":"C133000","name":"Oat flakes","per100g":{"fat":6.65,"sugar":0.74,"fiber":10.983,"protein":13.22,"carbs":53.3,"kcal":348}}}]}},{"time":821692860,"makerID":"B2974512-692C-4E92-AB6C-BD502DA99EE3","plate":{"share":1,"items":[{"grams":100,"name":"oats","usual":false,"food":{"id":"C133000","name":"Oat flakes","per100g":{"fat":6.65,"sugar":0.74,"fiber":10.983,"protein":13.22,"carbs":53.3,"kcal":348}}}]}}],"words":"","id":"C404D785-73D2-4BCB-9AA7-CC1CCCB9D67E"}],"foodMemory":{"portions":{"C133000":[80,100]},"choices":{}},"goals":[],"events":[],"blocks":[],"areas":[{"name":"Food","color":"pink","id":"03B42DED-69CC-4FF6-BDB0-50BCE78F8231","kinds":["meal"]}],"cards":[],"agents":[]}}]}"#
        var store = try JSONDecoder().decode(LocalStore.self, from: Data(saved.utf8))
        XCTAssertEqual(store.snapshot.entries.map { $0.values["kcal"] }, [348])
        XCTAssertEqual(store.snapshot.entries[0].meal?.map { $0.plate.items[0].grams }, [80, 100])
        XCTAssertEqual(store.snapshot.goals.map { $0.values["kcal"] }, [1900])

        store = try JSONDecoder().decode(LocalStore.self, from: JSONEncoder().encode(store))
        let written = start.addingTimeInterval(120)
        XCTAssertTrue(store.undo(at: written))
        XCTAssertEqual(store.snapshot.goals, [])
        XCTAssertTrue(store.undo(at: written))
        XCTAssertEqual(store.snapshot.entries.map { $0.values["kcal"] }, [278])
        XCTAssertEqual(store.snapshot.foodMemory?.usualGrams(of: "C133000"), 80)
        XCTAssertTrue(store.undo(at: written))
        XCTAssertEqual(store.snapshot, Snapshot())
    }

    // The ask: one file with entries, goals and photos, so a diary can move between copies of the app.
    func testAnExportedDiaryReadsIntoAFreshCopyAndTheImportCanBeUndone() throws {
        let old = Meals(support: folder(), saved: { nil }, savedStore: { nil })
        let queue = try XCTUnwrap(old.queue)
        try queue.add(photo: try samplePhoto)
        let meal = try XCTUnwrap(queue.readings.last)
        XCTAssertTrue(old.log(meal, try plate(80)))
        XCTAssertNotNil(old.setGoal(Macros(kcal: 1750, protein: 120, carbs: 200, fat: 52)))
        let file = folder()
        XCTAssertTrue(old.exportDiary(to: file))

        let fresh = Meals(support: folder(), saved: { nil }, savedStore: { nil })
        let before = try XCTUnwrap(fresh.store?.snapshot)
        XCTAssertNotEqual(before, old.store?.snapshot)
        XCTAssertTrue(fresh.importDiary(from: file))
        XCTAssertEqual(fresh.store?.snapshot, old.store?.snapshot)
        XCTAssertEqual(try Data(contentsOf: fresh.photo(meal.id)), try Data(contentsOf: old.photo(meal.id)))

        fresh.undoImport()
        XCTAssertEqual(fresh.store?.snapshot, before)
    }

    // An import replaces a diary, so a file that is cut short, is something else, or belongs to the
    // other kind of diary must change nothing.
    func testAFileThatIsNotThisKindOfDiaryChangesNothing() throws {
        let old = Meals(support: folder(), saved: { nil }, savedStore: { nil })
        let queue = try XCTUnwrap(old.queue)
        try queue.add(photo: try samplePhoto)
        XCTAssertTrue(old.log(try XCTUnwrap(queue.readings.last), try plate(80)))
        let file = folder()
        XCTAssertTrue(old.exportDiary(to: file))
        let whole = try Data(contentsOf: file)
        let header = try XCTUnwrap(whole.split(separator: UInt8(ascii: "\n")).first)

        let fresh = Meals(support: folder(), saved: { nil }, savedStore: { nil })
        let before = try XCTUnwrap(fresh.store?.snapshot)
        for bad in [Data(header), whole.dropLast(100), Data("not a diary".utf8), Data()] {
            let broken = folder()
            try bad.write(to: broken)
            XCTAssertFalse(fresh.importDiary(from: broken))
            XCTAssertEqual(fresh.problem, DiaryFileError.unreadable.errorDescription)
            XCTAssertEqual(fresh.store?.snapshot, before)
        }

        // The demo's invented meals stay out of the person's own diary.
        let own = Meals(support: folder(), saved: { (URL(string: "made-up://host")!, "made-up") }, savedStore: { nil })
        XCTAssertFalse(own.importDiary(from: file))
        XCTAssertEqual(own.problem, DiaryFileError.demo.errorDescription)
        XCTAssertEqual(own.store?.snapshot, Snapshot())

        let ownFile = folder()
        XCTAssertTrue(own.exportDiary(to: ownFile))
        XCTAssertFalse(fresh.importDiary(from: ownFile))
        XCTAssertEqual(fresh.problem, DiaryFileError.needsHermes.errorDescription)
        XCTAssertEqual(fresh.store?.snapshot, before)
    }
}
