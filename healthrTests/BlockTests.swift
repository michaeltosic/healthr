import XCTest
@testable import healthr

/// Intents are those of the task "make any block of Home a widget": a fixed list of English sentences gives the
/// expected descriptions with a host, the same sentences without a host lead to the list of parts, a change on
/// Home reaches the widgets, a removed goal band can be undone, and widgets show the last known value while the
/// iPhone is locked.
@MainActor
final class BlockTests: XCTestCase {
    /// Each sentence, the card a host answers with, and the block the app must draw from it.
    private let sentences: [(words: String, card: String, block: BlockShape)] = [
        ("Show my protein as a gauge", #""parts":["gauge:protein"],"size":1"#,
         BlockShape(parts: [Part(.gauge, .protein)], size: 1)),
        ("Add a widget with the protein I have left", #""parts":["left:protein"],"size":1"#,
         BlockShape(parts: [Part(.left, .protein)], size: 1)),
        ("Put my weight trend on Home", #""number":"weight","face":"trend","size":2"#,
         BlockShape(number: .weight, face: "trend", size: 2)),
        ("A pareto of my sleep on Home", #""number":"sleep","face":"pareto","size":2"#,
         BlockShape(number: .sleep, face: "pareto", size: 2)),
        ("Make a block with my last meal photos", #""parts":["photos"],"size":2"#,
         BlockShape(parts: [Part(.photos)], size: 2)),
        ("Show my steps as a line", #""parts":["line:steps"],"size":2"#,
         BlockShape(parts: [Part(.line, .steps)], size: 2)),
        ("Widget with calories left and a gauge", #""parts":["gauge:kcal","left:kcal"],"size":1"#,
         BlockShape(parts: [Part(.gauge, .kcal), Part(.left, .kcal)], size: 1)),
        ("Put my goal on Home", #""parts":["goal"],"size":2"#, BlockShape(parts: [Part(.goal)], size: 2)),
        ("A block with my protein today", #""number":"protein","face":"today","size":1"#,
         BlockShape(number: .protein, face: "today", size: 1)),
    ]
    private let noPart = "Widget for my blood pressure"

    private func meals(_ host: MadeUpHost?) -> Meals {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        return Meals(support: url, saved: { host.map { _ in (URL(string: "made-up://host")!, "made-up") } },
                     savedStore: { nil }, reach: { reader in
                         var reader = reader
                         if let host {
                             reader.send = { try await host.send($0) }
                             reader.lines = { try await host.lines($0) }
                         }
                         return reader
                     })
    }

    func testWithAHostEachSentenceGivesItsBlock() async throws {
        let replies = sentences.map { MadeUpHost.Reply.answer(#"Here. {"card":{"kind":"block",\#($0.card),"why":"Asked."}}"#) }
        let meals = meals(MadeUpHost(replies + [.answer(#"I cannot show that. {"nopart":true}"#)]))
        for sentence in sentences {
            XCTAssertTrue(Spoken.asksForBlock(sentence.words), sentence.words)
            _ = await meals.host.ask(sentence.words)?.value
            XCTAssertEqual(meals.host.talk.card?.block, sentence.block, sentence.words)
        }
        _ = await meals.host.ask(noPart)?.value
        // The card already waiting stays; no other block is offered.
        XCTAssertEqual(meals.host.talk.card?.block, sentences.last?.block)
        XCTAssertEqual(meals.host.noParts, 1)
        XCTAssertEqual(meals.host.talk.turns.last?.text, HostChat.noPart)
    }

    /// Home opens the list of parts for a sentence that asks for a block while no host is there.
    func testWithoutAHostEachSentenceLeadsToTheParts() {
        let alone = meals(nil)
        alone.host.choose(HostChoice(none: true))
        XCTAssertFalse(alone.host.there)
        for words in sentences.map(\.words) + [noPart] { XCTAssertTrue(Spoken.asksForBlock(words), words) }
        for words in ["2 eggs and a slice of toast", "A bowl of porridge with a banana", "I had a chocolate bar"] {
            XCTAssertFalse(Spoken.asksForBlock(words), words)
        }
    }

    /// "An invalid description is refused": the same rules the store applies to agents.
    func testOnlyABlockThatCanBeDrawnIsValid() throws {
        func shape(_ json: String) throws -> BlockShape { try JSONDecoder().decode(BlockShape.self, from: Data(json.utf8)) }
        for sentence in sentences { XCTAssertTrue(sentence.block.isValid, sentence.words) }
        for bad in [
            #"{"face":"parts","size":1,"parts":[]}"#,
            #"{"face":"parts","size":2,"parts":["photos","photos","photos","photos"]}"#,
            #"{"face":"parts","size":1,"parts":["gauge:protein","left:kcal","photos"]}"#,
            #"{"face":"parts","size":1,"parts":["gauge:weight"]}"#,
            #"{"face":"parts","size":2,"parts":["goal","photos"]}"#,
            #"{"face":"parts","size":1,"parts":["dial:protein"]}"#,
            #"{"face":"parts","size":1,"parts":["note:"]}"#,
            #"{"number":"mood","face":"today","size":1}"#,
            #"{"number":"steps","face":"today","size":3}"#,
            #"{"number":"steps","face":"today","size":1,"parts":["photos"]}"#,
        ] { XCTAssertFalse(try shape(bad).isValid, bad) }
    }

    /// The task "Show whole labels in the small Pareto widget": no weekday is cut off, also at larger text sizes.
    /// The widths are those of "Wed" and "May" in the labels' font, beside the room inside a widget.
    func testBarLabelsTakeAsManyLinesAsTheyNeed() {
        XCTAssertEqual(labelLines(7, widest: 23.3, in: 126), 2, "small widget, default text")
        XCTAssertEqual(labelLines(7, widest: 27.1, in: 109), 2, "smallest widget, largest text")
        XCTAssertEqual(labelLines(7, widest: 27.1, in: 306), 1, "medium widget, largest text")
        XCTAssertEqual(labelLines(12, widest: 25.1, in: 126), 3, "a year of months")
        XCTAssertEqual(labelLines(1, widest: 23.3, in: 126), 1, "one bar")
    }

    func testARemovedGoalBandStaysRemovedUntilUndone() {
        var store = LocalStore()
        store.update { $0.editHome { $0.removeAll { $0.isGoal } } }
        XCTAssertEqual(store.snapshot.home, Array(Snapshot.firstHome.dropFirst()))
        XCTAssertFalse(WidgetData(figures(store.snapshot), previous: nil).figures().snapshot.home.contains(where: \.isGoal))
        store.undo()
        XCTAssertEqual(store.snapshot.home.first, Block.goal)
    }

    func testAHomeSavedBeforeTheGoalBandWasABlockShowsItFirst() {
        var snapshot = Snapshot()
        snapshot.blocks = [Snapshot.firstHome[2]]
        snapshot.homeSet = true
        XCTAssertEqual(snapshot.home, [Block.goal, Snapshot.firstHome[2]])
    }

    private func figures(_ snapshot: Snapshot, steps: DayValues = [:], complete: Bool = true) -> Figures {
        Figures(health: HealthDays(steps: steps), reads: [.steps], snapshot: snapshot, complete: complete, real: true)
    }

    func testAChangeOnHomeReachesTheWidgetsAndTheDiarysWordsDoNot() throws {
        var store = LocalStore()
        store.log(Plate(items: [MealItem(name: "rice", grams: 180)]), areaID: Meals.food, makerID: Meals.person,
                  time: Date(), words: "rice at my desk")
        store.update { $0.editHome { $0[1].face = "trend" } }
        let written = try JSONEncoder().encode(WidgetData(figures(store.snapshot), previous: nil))
        let read = try JSONDecoder().decode(WidgetData.self, from: written).figures()
        XCTAssertEqual(read.snapshot.home, store.snapshot.home)
        XCTAssertEqual(read.snapshot.home[1].face, "trend")
        XCTAssertEqual(read.snapshot.meals(on: Date(), calendar: .current).count, 1)
        XCTAssertFalse(String(decoding: written, as: UTF8.self).contains("desk"))
    }

    func testWhileAppleHealthCannotBeReadTheWidgetsKeepTheLastValues() {
        let day = "2027-01-04"
        let first = WidgetData(figures(Snapshot(), steps: [day: 8200]), previous: nil)
        XCTAssertEqual(WidgetData(figures(Snapshot(), complete: false), previous: first).health.steps, [day: 8200])
        XCTAssertEqual(WidgetData(figures(Snapshot(), steps: [day: 9100]), previous: first).health.steps, [day: 9100])
    }
}
