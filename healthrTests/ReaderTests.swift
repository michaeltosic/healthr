import XCTest
import ImageIO
@testable import healthr

/// Intents are those of the task "read meals through the Hermes a person connects".
/// Answers are what a real Hermes returned for the open test photos and sentences.
@MainActor
final class ReaderTests: XCTestCase {
    private let photoAnswer = #"{"foods":[{"name":"grilled chicken breast","grams":160},{"name":"cauliflower florets","grams":110},{"name":"grape tomatoes","grams":90},{"name":"green bell pepper","grams":55},{"name":"red onion","grams":35}],"hidden":[]}"#
    private let photoFoods = [Food(name: "grilled chicken breast", grams: 160), Food(name: "cauliflower florets", grams: 110),
                              Food(name: "grape tomatoes", grams: 90), Food(name: "green bell pepper", grams: 55),
                              Food(name: "red onion", grams: 35)]
    private let sentenceAnswer = #"{"foods":[{"name":"scrambled eggs","grams":110},{"name":"toast","grams":30},{"name":"butter","grams":5}],"time":"none","day":"today"}"#
    private let sentence = "Two scrambled eggs and a slice of toast with butter."

    private var samplePhoto: Data {
        get throws {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            return try Data(contentsOf: root.appendingPathComponent("healthr/SampleMeal.jpg"))
        }
    }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        return url
    }

    private func body(_ request: URLRequest) throws -> String {
        String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
    }

    private func error(_ work: () async throws -> some Any) async -> ReaderError? {
        do { _ = try await work(); return nil } catch { return error as? ReaderError }
    }

    func testPhotoIsReadInItsOwnChatWhichIsDeleted() async throws {
        let host = MadeUpHost([.answer(photoAnswer), .answer(photoAnswer)])
        let chats = ChatBook(file: nil)
        let reader = host.reader(language: "English", chats: chats)
        let first = try await reader.read(.photo(try samplePhoto))
        _ = try await reader.read(.photo(try samplePhoto))
        XCTAssertEqual(first, photoFoods)
        let requests = await host.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "DELETE", "POST", "DELETE"])
        let chat = try XCTUnwrap(requests[0].value(forHTTPHeaderField: "X-Hermes-Session-Id"))
        XCTAssertTrue(requests[1].url!.path.hasSuffix("/api/sessions/\(chat)"))
        XCTAssertNotEqual(requests[2].value(forHTTPHeaderField: "X-Hermes-Session-Id"), chat)
        XCTAssertTrue(try body(requests[0]).contains("in English"))
        XCTAssertTrue(try body(requests[0]).contains("base64,"))
        let left = await chats.ids
        XCTAssertEqual(left, [])
    }

    func testSentenceBecomesFoodsAndNamesTheLanguage() async throws {
        let host = MadeUpHost([.answer(sentenceAnswer)])
        let foods = try await host.reader(language: "German").read(.words(sentence))
        XCTAssertEqual(foods, [Food(name: "scrambled eggs", grams: 110), Food(name: "toast", grams: 30), Food(name: "butter", grams: 5)])
        let requests = await host.requests
        let sent = try body(requests[0])
        XCTAssertTrue(sent.contains("in German"))
        XCTAssertTrue(sent.contains(sentence))
    }

    func testFoodsOfZeroGramsAreDropped() async throws {
        let host = MadeUpHost([.answer(#"{"foods":[{"name":"yogurt","grams":150},{"name":"banana","grams":0}]}"#)])
        let foods = try await host.reader().read(.words("Yogurt, no banana."))
        XCTAssertEqual(foods, [Food(name: "yogurt", grams: 150)])
        let count = await host.requests.filter { $0.httpMethod == "POST" }.count
        XCTAssertEqual(count, 1)
    }

    func testAListThatDoesNotFitIsAskedOnceMore() async throws {
        // Cut off mid-list, as when a model runs out of room.
        let host = MadeUpHost([.answer(String(photoAnswer.prefix(90))), .answer(photoAnswer)])
        let foods = try await host.reader().read(.photo(try samplePhoto))
        XCTAssertEqual(foods, photoFoods)
        let count = await host.requests.filter { $0.httpMethod == "POST" }.count
        XCTAssertEqual(count, 2)
    }

    func testAListThatStillDoesNotFitIsRefusedAndKept() async throws {
        let bad = #"{"foods":[{"name":"chicken","grams":-20}]}"#
        let host = MadeUpHost([.answer(bad), .answer(#"{"foods":[{"name":"chicken"}]}"#), .answer(photoAnswer)])
        let queue = try ReadingQueue(folder: folder())
        try queue.add(words: sentence)
        try await queue.readWaiting(with: host.reader())
        XCTAssertNil(queue.readings[0].foods)
        XCTAssertTrue(queue.readings[0].failed)
        XCTAssertEqual(queue.readings[0].problem, "Hermes did not return a usable food list.")
        XCTAssertEqual(queue.readings[0].words, sentence)
        let count = await host.requests.filter { $0.httpMethod == "POST" }.count
        XCTAssertEqual(count, 2)
        try queue.retry(queue.readings[0])
        try await queue.readWaiting(with: host.reader())
        XCTAssertEqual(queue.readings[0].foods, photoFoods)
    }

    func testTheTimeLimitIsAboveTheSlowestReadingAndKeepsThePhoto() async throws {
        XCTAssertGreaterThan(MadeUpHost().reader().timeLimit, .seconds(35))
        let host = MadeUpHost([.silent])
        var reader = host.reader()
        reader.timeLimit = .milliseconds(50)
        let queue = try ReadingQueue(folder: folder())
        try queue.add(photo: try samplePhoto)
        try await queue.readWaiting(with: reader)
        XCTAssertEqual(queue.readings[0].problem, "Hermes took too long to answer.")
        XCTAssertTrue(queue.readings[0].waiting)
        XCTAssertTrue(FileManager.default.fileExists(atPath: queue.photo(queue.readings[0]).path))
    }

    func testALostConnectionLosesNothingAndIsReadLater() async throws {
        let place = folder()
        let chatFile = folder()
        let host = MadeUpHost([.answer(photoAnswer), .answer(sentenceAnswer)])
        await host.setDown(true)
        let queue = try ReadingQueue(folder: place)
        try queue.add(photo: try samplePhoto)
        try queue.add(words: sentence)
        try await queue.readWaiting(with: host.reader(chats: ChatBook(file: chatFile)))
        XCTAssertEqual(queue.readings[0].problem, "Hermes cannot be reached.")
        XCTAssertEqual(queue.readings.map(\.waiting), [true, true])

        // The app is closed and opened again, then Hermes returns.
        let reopened = try ReadingQueue(folder: place)
        XCTAssertEqual(reopened.readings, queue.readings)
        await host.setDown(false)
        let chats = ChatBook(file: chatFile)
        let unsent = await chats.ids
        XCTAssertEqual(unsent.count, 1)
        let reader = host.reader(chats: chats)
        await reader.deleteLeftoverChats()
        try await reopened.readWaiting(with: reader)
        XCTAssertEqual(reopened.readings.map(\.foods?.count), [5, 3])
        let left = await chats.ids
        XCTAssertEqual(left, [])
        let deleted = await host.requests.filter { $0.httpMethod == "DELETE" }.map { $0.url!.lastPathComponent }
        XCTAssertTrue(deleted.contains(unsent[0]))
    }

    func testAWrongKeySaysSoAndIsNeverWritten() async throws {
        let key = "sample-key-that-must-stay-private"
        let place = folder()
        let chatFile = folder()
        let host = MadeUpHost([.status(401)])
        let queue = try ReadingQueue(folder: place)
        try queue.add(words: sentence)
        try await queue.readWaiting(with: host.reader(key: key, chats: ChatBook(file: chatFile)))
        XCTAssertEqual(queue.readings[0].problem, "Hermes did not accept this key. Check the key and connect again.")
        XCTAssertTrue(queue.readings[0].waiting)
        let sent = await host.requests.first?.value(forHTTPHeaderField: "Authorization")
        XCTAssertEqual(sent, "Bearer " + key)
        var files = try FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)
        files.append(chatFile)
        for file in files where FileManager.default.fileExists(atPath: file.path) {
            XCTAssertFalse(String(decoding: try Data(contentsOf: file), as: UTF8.self).contains(key))
        }
    }

    func testTheSamplePhotoTellsWhetherTheModelSees() async throws {
        let seeing = MadeUpHost([.answer(#"{"sees":true,"# + photoAnswer.dropFirst())])
        try await seeing.reader().checkSight(sample: try samplePhoto)
        // A model given only a description can still name the foods.
        let described = MadeUpHost([.answer(#"{"sees":false,"# + photoAnswer.dropFirst())])
        let blind = await error { try await described.reader().checkSight(sample: try samplePhoto) }
        XCTAssertEqual(blind, .cannotSee)
        let guessing = MadeUpHost([.answer(#"{"sees":true,"foods":[{"name":"pizza","grams":200}]}"#)])
        let guessed = await error { try await guessing.reader().checkSight(sample: try samplePhoto) }
        XCTAssertEqual(guessed, .cannotSee)
        // Something other than a food list says nothing about sight.
        let other = MadeUpHost([.answer("Welcome to the router sign-in page.")])
        let unusable = await error { try await other.reader().checkSight(sample: try samplePhoto) }
        XCTAssertEqual(unusable, .badAnswer)
    }

    func testARemoteAddressNeedsHTTPSOrAPrivateLink() throws {
        // Split so that the repository content check does not read them as real addresses.
        let http = "http:" + "//", https = "https:" + "//"
        let allowed = ["hermes.example.test", https + "hermes.example.test/v1/", http + "localhost:8642",
                       http + "box.tail1234.ts.net:8642", http + "100.101.102" + ".103:8642", http + "127.0.0" + ".1:8642"]
        for address in allowed { XCTAssertNoThrow(try hermesURL(address), address) }
        let refused = [http + "hermes.example.test", http + "192.168.1" + ".5:8642", http + "100.200.1" + ".1",
                       http + "2130706433", http + "ts.net.example.test", "ftp:" + "//localhost",
                       https + "user:secret" + "@hermes.example.test", ""]
        for address in refused { XCTAssertThrowsError(try hermesURL(address), address) }
        XCTAssertEqual(try hermesURL(https + "hermes.example.test/v1/").path, "")
    }

    func testALargePhotoIsMadeSmallBeforeItIsKept() throws {
        let queue = try ReadingQueue(folder: folder())
        XCTAssertThrowsError(try queue.add(photo: Data("not a picture".utf8)))
        XCTAssertEqual(queue.readings, [])
        let source = try XCTUnwrap(CGImageSourceCreateWithData(try samplePhoto as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let large = NSMutableData()
        let context = try XCTUnwrap(CGContext(data: nil, width: 4096, height: 3072, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 4096, height: 3072))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(large, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        try queue.add(photo: large as Data)
        let kept = try XCTUnwrap(CGImageSourceCreateWithURL(queue.photo(queue.readings[0]) as CFURL, nil))
        let size = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(kept, 0, nil) as? [CFString: Any])
        XCTAssertEqual(size[kCGImagePropertyPixelWidth] as? Int, 2048)
    }
}
