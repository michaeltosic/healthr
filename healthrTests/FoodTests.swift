import XCTest
@testable import healthr

/// Intent for this file: the food-tables part of the approved plan. Names match table rows,
/// barcodes come from Open Food Facts, and no number is ever invented.
final class FoodTests: XCTestCase {
    private static let table = Result { try FoodTable.bundled() }

    private func table() throws -> FoodTable { try Self.table.get() }

    private func best(_ words: String, memory: FoodMemory = FoodMemory(), known: [FoodFacts] = []) throws -> String? {
        if case .found(let food, _) = try table().match(words, memory: memory, known: known) { return food.name }
        return nil
    }

    func testRealFoodNamesMatchTheExpectedRows() throws {
        let expected = [
            "banana": "Banana raw",
            "a banana": "Banana raw",
            "Bananas": "Banana raw",
            "apple": "Apple raw",
            "tomato": "Tomato raw",
            "strawberries": "Strawberry raw",
            "avocado": "Avocado raw",
            "carrot": "Carrot raw",
            "olive oil": "Olive oil",
            "orange juice": "Orange juice",
            "honey": "Honey",
            "peanut butter": "Peanut butter",
            "tortilla chips": "Tortilla chips (Nachos)",
            "chili con carne": "Chilli con carne simple",
            "kidney beans": "Kidney bean mature, boiled",
            "lentils": "Lentil mature, boiled",
            "oat flakes": "Oat flakes",
            "porridge": "Porridge unsweetened, with water",
            "rice": "Rice boiled",
            "cooked rice": "Rice boiled",
            "brown rice": "Brown rice boiled",
            "spaghetti": "Pasta egg-free, boiled",
            "egg": "Chicken egg boiled",
            "fried egg": "Chicken egg fried without fat (pan)",
            "scrambled eggs": "Scrambled eggs fried",
            "chicken breast": "Chicken breast fillet, fried without fat (pan)",
            "grilled chicken breast": "Chicken breast fillet, grilled",
            "smoked salmon": "Salmon smoked",
            "milk": "Whole milk, fresh, 3.5 % fat, pasteurised",
            "oat milk": "Oat drink unsweetened",
            "greek yoghurt": "Yogurt min. 10 % fat",
            "gouda": "Gouda cheese 48 % fat in dry matter",
            "cheddar": "Chester (Cheddar) cheese min. 50 % fat in dry matter",
            "white bread": "White bread/wheat bread",
            "wholemeal bread": "Wholemeal bread",
            "dark chocolate": "Dark chocolate",
            "pizza margherita": "Pizza margherita (with tomato sauce, mozzarella)",
            "coffee": "Coffee (infusion)",
            "sweet potato": "Batata/sweet potato, boiled",
        ]
        for (words, row) in expected {
            XCTAssertEqual(try best(words), row, words)
        }
    }

    func testTheWholeTableIsBundledWithItsSixNumbers() throws {
        XCTAssertEqual(try table().count, 7140)
        // Read from the BLS 4.0 spreadsheet, row C133000.
        XCTAssertEqual(try table().food(id: "C133000")?.per100g,
                       Nutrients(kcal: 348, protein: 13.22, carbs: 53.3, fat: 6.65, sugar: 0.74, fiber: 10.983))
    }

    func testAPortionScalesKnownNumbersAndLeavesMissingOnesMissing() {
        let per100g = Nutrients(kcal: 42, protein: 0, carbs: 10.6, fat: 0, sugar: 10.6, fiber: nil)
        XCTAssertEqual(per100g.portion(grams: 250),
                       Nutrients(kcal: 105, protein: 0, carbs: 26.5, fat: 0, sugar: 26.5, fiber: nil))
    }

    func testAnUnknownFoodIsNotGivenARow() throws {
        for words in ["kombucha", "dragon fruit", "protein bar", "pad thai", ""] {
            XCTAssertNil(try best(words), words)
        }
    }

    /// The reported bug: a photo draft showed 62 kcal and 4 g protein, because one word for a cut or colour
    /// lost the whole food. Expected by hand from the table's rows: 192 + 32 + 15 + 15 + 13 kcal.
    func testAPhotoDraftWithCutWordsIsCountedWhole() throws {
        let foods = [Food(name: "diced chicken breast", grams: 140), Food(name: "cauliflower", grams: 90),
                     Food(name: "cherry tomatoes", grams: 70), Food(name: "red onion", grams: 45),
                     Food(name: "green bell pepper", grams: 35)]
        let table = try table()
        let plate = Plate(items: foods.map { table.item($0, memory: FoodMemory(), known: []) })
        XCTAssertEqual(plate.items.filter { $0.food == nil }.map(\.name), [])
        XCTAssertEqual(plate.values["kcal"], 267)
        XCTAssertEqual(plate.values["protein"], 47)
    }

    /// The person's correction wins over the guarded lookup of a name with a cut word.
    func testATaughtFoodWinsWithACutWordToo() throws {
        let memory = remembering("bell pepper", "G542100")
        XCTAssertEqual(try best("bell pepper", memory: memory), "Sweet pepper yellow, raw")
        XCTAssertEqual(try best("sliced bell pepper", memory: memory), "Sweet pepper yellow, raw")
    }

    /// Names that models and people used, and the traps found while reproducing the bug: a wrong food is worse
    /// than an open question. Each line of food_names.tsv holds the list, the name, the row a person means and
    /// the row that is counted, "-" for none. Lists en, de and p are the 84 everyday names; t are the traps.
    func testNoEverydayNameIsCountedAsAWrongFood() throws {
        let table = try table()
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("food_names.tsv")
        var found = 0, open = 0
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
            let cells = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let (list, name, meant, counted) = (cells[0], cells[1], cells[2], cells[3])
            var row: FoodFacts?
            if case .found(let food, _) = table.match(name) { row = food }
            XCTAssertEqual(row?.id ?? "-", counted, name)
            if let row {
                // Wrong means a different food, seen in the row itself, or more than 25 % off in energy.
                let expected = try XCTUnwrap(table.food(id: meant)?.per100g.kcal, name)
                XCTAssertEqual(try XCTUnwrap(row.per100g.kcal), expected, accuracy: expected / 4, name)
            }
            if list != "t" { if row == nil { open += 1 } else { found += 1 } }
        }
        XCTAssertEqual(found, 50)
        XCTAssertEqual(open, 34)
    }

    /// Cheese, noodles, mixed salad and steak have no row that is clearly right, so the person is asked.
    func testANameForManyFoodsIsAskedUntilThePersonHasSaid() throws {
        guard case .unknown(let choices) = try table().match("cheese") else { return XCTFail() }
        XCTAssertEqual(choices.map(\.id), ["M402600", "M303700", "M306400"])
        let memory = remembering("cheese", "M303700")
        for words in ["cheese", "grated cheese"] {
            XCTAssertEqual(try best(words, memory: memory), "Chester (Cheddar) cheese min. 50 % fat in dry matter", words)
        }
    }

    /// A stock cube is not liquid stock, though "cube" is also a word for a cut.
    func testARowThatListsTheCutWordKeepsThatForm() throws {
        XCTAssertEqual(try best("beef stock cubes"), "Beef bouillon/stock/soup (stock cubes, powder)")
    }

    func testAMatchOffersOtherRowsForCorrection() throws {
        guard case .found(let food, let close) = try table().match("banana") else { return XCTFail() }
        XCTAssertEqual(close.first?.name, "Banana dried")
        XCTAssertEqual(close.count, 3)
        XCTAssertFalse(close.contains(food))
    }

    func testACorrectionAndTheUsualPortionSurviveARestart() throws {
        guard case .found(_, let close) = try table().match("banana") else { return XCTFail() }
        let dried = try XCTUnwrap(close.first)
        var store = LocalStore()
        store.update { snapshot in
            var memory = FoodMemory()
            memory.remember("banana", means: dried.id)
            for grams in [30.0, 35, 300] { memory.record(grams: grams, of: dried.id) }
            snapshot.foodMemory = memory
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: file) }
        try store.save(to: file)
        let memory = try XCTUnwrap(try LocalStore.load(from: file).snapshot.foodMemory)

        XCTAssertEqual(try best("Bananas", memory: memory), "Banana dried")
        XCTAssertEqual(memory.usualGrams(of: dried.id), 35)
        XCTAssertNil(memory.usualGrams(of: "F110100"))
    }

    func testAStoreSavedWithoutFoodMemoryStillOpens() throws {
        // What the app frame wrote before the field existed.
        let saved = #"{"snapshot":{"areas":[],"entries":[],"events":[],"blocks":[],"cards":[],"goals":[],"agents":[]},"changes":[]}"#
        XCTAssertNil(try JSONDecoder().decode(LocalStore.self, from: Data(saved.utf8)).snapshot.foodMemory)
    }

    // MARK: Barcodes. The answers below were read from Open Food Facts on 30 December 2026.

    private static let cola = #"{"code":"5449000000996","product":{"code":"5449000000996","nutriments":{"carbohydrates_100g":10.6,"energy-kcal_100g":42,"energy-kj_100g":180,"fat_100g":0,"proteins_100g":0,"sugars_100g":10.6},"product_name":"Coca-Cola Original","product_name_en":"Coca-Cola Original"},"status":"success"}"#
    private static let missing = #"{"code":"00000017","status":"failure","result":{"id":"product_not_found","name":"Product not found"}}"#

    private final class Wire: @unchecked Sendable {
        var requests: [URLRequest] = []
        var time = Date(timeIntervalSince1970: 1_800_000_000)
        var online = true
    }

    private func lookup(_ wire: Wire, file: URL? = nil, answer: String, status: Int = 200) -> ProductLookup {
        let file = file ?? temporaryFile()
        return ProductLookup(file: file, now: { wire.time }) { request in
            guard wire.online else { throw URLError(.notConnectedToInternet) }
            wire.requests.append(request)
            return (Data(answer.utf8), status)
        }
    }

    private func temporaryFile() -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
        return file
    }

    func testAFoundProductIsKeptForOfflineUse() async throws {
        let wire = Wire()
        let file = temporaryFile()
        let found = try await lookup(wire, file: file, answer: Self.cola).product(barcode: "5449000000996")
        let cola = FoodFacts(id: "5449000000996", name: "Coca-Cola Original",
                        per100g: Nutrients(kcal: 42, protein: 0, carbs: 10.6, fat: 0, sugar: 10.6, fiber: nil))
        XCTAssertEqual(found, cola)
        XCTAssertEqual(wire.requests.first?.url?.host, "world.openfoodfacts.org")
        // Open Food Facts asks for a contact; the ask names the public repository, never a person's address.
        XCTAssertEqual(wire.requests.first?.value(forHTTPHeaderField: "User-Agent"),
                       "healthr/1.0 (https://github.com/michaeltosic/healthr)")

        wire.online = false
        let restarted = lookup(wire, file: file, answer: Self.cola)
        let again = try await restarted.product(barcode: "5449000000996")
        XCTAssertEqual(again, cola)
        let kept = try await restarted.kept()
        XCTAssertEqual(try best("my usual drink", memory: remembering("my usual drink", cola.id), known: kept),
                       "Coca-Cola Original")
    }

    private func remembering(_ words: String, _ id: String) -> FoodMemory {
        var memory = FoodMemory()
        memory.remember(words, means: id)
        return memory
    }

    func testAnUnknownBarcodeGivesNoFood() async throws {
        let found = try await lookup(Wire(), answer: Self.missing, status: 404).product(barcode: "0000000000017")
        XCTAssertNil(found)
    }

    func testAtMostFifteenReadsAMinuteEvenAcrossRestarts() async throws {
        let wire = Wire()
        let file = temporaryFile()
        for number in 0..<15 {
            let one = lookup(wire, file: file, answer: Self.missing, status: 404)
            _ = try await one.product(barcode: "000000000\(1000 + number)")
        }
        let next = lookup(wire, file: file, answer: Self.missing, status: 404)
        do {
            _ = try await next.product(barcode: "0000000002000")
            XCTFail("A sixteenth read within a minute was sent")
        } catch { XCTAssertEqual(error as? BarcodeError, .tooManyReads) }
        XCTAssertEqual(wire.requests.count, 15)

        wire.time += 60
        _ = try await next.product(barcode: "0000000002000")
        XCTAssertEqual(wire.requests.count, 16)
    }

    func testOnlyDigitsAreSent() async throws {
        let wire = Wire()
        do {
            _ = try await lookup(wire, answer: Self.cola).product(barcode: "54490000/../1")
            XCTFail("Accepted a barcode that is not digits")
        } catch { XCTAssertEqual(error as? BarcodeError, .notABarcode) }
        XCTAssertEqual(wire.requests.count, 0)
    }
}
