import XCTest
@testable import healthr

/// Intents are those of the task "open the host's Hermes profile in the app": only a fixed list of routes,
/// only the person's chats and none of them kept, a reply in another app's chat continuing in a copy, a model
/// picked for answers, routines paused, resumed and run, and a host without the routes.
/// The replies are readings of a throwaway Hermes v1.0.8, cut to the fields the app reads, with made-up chats.
@MainActor
final class ProfileTests: XCTestCase {
    private actor Recorded {
        /// False for a host that serves only the chat interface.
        let serves: Bool
        private(set) var requests: [URLRequest] = []

        init(serves: Bool = true) { self.serves = serves }

        private static let chats = #"""
        {"object":"list","data":[
        {"id":"20260101_tg_group","source":"telegram","user_id":"1001","title":null,"preview":"[Alex] a shared plan","last_active":1798739486.1},
        {"id":"local-b849","source":"cron","user_id":"cron-owner","title":"Evening sum","preview":"[IMPORTANT: You are running as a scheduled cron job.","last_active":1798739327.4},
        {"id":"healthr-chat-test1","source":"api_server","user_id":"api","title":"Turn one","preview":"turn one","last_active":1798739227.5},
        {"id":"healthr-4F1C","source":"api_server","user_id":"api","title":"A reading","preview":"List the foods","last_active":1798739200.0},
        {"id":"api_1798739166_c0f9b15a","source":"api_server","user_id":"api","title":"Another client","preview":"another client","last_active":1798739167.8},
        {"id":"20260101_desk","source":"desktop","user_id":null,"title":"Desktop chat","preview":"from the desktop app","last_active":1798739156.6},
        {"id":"20260101_cli","source":"cli","user_id":null,"title":"On the Mac","preview":"from the terminal","last_active":1798739156.6},
        {"id":"20260101_tg_other","source":"telegram","user_id":"2002","title":"Someone else","preview":"another person secret","last_active":1798739156.6},
        {"id":"20260101_tg_me","source":"telegram","user_id":"1001","title":"Lunch ideas","preview":"what for lunch","last_active":1798739156.6}
        ]}
        """#

        private func reply(_ request: URLRequest) -> (Int, String) {
            let path = request.url!.path
            let system = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if path == "/v1/chat/completions" {
                let text = system.contains("sees") ? #"{\"sees\":true,\"foods\":[{\"name\":\"chicken\",\"grams\":1},{\"name\":\"tomato\",\"grams\":1},{\"name\":\"onion\",\"grams\":1}]}"#
                    : system.contains("food diary entries") ? #"{\"foods\":[{\"name\":\"oats\",\"grams\":80}]}"# : "Answered."
                return (200, #"{"choices":[{"message":{"content":"\#(text)"},"finish_reason":"stop"}]}"#)
            }
            if request.httpMethod == "DELETE" { return (200, "{}") }
            if path == "/v1/models" { return (200, #"{"object":"list","data":[{"id":"hermes-agent"}]}"#) }
            guard serves else { return (404, "404: Not Found") }
            switch path {
            case "/api/sessions": return (200, Self.chats)
            case "/api/sessions/20260101_tg_me/messages", "/api/sessions/20260101_cli/messages":
                return (200, #"{"data":[{"id":1,"role":"user","content":"what for lunch"},{"id":2,"role":"assistant","content":"Soup and bread."},{"id":3,"role":"tool","content":"ran"}]}"#)
            case "/api/model/options":
                return (200, #"{"providers":[{"slug":"custom:fake","authenticated":true,"models":["fake-a","fake-b"]},{"slug":"other","authenticated":false,"models":["locked"]}],"model":"fake-a"}"#)
            case "/api/jobs":
                return (200, #"{"jobs":[{"id":"71248e85688c","name":"Evening sum","schedule_display":"0 20 * * *","enabled":false,"next_run_at":null,"last_run_at":"2026-12-31T18:48:47.658638+01:00","last_status":"ok"},{"id":"../sessions","name":"Bad","enabled":true}]}"#)
            case "/v1/skills": return (200, #"{"data":[{"name":"apple-notes","description":"Manage Apple Notes."}]}"#)
            case "/v1/toolsets": return (200, #"{"data":[{"name":"web","label":"Web Search","enabled":false,"tools":["web_search"]}]}"#)
            default: return path.hasPrefix("/api/jobs/") ? (200, #"{"job":{}}"#) : (404, "404: Not Found")
            }
        }

        func send(_ request: URLRequest) -> (Data, URLResponse) {
            requests.append(request)
            let (status, body) = reply(request)
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }

        func lines(_ request: URLRequest) -> (URLResponse, AsyncThrowingStream<String, Error>) {
            let (data, response) = send(request)
            return (response, AsyncThrowingStream { stream in
                stream.yield(String(decoding: data, as: UTF8.self))
                stream.finish()
            })
        }

        /// "GET /api/sessions" and so on, one for each request.
        var calls: [String] { requests.map { "\($0.httpMethod!) \($0.url!.path)" } }

        func bodies() throws -> [[String: Any]] {
            try requests.compactMap(\.httpBody).map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
        }
    }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        return url
    }

    private func connected(_ host: Recorded, support: URL? = nil) -> Meals {
        Meals(support: support ?? folder(), saved: { (URL(string: "made-up://host")!, "made-up") }, savedStore: { nil },
              reach: { reader in
                  var reader = reader
                  reader.send = { await host.send($0) }
                  reader.lines = { await host.lines($0) }
                  return reader
              })
    }

    private func chat(_ id: String, _ meals: Meals) throws -> HermesChat {
        try XCTUnwrap(meals.profile.chats?.first { $0.id == id })
    }

    private func pick(_ meals: Meals, telegram: String?) {
        var choice = meals.host.choice
        choice.telegram = telegram
        meals.host.choose(choice)
    }

    func testEveryCallIsOnTheList() async throws {
        let host = Recorded()
        let meals = connected(host)
        let reader = try XCTUnwrap(meals.hostReader)
        _ = await reader.listedModel()
        try await reader.checkSight(sample: Data([1]))
        _ = try await reader.read(.words("oats"))
        await reader.deleteLeftoverChats()
        _ = await meals.host.ask("How is my day?")?.value
        await meals.host.checkIn()
        await meals.host.findHidden(in: Plate(items: [MealItem(name: "oats", grams: 80)]), for: UUID())
        await meals.profile.loadProfile()
        for routine in try XCTUnwrap(meals.profile.routines) {
            for action in [RoutineAction.pause, .resume, .run] { await meals.profile.act(action, on: routine) }
        }
        await meals.profile.loadChats()
        await meals.profile.open(try chat("20260101_cli", meals))
        _ = await meals.profile.reply("And dinner?")

        let allowed = [#"POST /v1/chat/completions"#, #"GET /v1/models"#, #"DELETE /api/sessions/healthr-[0-9A-F-]{36}"#,
                       #"GET /api/sessions"#, #"GET /api/sessions/20260101_cli/messages"#, #"GET /api/model/options"#,
                       #"GET /api/jobs"#, #"POST /api/jobs/71248e85688c/(pause|resume|run)"#, #"GET /v1/skills"#,
                       #"GET /v1/toolsets"#]
        let calls = await host.calls
        for call in calls {
            XCTAssertTrue(allowed.contains { call.range(of: "^\($0)$", options: .regularExpression) != nil }, call)
        }
        // Each listed route was really called, and the job whose id reaches elsewhere never was.
        for route in allowed {
            XCTAssertTrue(calls.contains { $0.range(of: "^\(route)$", options: .regularExpression) != nil }, route)
        }
        for id in ["..", "a/b", "../jobs", "x?y", "", ".hidden"] { XCTAssertNil(HermesID(id), id) }
        let jobs = await host.requests.first { $0.url!.path == "/api/jobs" }
        XCTAssertEqual(jobs?.url?.query, "include_disabled=true")
    }

    func testOnlyThePersonsChatsAppear() async throws {
        let host = Recorded()
        let meals = connected(host)
        await meals.profile.loadChats()
        XCTAssertEqual(meals.profile.chats?.map(\.id), ["healthr-chat-test1", "20260101_desk", "20260101_cli"])
        pick(meals, telegram: "1001")
        await meals.profile.loadChats()
        XCTAssertEqual(meals.profile.chats?.map(\.id),
                       ["healthr-chat-test1", "20260101_desk", "20260101_cli", "20260101_tg_me"])
    }

    func testAChatOtherPeopleWriteInIsNotShown() async throws {
        // Hermes 1.0.8's own labels: in a shared chat, and in its Telegram mode that follows a whole group.
        for later in [#"[Alex] my own numbers"#, #"[Alex|2002]\nmy own numbers"#] {
            let host = SharedThread(later: later)
            let meals = Meals(support: folder(), saved: { (URL(string: "made-up://host")!, "made-up") },
                              savedStore: { nil }, reach: { reader in
                                  var reader = reader
                                  reader.send = { try await host.send($0) }
                                  return reader
                              })
            pick(meals, telegram: "1001")
            await meals.profile.loadChats()
            await meals.profile.open(try chat("thread", meals))
            XCTAssertEqual(meals.profile.lines, [], later)
            XCTAssertEqual(meals.profile.note, "Other people write in this chat, so it is not shown.", later)
            XCTAssertFalse(meals.profile.canReply, later)
        }
    }

    /// A thread whose first message carries no name, and a later one does.
    private actor SharedThread {
        let later: String
        init(later: String) { self.later = later }

        func send(_ request: URLRequest) throws -> (Data, URLResponse) {
            let body = request.url!.path == "/api/sessions"
                ? #"{"data":[{"id":"thread","source":"telegram","user_id":"1001","preview":"hello"}]}"#
                : #"{"data":[{"role":"user","content":"hello"},{"role":"user","content":"\#(later)"}]}"#
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    /// Intent: the person's own chats are not hidden as shared, and a chat others write in still is.
    /// The labels are what Hermes 1.0.8's own functions write for a swipe-reply, a skill command and a
    /// shared chat.
    private static let reply = "[Replying to your previous message: \"Soup and bread.\"]\n\nyes please"
    private static let skill = "[IMPORTANT: The user has invoked the \"apple-notes\" skill, indicating they want you to follow its instructions. The full skill content is loaded below.]\n\n---\nname: apple-notes"
    private static let sharedReply = "[Replying to: \"Soup and bread.\"]\n\n[Alex] not for me"

    private func opened(_ source: String, _ text: String) async throws -> HostProfile {
        let user = source == "telegram" ? #""1001""# : "null"
        let message = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
        let preview = String(decoding: try JSONEncoder().encode(String(text.replacingOccurrences(of: "\n", with: " ").prefix(60))), as: UTF8.self)
        let meals = Meals(support: folder(), saved: { (URL(string: "made-up://host")!, "made-up") },
                          savedStore: { nil }, reach: { reader in
                              var reader = reader
                              reader.send = { request in
                                  let body = request.url!.path == "/api/sessions"
                                      ? #"{"data":[{"id":"one","source":"\#(source)","user_id":\#(user),"preview":\#(preview)}]}"#
                                      : #"{"data":[{"role":"user","content":\#(message)}]}"#
                                  return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
                              }
                              return reader
                          })
        pick(meals, telegram: "1001")
        await meals.profile.loadChats()
        await meals.profile.open(try chat("one", meals))
        return meals.profile
    }

    func testAReplyOrASkillCommandIsNotAnotherPerson() async throws {
        for text in [Self.reply, Self.skill] {
            let profile = try await opened("telegram", text)
            XCTAssertEqual(profile.lines.map(\.text), [text])
        }
    }

    func testTerminalAndDesktopChatsCarryNoNames() async throws {
        for source in ["cli", "desktop"] {
            let profile = try await opened(source, "[x] oats for breakfast")
            XCTAssertEqual(profile.lines.map(\.text), ["[x] oats for breakfast"], source)
        }
    }

    func testANameAfterAReplyQuoteStillHidesTheChat() async throws {
        let profile = try await opened("telegram", Self.sharedReply)
        XCTAssertEqual(profile.lines, [])
        XCTAssertEqual(profile.note, "Other people write in this chat, so it is not shown.")
    }

    func testAReplyInAnotherAppsChatGoesIntoACopy() async throws {
        let host = Recorded()
        let support = folder()
        let meals = connected(host, support: support)
        pick(meals, telegram: "1001")
        await meals.profile.loadChats()
        await meals.profile.open(try chat("20260101_tg_me", meals))
        XCTAssertEqual(meals.profile.lines, [HermesLine(you: true, text: "what for lunch"),
                                             HermesLine(you: false, text: "Soup and bread.")])
        let first = await meals.profile.reply("And dinner?")
        let second = await meals.profile.reply("Something lighter")
        XCTAssertTrue(first && second)

        let posts = await host.requests.filter { $0.httpMethod == "POST" }
        let ids = posts.compactMap { $0.value(forHTTPHeaderField: "X-Hermes-Session-Id") }
        XCTAssertEqual(ids.count, 2)
        XCTAssertTrue(ids[0].hasPrefix("healthr-chat-"), ids[0])
        XCTAssertEqual(ids[0], ids[1])
        let messages = try await host.bodies().map { try XCTUnwrap($0["messages"] as? [[String: String]]) }
        XCTAssertEqual(messages[0].last?["content"],
                       "And dinner?\n\n--- healthr: earlier chat, copied here ---\nMe: what for lunch\nYou: Soup and bread.")
        XCTAssertEqual(messages[1].last?["content"], "Something lighter")
        XCTAssertEqual(meals.profile.note,
                       "Hermes keeps this chat for Telegram, so your reply went into a copy. The Telegram chat is unchanged.")
        XCTAssertEqual(meals.profile.lines.map(\.text),
                       ["what for lunch", "Soup and bread.", "And dinner?", "Answered.", "Something lighter", "Answered."])

        // Nothing of the chat is written on the phone.
        let files = FileManager.default.enumerator(at: support, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        for file in files where !file.hasDirectoryPath {
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            XCTAssertFalse(text.contains("Soup and bread") || text.contains("what for lunch"), file.lastPathComponent)
        }
    }

    /// Intent: the task "Tidy Chats and Profile": the list names a copy by the person's words, not the app's mark.
    /// The previews are Hermes 1.0.8's, which has spaces for line breaks and stops after 60 characters.
    func testAnUntitledCopyIsListedByItsWords() {
        for (preview, name) in [
            ("And dinner?  --- healthr: earlier chat, copied here --- Me: ...", "And dinner?"),
            ("What could I have for dinner tonight instead of it?  --- hea...", "What could I have for dinner tonight instead of it?"),
            ("And what could I cook for dinner tonight and tomorrow with w...", "And what could I cook for dinner tonight and tomorrow with w..."),
        ] {
            let chat = HermesChat(id: "healthr-chat-1", root: "healthr-chat-1", source: "api_server", title: "", preview: preview)
            XCTAssertEqual(chat.name, name)
        }
    }

    func testThePickedModelAnswersAndMealsAreReadWithTheDefault() async throws {
        let host = Recorded()
        let meals = connected(host)
        await meals.profile.loadProfile()
        XCTAssertEqual(meals.profile.models, [ModelChoice(provider: "custom:fake", model: "fake-a"),
                                              ModelChoice(provider: "custom:fake", model: "fake-b")])
        var choice = meals.host.choice
        choice.picked = ModelChoice(provider: "custom:fake", model: "fake-b")
        meals.host.choose(choice)
        _ = await meals.host.ask("How is my day?")?.value
        _ = await meals.read(words: "oats")
        let bodies = try await host.bodies()
        XCTAssertEqual(bodies.map { $0["model"] as? String }, ["fake-b", "hermes-agent"])
        XCTAssertEqual(bodies.map { $0["provider"] as? String }, ["custom:fake", nil])
    }

    func testAHostWithoutTheseRoutesHasNoProfileOrChats() async throws {
        let meals = connected(Recorded(serves: false))
        await meals.profile.loadProfile()
        await meals.profile.loadChats()
        XCTAssertNil(meals.profile.chats)
        XCTAssertNil(meals.profile.models)
        XCTAssertNil(meals.profile.routines)
        XCTAssertNil(meals.profile.skills)
        XCTAssertNil(meals.profile.toolsets)
        XCTAssertNil(meals.profile.problem)
    }
}
