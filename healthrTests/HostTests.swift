import XCTest
@testable import healthr

/// Intents are those of the task "let the app talk with a host in Hermes and answer its cards":
/// a streamed answer, a card answered in words and undone, a refused bad draft, a lost connection,
/// and a key that stays in the Keychain and reaches no log. The iPhone has no home store here.
@MainActor
final class HostTests: XCTestCase {
    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        return url
    }

    /// An app connected to the made-up host, with one logged lunch. Only the sample food table is absent.
    private func connected(_ host: MadeUpHost, key: String = "made-up", support: URL? = nil) throws -> Meals {
        let meals = Meals(support: support ?? folder(), saved: { (URL(string: "made-up://host")!, key) }, savedStore: { nil },
                          reach: { reader in
                              var reader = reader
                              reader.send = { try await host.send($0) }
                              reader.lines = { try await host.lines($0) }
                              reader.timeLimit = .milliseconds(300)
                              return reader
                          })
        let lunch = Plate(items: [MealItem(name: "chicken breast", grams: 150), MealItem(name: "rice", grams: 180)])
        XCTAssertTrue(meals.save { $0.log(lunch, areaID: Meals.food, makerID: Meals.person, time: Date()) })
        return meals
    }

    private func lunch(_ meals: Meals) throws -> Entry {
        try XCTUnwrap(meals.store?.snapshot.entries.first { $0.kind == "meal" })
    }

    private func grams(_ meals: Meals) throws -> [Int] {
        try XCTUnwrap(lunch(meals).meal?.last?.plate.items.map(\.grams))
    }

    private let correction = #"I had your rice too low. {"card":{"kind":"correct","meal":1,"foods":[{"name":"chicken breast","grams":150},{"name":"rice","grams":250}],"why":"You usually eat more."}}"#

    private func ask(_ words: String, _ meals: Meals) async {
        _ = await meals.host.ask(words)?.value
    }

    func testAnAnswerIsShownAsItIsWritten() async throws {
        let seen = Seen()
        let host = MadeUpHost([.answer("Protein is short today. Lunch had the most of it.")])
        let text = try await host.reader().talk(session: "talk", system: "s", history: [], words: "How is my protein?") {
            await seen.add($0)
        }
        XCTAssertEqual(text, "Protein is short today. Lunch had the most of it.")
        let steps = await seen.steps
        XCTAssertEqual(steps.first, "Protein is s")
        XCTAssertEqual(steps.count, 5)
        let requests = await host.requests
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-Hermes-Session-Id"), "talk")
    }

    func testAPersonHasOneConversationWhichIsKeptAndNotDeleted() async throws {
        let support = folder()
        let host = MadeUpHost([.answer("You had one meal."), .answer("It was lunch.")])
        let meals = try connected(host, support: support)
        await ask("What did I eat?", meals)
        await ask("Which meal?", meals)
        let requests = await host.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "POST"])
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-Hermes-Session-Id"),
                       requests[1].value(forHTTPHeaderField: "X-Hermes-Session-Id"))
        let again = try connected(MadeUpHost(), support: support)
        XCTAssertEqual(again.host.talk.turns.map(\.text), ["What did I eat?", "You had one meal.", "Which meal?", "It was lunch."])
    }

    func testACardAnsweredInWordsChangesTheMealAndIsUndone() async throws {
        let host = MadeUpHost([.answer(correction)])
        let meals = try connected(host)
        await ask("Is my lunch right?", meals)
        XCTAssertEqual(meals.host.talk.turns.last?.text, "I had your rice too low.")
        XCTAssertEqual(try grams(meals), [150, 180])

        XCTAssertNil(meals.host.answer("Yes, please"))
        XCTAssertEqual(try grams(meals), [150, 250])
        XCTAssertEqual(try lunch(meals).meal?.last?.by, "Hermes")
        XCTAssertNil(meals.host.talk.card)
        meals.host.undo()
        XCTAssertEqual(try grams(meals), [150, 180])
        XCTAssertNil(meals.host.talk.done)
        let posts = await host.requests.count
        XCTAssertEqual(posts, 1)
    }

    func testOtherWordsGoToTheHostAndChangeNothingWithoutAPress() async throws {
        let revised = correction.replacingOccurrences(of: "250", with: "220")
        let host = MadeUpHost([.answer(correction), .answer(revised)])
        let meals = try connected(host)
        await ask("Is my lunch right?", meals)
        XCTAssertNil(meals.host.answer("yes but only 220 grams of rice"))
        while meals.host.writing != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(try grams(meals), [150, 180])
        XCTAssertEqual(meals.host.talk.card?.after?.items.map(\.grams), [150, 220])
    }

    func testAMealChangedSinceTheCardIsLeftAsItIs() async throws {
        let meals = try connected(MadeUpHost([.answer(correction)]))
        await ask("Is my lunch right?", meals)
        let id = try lunch(meals).id
        meals.save { $0.change(id, to: Plate(items: [MealItem(name: "rice", grams: 90)]), makerID: Meals.person) }
        meals.host.accept()
        XCTAssertEqual(try grams(meals), [90])
        XCTAssertEqual(meals.host.problem, "That meal has changed since, so nothing was changed.")
    }

    /// Bug: two local models copied a card shape from the app's instructions without the "card" key
    /// around it, and every offer was refused.
    func testACardSentWithoutItsWrapperIsStillOfferedAndNothingChangesYet() async throws {
        let bare = #"{"kind":"correct","meal":1,"foods":[{"name":"chicken breast","grams":150},{"name":"rice","grams":250}],"why":"You said so."}"#
        let meals = try connected(MadeUpHost([.answer("Here it is. " + bare)]))
        await ask("My rice was 250 g.", meals)
        XCTAssertEqual(meals.host.talk.card?.after?.items.map(\.grams), [150, 250])
        XCTAssertNil(meals.host.problem)
        XCTAssertEqual(try grams(meals), [150, 180])
    }

    func testABadDraftIsRefusedWholeAndNothingIsLogged() async throws {
        let bad = [
            #"{"card":{"kind":"meal","foods":[{"name":"cake","grams":-90}],"why":"A guess."}}"#,
            #"{"card":{"kind":"correct","meal":7,"foods":[{"name":"rice","grams":90}]}}"#,
            #"{"card":{"kind":"correct","meal":1,"foods":[{"name":"rice","grams":90}],"delete":true}}"#,
            #"{"card":{"kind":"block","number":"mood","face":"today","size":1}}"#,
            #"{"card":{"kind":"block","parts":["gauge:weight"],"size":1}}"#,
            #"{"goal":{"kcal":1800,"protein":300,"carbs":300,"fat":90}}"#,
            #"{"followups":["One","Two","Three","Four"],"card":{"kind":"suggest","title":"Eat"}}"#,
            #"{"card":{"kind":"meal","foods":[{"name":"cake","grams":90}]}"#,
        ]
        let meals = try connected(MadeUpHost(bad.map { .answer("Here. " + $0) }))
        for form in bad {
            await ask("Anything?", meals)
            XCTAssertEqual(meals.host.problem, HostChat.refused, form)
            XCTAssertNil(meals.host.talk.card, form)
            XCTAssertEqual(meals.host.talk.turns.last?.text, "Here.", form)
        }
        XCTAssertEqual(meals.store?.snapshot.entries.count, 1)
        XCTAssertEqual(meals.queue?.readings.count, 0)
    }

    func testAMissedMealBecomesADraftThePersonStillLogs() async throws {
        let meals = try connected(MadeUpHost([.answer(
            #"Did something go unlogged? {"card":{"kind":"meal","foods":[{"name":"apple","grams":130}],"why":"You often do."}}"#)]))
        await ask("Did I miss something?", meals)
        let draft = try XCTUnwrap(meals.host.accept())
        let reading = try XCTUnwrap(meals.queue?.readings.first { $0.id == draft })
        XCTAssertEqual(reading.plate?.items.map(\.name), ["apple"])
        XCTAssertFalse(reading.waiting)
        XCTAssertFalse(reading.isPhoto)
        XCTAssertEqual(meals.store?.snapshot.entries.count, 1)
    }

    func testABlockIsPutOnHomeOnYesAndTakenOffByUndo() async throws {
        let meals = try connected(MadeUpHost([.answer(
            #"Here. {"card":{"kind":"block","number":"protein","face":"trend","size":2,"why":"Days."}}"#)]))
        let before = meals.store?.snapshot.home
        await ask("Show a protein block", meals)
        XCTAssertEqual(meals.store?.snapshot.home, before)
        meals.host.accept()
        XCTAssertEqual(meals.store?.snapshot.home.first?.by, "Hermes")
        XCTAssertEqual(meals.store?.snapshot.home.first?.face, "trend")
        meals.host.undo()
        XCTAssertEqual(meals.store?.snapshot.home, before)
    }

    func testAGoalSentenceComesBackAsACheckedSplit() async throws {
        let meals = try connected(MadeUpHost([.answer(
            #"A little lower. {"goal":{"kcal":1850,"protein":130,"carbs":190,"fat":60}}"#)]))
        let split = await meals.host.proposeGoal("I want to lose some weight")
        XCTAssertEqual(split, Macros(kcal: 1850, protein: 130, carbs: 190, fat: 60))
        XCTAssertNil(meals.store?.snapshot.goal(on: Date()))
    }

    func testALostConnectionKeepsWhatArrivedAppliesNothingAndCanBeAskedAgain() async throws {
        let host = MadeUpHost([.cut(#"Your rice was low. {"card":{"kind":"correct","meal":1,"#), .answer("All good.")])
        let meals = try connected(host)
        await ask("Is my lunch right?", meals)
        XCTAssertEqual(meals.host.problem, "The connection to Hermes was lost.")
        XCTAssertEqual(meals.host.talk.turns.map(\.text), ["Is my lunch right?", "Your rice was low."])
        XCTAssertNil(meals.host.talk.card)
        XCTAssertNil(meals.host.writing)
        meals.host.askAgain()
        while meals.host.writing != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(meals.host.talk.turns.map(\.text), ["Is my lunch right?", "All good."])
    }

    func testAStreamThatStopsBeforeItsEndIsALostConnection() async {
        var reader = MadeUpHost().reader()
        reader.lines = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             AsyncThrowingStream { continuation in
                 continuation.yield(#"data: {"choices":[{"delta":{"content":"Your rice was"}}]}"#)
                 continuation.finish()
             })
        }
        do {
            _ = try await reader.talk(session: "talk", system: "s", history: [], words: "Hello?") { _ in }
            XCTFail("Half an answer passed for a whole one.")
        } catch { XCTAssertEqual(error as? ReaderError, .lost) }
    }

    func testASilentHostEndsAsTooSlow() async throws {
        let meals = try connected(MadeUpHost([.silent]))
        await ask("How am I doing?", meals)
        XCTAssertEqual(meals.host.problem, "Hermes took too long to answer.")
        XCTAssertNil(meals.host.writing)
    }

    func testAHostThatDoesNotStreamStillAnswers() async throws {
        var reader = MadeUpHost().reader()
        reader.lines = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             AsyncThrowingStream { continuation in
                 for line in [#"{"choices":[{"message":"#, #"{"role":"assistant","content":"One whole answer."}}]}"#] {
                     continuation.yield(line)
                 }
                 continuation.finish()
             })
        }
        let text = try await reader.talk(session: "talk", system: "s", history: [], words: "Hello?") { _ in }
        XCTAssertEqual(text, "One whole answer.")
    }

    func testWithoutAHostNothingIsSent() async throws {
        let host = MadeUpHost()
        let meals = try connected(host)
        meals.host.choose(HostChoice(none: true))
        XCTAssertNil(meals.host.ask("How am I doing?"))
        await meals.host.checkIn()
        let split = await meals.host.proposeGoal("I want to lose some weight")
        XCTAssertNil(split)
        XCTAssertEqual(meals.host.talk.turns.last?.text, HostChat.needsHost)
        let requests = await host.requests
        XCTAssertEqual(requests.count, 0)
    }

    func testACheckInOffersOneCardAndNeverOneTurnedDownBefore() async throws {
        let card = #"{"card":{"kind":"suggest","title":"Skyr before 4?","why":"Short on protein."}}"#
        let host = MadeUpHost([.answer(card), .answer(card)])
        let meals = try connected(host)
        await meals.host.checkIn()
        XCTAssertEqual(meals.host.talk.card?.title, "Skyr before 4?")
        XCTAssertEqual(meals.host.talk.turns, [])
        meals.host.decline()
        let id = try lunch(meals).id
        meals.save { $0.change(id, to: Plate(items: [MealItem(name: "rice", grams: 90)]), makerID: Meals.person) }
        await meals.host.checkIn(now: Date().addingTimeInterval(601))
        XCTAssertNil(meals.host.talk.card)
        // It was asked again, and the same card was turned away.
        let posts = await host.requests.filter { $0.httpMethod == "POST" }.count
        XCTAssertEqual(posts, 2)
    }

    func testTheKeyIsOnlyInTheAuthorizationHeader() async throws {
        let support = folder()
        // Made up, and unlike anything else the app writes.
        let key = "hermes-key-9f3c2a7e51"
        let host = MadeUpHost([.answer(correction), .status(401), .cut("Half")])
        let meals = try connected(host, key: key, support: support)
        await ask("Is my lunch right?", meals)
        meals.host.accept()
        await ask("And now?", meals)
        let refusedProblem = meals.host.problem
        await ask("Still?", meals)
        await meals.host.checkIn(now: Date().addingTimeInterval(601))

        let requests = await host.requests
        XCTAssertGreaterThanOrEqual(requests.count, 3)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + key)
            XCTAssertFalse(request.url!.absoluteString.contains(key))
            XCTAssertFalse(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains(key))
        }
        XCTAssertEqual(refusedProblem, ReaderError.wrongKey.errorDescription)
        XCTAssertFalse(meals.host.problem?.contains(key) == true)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: support, includingPropertiesForKeys: nil))
        var read = 0
        for case let file as URL in files.allObjects where !file.hasDirectoryPath {
            read += 1
            XCTAssertNil(try Data(contentsOf: file).range(of: Data(key.utf8)), file.lastPathComponent)
        }
        XCTAssertGreaterThan(read, 1)
    }
}

private actor Seen {
    var steps: [String] = []
    func add(_ text: String) { steps.append(text) }
}
