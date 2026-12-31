import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

struct Reading: Codable, Equatable, Identifiable {
    var id = UUID()
    var time = Date()
    /// The sentence that started the meal. Without it and without a barcode this is a photo,
    /// stored beside the queue under the reading's id.
    var words: String?
    var barcode: String?
    /// Words said about a meal that Hermes has not read yet.
    var notes: [String]?
    /// The person's edits to the draft.
    var plate: Plate?
    /// The logged meal that this new reading of its photo would replace.
    var replaces: UUID?
    var foods: [Food]?
    var problem: String?
    var failed = false
    /// Foods a host offered and the person took up: neither words nor a photo.
    var offered: Bool?

    var waiting: Bool { foods == nil && !failed }
    var isPhoto: Bool { words == nil && barcode == nil && offered == nil }
    var said: [String] { (words.map { [$0] } ?? []) + (notes ?? []) }

    /// The person's draft, or else the foods Hermes listed, counted from the tables. The dial
    /// starts at all and only their words move it.
    func plate(table: FoodTable, memory: FoodMemory, known: [FoodFacts]) -> Plate? {
        if let plate { return plate }
        guard let foods else { return nil }
        return Plate(items: foods.map { table.item($0, memory: memory, known: known) },
                     share: said.compactMap { Said.share($0).share }.last ?? 1)
    }

    var eaten: Date {
        said.compactMap { Said.time($0, now: time) }.last ?? time
    }
}

/// Photos and sentences are on disk before anything reads them, and leave only when removed.
@MainActor @Observable
final class ReadingQueue {
    private(set) var readings: [Reading] = []
    private let folder: URL
    private var running = false
    private var file: URL { folder.appendingPathComponent("queue.json") }

    init(folder: URL) throws {
        var folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        self.folder = folder
        // An unreadable queue throws, so that it is never overwritten by an empty one.
        if FileManager.default.fileExists(atPath: file.path) {
            readings = try JSONDecoder().decode([Reading].self, from: Data(contentsOf: file))
        }
    }

    func photo(_ reading: Reading) -> URL { folder.appendingPathComponent(reading.id.uuidString + ".jpg") }

    @discardableResult
    func add(words: String) throws -> UUID {
        try append(Reading(words: words))
    }

    /// The photo and its time are on disk before anything reads it.
    @discardableResult
    func add(photo data: Data, replaces: UUID? = nil) throws -> UUID {
        let reading = Reading(replaces: replaces)
        try smallJPEG(data).write(to: photo(reading), options: .atomic)
        return try append(reading)
    }

    /// A barcode's product needs no reading by Hermes.
    @discardableResult
    func add(barcode: String, item: MealItem) throws -> UUID {
        try append(Reading(barcode: barcode, plate: Plate(items: [item]), foods: []))
    }

    @discardableResult
    func add(offered items: [MealItem], time: Date) throws -> UUID {
        try append(Reading(time: time, plate: Plate(items: items), foods: [], offered: true))
    }

    func remove(_ reading: Reading) throws {
        readings.removeAll { $0.id == reading.id }
        try save()
        if reading.isPhoto { try FileManager.default.removeItem(at: photo(reading)) }
    }

    /// Puts a removed draft back.
    func restore(_ reading: Reading, photo data: Data?) throws {
        guard !readings.contains(where: { $0.id == reading.id }) else { return }
        try data?.write(to: photo(reading), options: .atomic)
        try append(reading)
    }

    func keep(_ plate: Plate, for id: UUID) throws {
        try update(id) { $0.plate = plate }
    }

    func note(_ words: String, for id: UUID) throws {
        try update(id) { $0.notes = ($0.notes ?? []) + [words] }
    }

    func retry(_ reading: Reading) throws {
        try update(reading.id) { $0.failed = false; $0.problem = nil }
    }

    func readWaiting(with reader: MealReader) async throws {
        guard !running else { return }
        running = true
        defer { running = false }
        var tried: Set<UUID> = []
        while !Task.isCancelled, let next = readings.first(where: { $0.waiting && !tried.contains($0.id) }) {
            tried.insert(next.id)
            do {
                let input = try next.words.map { MealInput.words(spoken($0)) } ?? .photo(Data(contentsOf: photo(next)))
                var foods = try await reader.read(input)
                var done = 0
                // Words can arrive while Hermes is still reading, so the list is read again each turn.
                while let notes = readings.first(where: { $0.id == next.id })?.notes, done < notes.count {
                    let note = notes[done]
                    done += 1
                    foods.removeAll { food in Said.leftOut(note).contains { Said.sameName(food.name, $0) } }
                    if Said.share(note).rest.isEmpty { continue }
                    for said in try await reader.read(.words(spoken(note))) {
                        if let index = foods.firstIndex(where: { Said.sameName($0.name, said.name) }) { foods[index].grams = said.grams }
                        else { foods.append(said) }
                    }
                }
                try update(next.id) { $0.foods = foods; $0.problem = nil }
            } catch let error as ReaderError {
                try update(next.id) { $0.problem = error.errorDescription; $0.failed = !error.canWait }
                // A slow or unusable answer concerns this meal; anything else would fail for the next one too.
                if error != .timedOut && error != .badAnswer { return }
            }
        }
    }

    private func spoken(_ words: String) -> String {
        let rest = Said.share(words).rest
        return rest.isEmpty ? words : rest
    }

    @discardableResult
    private func append(_ reading: Reading) throws -> UUID {
        readings.append(reading)
        do { try save() } catch {
            readings.removeLast()
            throw error
        }
        return reading.id
    }

    private func update(_ id: UUID, _ edit: (inout Reading) -> Void) throws {
        // The person may have removed it while Hermes was reading.
        guard let index = readings.firstIndex(where: { $0.id == id }) else { return }
        edit(&readings[index])
        try save()
    }

    private func save() throws {
        try JSONEncoder().encode(readings).write(to: file, options: .atomic)
    }
}

/// About 2,048 pixels keeps a request well under Hermes's size limit. Re-encoding also drops
/// the photo's location and other metadata.
func smallJPEG(_ data: Data) throws -> Data {
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceCreateThumbnailWithTransform: true,
                   kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary
    let output = NSMutableData()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
          let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileReadCorruptFile) }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
}
