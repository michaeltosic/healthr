import XCTest
@testable import healthr

/// Intents are those of the Grab and diary task: the meal card's amounts and words, drafts that
/// count only once logged, usual meals, hidden foods from earlier meals, and undo.
@MainActor
final class MealTests: XCTestCase {
    private static let table = Result { try FoodTable.bundled() }
    private let area = UUID(), me = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(_ name: String, _ grams: Int) throws -> MealItem {
        try Self.table.get().item(Food(name: name, grams: grams), memory: FoodMemory(), known: [])
    }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        return url
    }

    private var samplePhoto: Data {
        get throws {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            return try Data(contentsOf: root.appendingPathComponent("healthr/SampleMeal.jpg"))
        }
    }

    func testTheTotalIsTheSumOfTheRowsAfterTheDial() throws {
        // Oats C133000: 348 kcal, 13.22 g protein per 100 g. 80 g are 278 kcal; kombucha has no row.
        var plate = Plate(items: [try item("oats", 80), try item("banana", 115), try item("kombucha", 200)])
        let banana = try XCTUnwrap(Plate.calories(plate.items[1]))
        XCTAssertEqual(Plate.calories(plate.items[0]), 278)
        XCTAssertNil(Plate.calories(plate.items[2]))
        XCTAssertEqual(plate.values["kcal"], Double(278 + banana))
        XCTAssertEqual(Set(plate.values.keys), ["kcal", "protein", "carbs", "fat"])
        plate.share = 0.5
        XCTAssertEqual(plate.values["kcal"], (Double(278 + banana) / 2).rounded())
    }

    func testWordsSetTheDialAndAreNotSentTwice() {
        XCTAssertEqual(Said.share("Chili with rice, I only ate half").share, 0.5)
        XCTAssertEqual(Said.share("Chili with rice, I only ate half").rest, "Chili with rice")
        XCTAssertEqual(Said.share("had two thirds of it").share, 0.7)
        XCTAssertEqual(Said.share("half of the plate").share, 0.5)
        // An amount of one food is not a share of the meal.
        XCTAssertNil(Said.share("I had half a banana").share)
        XCTAssertNil(Said.share("half a cup of rice and beans").share)
    }

    func testWordsGiveTheMealItsTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute)))
        }
        let afternoon = try date(10, 15)
        let expected: [String: Date] = [
            "Yesterday two slices of bread": try date(9, 15),
            "Coffee with milk this morning": try date(10, 8),
            "soup for lunch": try date(10, 12, 30),
            "pasta last night": try date(9, 19),
            "eggs at 9:15": try date(10, 9, 15),
            "an apple at 2 pm": try date(10, 14),
            // Not yet evening, so the meal cannot be later than now.
            "salad for dinner": afternoon,
        ]
        for (words, time) in expected {
            XCTAssertEqual(Said.time(words, now: afternoon, calendar: calendar), time, words)
        }
        XCTAssertNil(Said.time("a bowl of rice at 200 g", now: afternoon, calendar: calendar))
    }

    func testCaughtAndMissedWordsAreMarked() {
        let marks = Said.marks("I had scrambled eggs and a slice of zorbo, no butter", names: ["scrambled eggs"])
        XCTAssertEqual(marks.filter { $0.mark == .caught }.map(\.text), ["scrambled", "eggs", "butter"])
        XCTAssertEqual(marks.filter { $0.mark == .missed }.map(\.text), ["zorbo"])
        XCTAssertEqual(marks.map(\.text).joined(), "I had scrambled eggs and a slice of zorbo, no butter")
    }

    func testWordsWinOverThePhoto() throws {
        var plate = Plate(items: [try item("rice", 150), try item("tortilla chips", 25), try item("grilled chicken breast", 160)])
        plate.merge([try item("rice", 90), try item("chicken", 200), try item("rice milk", 100)])
        plate.leaveOut(Said.leftOut("no tortilla chips."))
        XCTAssertEqual(plate.items.map(\.name), ["rice", "grilled chicken breast", "rice milk"])
        XCTAssertEqual(plate.items.map(\.grams), [90, 200, 100])
    }

    func testWordsSaidWhileThePhotoWaitsAreKeptAndReadWithIt() async throws {
        let host = MadeUpHost([.answer(#"{"foods":[{"name":"chili con carne","grams":300},{"name":"tortilla chips","grams":25}]}"#),
                               .answer(#"{"foods":[{"name":"rice","grams":150}]}"#)])
        let queue = try ReadingQueue(folder: folder())
        let id = try queue.add(photo: try samplePhoto)
        try queue.note("rice under it, no tortilla chips, I ate half", for: id)
        await host.setDown(true)
        try await queue.readWaiting(with: host.reader())
        XCTAssertTrue(queue.readings[0].waiting)
        await host.setDown(false)
        try await queue.readWaiting(with: host.reader())

        let reading = queue.readings[0]
        let plate = try XCTUnwrap(reading.plate(table: Self.table.get(), memory: FoodMemory(), known: []))
        XCTAssertEqual(plate.items.map(\.name), ["chili con carne", "rice"])
        XCTAssertEqual(plate.share, 0.5)
        XCTAssertEqual(reading.notes, ["rice under it, no tortilla chips, I ate half"])
        // The share was taken out before Hermes saw the words.
        let sent = await host.requests.compactMap { $0.httpBody.map { String(decoding: $0, as: UTF8.self) } }
        XCTAssertFalse(sent.last!.contains("ate half"))
    }

    func testAPhotoNeverMovesTheDialAndAnEditedDraftStays() async throws {
        let queue = try ReadingQueue(folder: folder())
        let id = try queue.add(photo: try samplePhoto)
        try await queue.readWaiting(with: MadeUpHost([.answer(#"{"foods":[{"name":"rice","grams":150}],"share":0.5}"#)]).reader())
        var plate = try XCTUnwrap(queue.readings[0].plate(table: Self.table.get(), memory: FoodMemory(), known: []))
        XCTAssertEqual(plate.share, 1)
        plate.items[0].grams = 180
        try queue.keep(plate, for: id)
        let reopened = try ReadingQueue(folder: queue.photo(queue.readings[0]).deletingLastPathComponent())
        XCTAssertEqual(reopened.readings[0].plate, plate)
    }

    func testAMealCountsOnceChangesAreKeptAndCanBeUndone() throws {
        var store = LocalStore()
        let first = Plate(items: [try item("oats", 80)])
        let id = UUID()
        store.log(first, id: id, areaID: area, makerID: me, time: now)
        // A draft that was logged but not yet removed is logged again.
        store.log(first, id: id, areaID: area, makerID: me, time: now)
        XCTAssertEqual(store.snapshot.entries.count, 1)
        XCTAssertEqual(store.snapshot.entries[0].values["kcal"], 278)

        var second = first
        second.items[0].grams = 100
        store.change(id, to: second, makerID: me)
        XCTAssertEqual(store.snapshot.entries[0].values["kcal"], 348)
        XCTAssertEqual(store.snapshot.entries[0].meal?.map(\.plate), [first, second])
        XCTAssertEqual(Plate.changes(from: first, to: second), ["oats: 80 g to 100 g"])

        let file = folder()
        try store.save(to: file)
        var reopened = try LocalStore.load(from: file)
        reopened.undoMealChange(id)
        XCTAssertEqual(reopened.snapshot.entries[0].values["kcal"], 278)
        XCTAssertEqual(reopened.snapshot.entries[0].meal?.map(\.plate), [first])
        reopened.remove(entry: id)
        XCTAssertEqual(reopened.snapshot.entries, [])
    }

    func testUsualMealsAndHiddenFoodsComeFromEarlierMeals() throws {
        var store = LocalStore()
        let porridge = Plate(items: [try item("oats", 60), try item("banana", 115)])
        let curry = Plate(items: [try item("chicken breast", 150), try item("rice", 180)])
        let toast = Plate(items: [try item("white bread", 60)])
        for (index, plate) in [porridge, curry, porridge, toast, porridge, curry].enumerated() {
            store.log(plate, areaID: area, makerID: me, time: now.addingTimeInterval(Double(index) * 3600))
        }
        XCTAssertEqual(store.snapshot.usualMeals.map(\.plate), [porridge, curry, toast])

        let hidden = store.snapshot.maybeHidden(in: Plate(items: [try item("chicken breast", 200)]))
        XCTAssertEqual(hidden.map(\.name), ["rice"])
        XCTAssertEqual(hidden.map(\.grams), [180])
        XCTAssertEqual(hidden.map(\.usual), [true])
        // Nothing similar was eaten, so nothing is offered.
        XCTAssertEqual(store.snapshot.maybeHidden(in: Plate(items: [try item("salmon", 100)])), [])
    }

    func testCherryTomatoesAndRedOnionAreCounted() throws {
        // Tomato raw G561100: 22 kcal per 100 g. Onion raw G480100: 34 kcal per 100 g.
        XCTAssertEqual(Plate.calories(try item("cherry tomatoes", 90)), 20)
        XCTAssertEqual(Plate.calories(try item("red onion", 35)), 12)
    }

    func testADraftComesBackWithItsPhotoWhenLogIsUndone() throws {
        let queue = try ReadingQueue(folder: folder())
        try queue.add(photo: try samplePhoto)
        let draft = queue.readings[0]
        let photo = try Data(contentsOf: queue.photo(draft))
        try queue.remove(draft)
        try queue.restore(draft, photo: photo)
        XCTAssertEqual(queue.readings, [draft])
        XCTAssertEqual(try Data(contentsOf: queue.photo(draft)), photo)
    }

    func testAReadingSavedBeforeDraftsStillOpens() throws {
        // What the queue of the meal reading change wrote.
        let saved = #"[{"id":"6F0C3B7E-9C0B-4B53-9D43-1F5C2D8A4E10","time":800000000,"words":"Two eggs","failed":false}]"#
        let place = folder()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data(saved.utf8).write(to: place.appendingPathComponent("queue.json"))
        XCTAssertEqual(try ReadingQueue(folder: place).readings.map(\.words), ["Two eggs"])
    }

    // The task asks that the meal card's plate comparison reads the real diary: a plate already in it
    // counts once, and a meal of an earlier day is compared with that day.
    func testThePlateIsComparedWithItsDayInTheDiary() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_230_400 + 18 * 3600)
        let yesterday = now.addingTimeInterval(-86_400)
        let area = UUID(), me = UUID(), lunch = UUID()
        let goal = Macros(kcal: 1900, protein: 110, carbs: 240, fat: 55)
        var store = LocalStore()
        store.setGoal(goal, area: area, maker: me, now: yesterday, calendar: calendar)
        store.update {
            for (id, time, kcal) in [(lunch, now, 600.0), (UUID(), now, 300.0), (UUID(), yesterday, 500.0)] {
                $0.entries.append(Entry(id: id, areaID: area, time: time, kind: "meal", values: ["kcal": kcal],
                                        words: "", photos: [], makerID: me, earlierVersionID: nil))
            }
        }
        let plate = Macros(kcal: 400)
        func day(_ time: Date, replacing: UUID? = nil, logged: Bool = false) -> (goal: Macros?, eaten: Macros, logged: Bool) {
            store.snapshot.plateDay(plate, at: time, replacing: replacing, logged: logged, now: now, calendar: calendar)
        }
        let draft = day(now)
        XCTAssertEqual([draft.goal, draft.eaten], [goal, Macros(kcal: 900)])
        XCTAssertFalse(draft.logged)
        // Lunch with an edit not yet saved, then a new reading of lunch that keeps lunch's time.
        XCTAssertEqual(day(now, replacing: lunch, logged: true).eaten, Macros(kcal: 700))
        XCTAssertEqual(day(yesterday, replacing: lunch).eaten, Macros(kcal: 300))
        let earlier = day(yesterday)
        XCTAssertEqual(earlier.eaten, Macros(kcal: 900))
        XCTAssertTrue(earlier.logged)
    }
}
