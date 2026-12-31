import Foundation

enum BarcodeError: Error, Equatable {
    case notABarcode
    case tooManyReads
    case unreadableAnswer(status: Int)
}

/// Looks barcodes up in Open Food Facts and keeps every product it finds for offline use.
actor ProductLookup {
    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)

    private struct Cache: Codable {
        var products: [String: FoodFacts] = [:]
        /// Kept with the products so that restarting the app does not reset the limit.
        var reads: [Date] = []
    }

    private let file: URL
    private let send: Send
    private let now: @Sendable () -> Date

    init(file: URL,
         now: @escaping @Sendable () -> Date = { Date() },
         send: @escaping Send = { request in
             let (data, response) = try await URLSession.shared.data(for: request)
             return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
         }) {
        self.file = file
        self.now = now
        self.send = send
    }

    /// Products already found, for `FoodTable.match(_:memory:known:)`.
    func kept() throws -> [FoodFacts] { Array(try load().products.values) }

    /// nil when Open Food Facts has no countable product for the barcode.
    func product(barcode: String) async throws -> FoodFacts? {
        guard (8...14).contains(barcode.count), barcode.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw BarcodeError.notABarcode
        }
        var cache = try load()
        if let food = cache.products[barcode] { return food }

        let time = now()
        cache.reads = cache.reads.filter { abs(time.timeIntervalSince($0)) < 60 }
        // Open Food Facts bans addresses that read more than this.
        guard cache.reads.count < 15 else { throw BarcodeError.tooManyReads }
        cache.reads.append(time)
        try save(cache)

        var address = URLComponents()
        address.scheme = "https"
        address.host = "world.openfoodfacts.org"
        address.path = "/api/v3.4/product/\(barcode).json"
        address.queryItems = [URLQueryItem(name: "fields", value: "code,product_name,product_name_en,nutriments")]
        var request = URLRequest(url: address.url!)
        // Open Food Facts asks for a contact, which is the public repository and never a person's address.
        request.setValue("healthr/1.0 (https://github.com/michaeltosic/healthr)", forHTTPHeaderField: "User-Agent")
        let (data, status) = try await send(request)

        if status == 404 { return nil }
        guard status == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data),
              let product = answer.product else {
            throw BarcodeError.unreadableAnswer(status: status)
        }
        guard let values = product.nutriments, let kcal = values.kcal else { return nil }
        let name = [product.product_name_en, product.product_name]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let food = FoodFacts(id: barcode, name: name ?? barcode, per100g: Nutrients(
            kcal: kcal, protein: values.protein, carbs: values.carbs,
            fat: values.fat, sugar: values.sugar, fiber: values.fiber))
        // Read again: other lookups ran while this one waited.
        var latest = try load()
        latest.products[barcode] = food
        try save(latest)
        return food
    }

    private func load() throws -> Cache {
        guard FileManager.default.fileExists(atPath: file.path) else { return Cache() }
        return try JSONDecoder().decode(Cache.self, from: Data(contentsOf: file))
    }

    private func save(_ cache: Cache) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(cache).write(to: file, options: .atomic)
    }

    private struct Answer: Decodable {
        var product: Product?
    }

    private struct Product: Decodable {
        var product_name: String?
        var product_name_en: String?
        var nutriments: Values?
    }

    /// Open Food Facts sends some numbers as text. Its estimates are a separate object, not read here.
    private struct Values: Decodable {
        var kcal, protein, carbs, fat, sugar, fiber: Double?

        private enum Key: String, CodingKey {
            case kcal = "energy-kcal_100g", protein = "proteins_100g", carbs = "carbohydrates_100g"
            case fat = "fat_100g", sugar = "sugars_100g", fiber = "fiber_100g"
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Key.self)
            func number(_ key: Key) -> Double? {
                let value = (try? values.decode(Double.self, forKey: key))
                    ?? (try? values.decode(String.self, forKey: key)).flatMap(Double.init)
                return value.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            }
            kcal = number(.kcal)
            protein = number(.protein)
            carbs = number(.carbs)
            fat = number(.fat)
            sugar = number(.sugar)
            fiber = number(.fiber)
        }
    }
}
