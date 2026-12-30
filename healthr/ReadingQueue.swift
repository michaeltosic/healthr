import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

struct Reading: Codable, Equatable, Identifiable {
    var id = UUID()
    var time = Date()
    /// Nil means a photo, stored beside the queue under the reading's id.
    var words: String?
    var foods: [Food]?
    var problem: String?
    var failed = false

    var waiting: Bool { foods == nil && !failed }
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

    func add(words: String) throws {
        try append(Reading(words: words))
    }

    func add(photo data: Data) throws {
        let reading = Reading()
        try smallJPEG(data).write(to: photo(reading), options: .atomic)
        try append(reading)
    }

    func remove(_ reading: Reading) throws {
        readings.removeAll { $0.id == reading.id }
        try save()
        if reading.words == nil { try FileManager.default.removeItem(at: photo(reading)) }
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
                let input = try next.words.map(MealInput.words) ?? .photo(Data(contentsOf: photo(next)))
                let foods = try await reader.read(input)
                try update(next.id) { $0.foods = foods; $0.problem = nil }
            } catch let error as ReaderError {
                try update(next.id) { $0.problem = error.errorDescription; $0.failed = !error.canWait }
                // A slow or unusable answer concerns this meal; anything else would fail for the next one too.
                if error != .timedOut && error != .badAnswer { return }
            }
        }
    }

    private func append(_ reading: Reading) throws {
        readings.append(reading)
        do { try save() } catch {
            readings.removeLast()
            throw error
        }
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
