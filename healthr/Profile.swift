import Foundation
import Observation

/// A chat or routine id, as it goes into a route's path. An id with a slash or a dot segment would
/// reach a route that is not in the list.
struct HermesID: Hashable {
    let value: String
    init?(_ value: String) {
        guard value.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9_.:-]*$"#, options: .regularExpression) != nil else { return nil }
        self.value = value
    }
}

enum RoutineAction: String { case pause, resume, run }

/// Every Hermes route the app calls. A Hermes key opens the whole agent, so nothing else can be asked for.
enum HermesRoute {
    case completions, models, modelOptions, chats, routines, skills, toolsets
    /// Only for the chats the app made itself to read a meal.
    case deleteChat(HermesID)
    case chat(HermesID)
    case routine(HermesID, RoutineAction)

    var method: String {
        switch self {
        case .completions, .routine: "POST"
        case .deleteChat: "DELETE"
        default: "GET"
        }
    }

    var path: String {
        switch self {
        case .completions: "v1/chat/completions"
        case .models: "v1/models"
        case .modelOptions: "api/model/options"
        case .chats: "api/sessions"
        case .routines: "api/jobs"
        case .skills: "v1/skills"
        case .toolsets: "v1/toolsets"
        case .deleteChat(let id): "api/sessions/\(id.value)"
        case .chat(let id): "api/sessions/\(id.value)/messages"
        case .routine(let id, let action): "api/jobs/\(id.value)/\(action.rawValue)"
        }
    }

    var query: [URLQueryItem] {
        switch self {
        case .chats: [URLQueryItem(name: "limit", value: "200")]
        // Without it Hermes leaves paused routines out, and they could never be resumed.
        case .routines: [URLQueryItem(name: "include_disabled", value: "true")]
        default: []
        }
    }
}

/// A model from the host's own list, sent with each answer; the profile's default stays.
struct ModelChoice: Codable, Hashable {
    var provider: String
    var model: String
}

/// A provider the host is signed in to, by the name it goes by there.
struct ModelProvider: Equatable {
    var name: String
    var models: [ModelChoice]
}

struct HermesChat: Identifiable, Equatable {
    var id: String
    /// The id the chat began with; a chat Hermes has compressed goes on under a new one.
    var root: String
    var source: String
    var user: String?
    var title: String
    var preview: String
    var lastActive: Date?

    /// A conversation with the app itself, of this phone or another, whose answers may end in a form.
    var isTalk: Bool { source == "api_server" && root.hasPrefix("healthr-talk-") }

    /// The app's conversations and the copies it made. Its one-off reading chats are not chats of the person.
    var isApp: Bool { isTalk || (source == "api_server" && root.hasPrefix("healthr-chat-")) }

    /// Hermes has no notion of who holds the key. A chat typed at the Hermes computer is its owner's, a
    /// Telegram chat is theirs when its user ID is the one they gave, and nothing else can be told.
    func isMine(telegram: String?) -> Bool {
        if isApp { return true }
        if ["cli", "tui", "desktop"].contains(source) { return user == nil }
        return source == "telegram" && telegram != nil && user == telegram && !Self.namesSender(preview)
    }

    /// Hermes starts each message of a group or thread that people share with "[Name] ", or with "[Name|id]"
    /// on a line of its own where it follows a whole Telegram group. Its own notes come before that and also
    /// open with a bracket: a swipe-reply's quote, a loaded skill, an attachment.
    static func namesSender(_ text: String) -> Bool {
        // A group's earlier talk comes before this line.
        if text.contains("\n[New message]\n") { return true }
        var rest = Substring(text)
        while ["[Replying to", "[IMPORTANT:", "[System", "[Note:", "[The user sent"].contains(where: rest.hasPrefix) {
            // A quote may hold brackets of its own, so only its closing mark ends it.
            guard let end = rest.range(of: rest.hasPrefix("[Replying to") ? "\"]\n\n" : "]\n\n") else { return false }
            rest = rest[end.upperBound...]
        }
        return rest.range(of: #"^\[[^\[\]\n]+(\] |\|[^\[\]|\s]+\](\s|$))"#, options: .regularExpression) != nil
    }

    var name: String { title.isEmpty ? ChatCopy.words(preview: preview) : title }

    var sourceName: String {
        if isApp { return "healthr" }
        return ["telegram": "Telegram", "cli": "Terminal", "tui": "Terminal", "desktop": "Desktop app"][source] ?? source
    }
}

struct HermesLine: Equatable {
    var you: Bool
    var text: String
}

struct Routine: Identifiable, Equatable {
    var id: String
    var name: String
    /// The days and how often, in words. The time of day is that of `next`, in the phone's time zone.
    var schedule: String
    var paused: Bool
    /// No run is left. Hermes refuses to resume, pause or run it.
    var finished: Bool
    var next: Date?
    var last: Date?
    /// What went wrong in the last run.
    var trouble: String?

    static func every(minutes: Int) -> String {
        let (count, unit) = minutes % 1440 == 0 ? (minutes / 1440, "day")
            : minutes % 60 == 0 ? (minutes / 60, "hour") : (minutes, "minute")
        return count == 1 ? "Every \(unit)" : "Every \(count) \(unit)s"
    }

    /// A cron pattern's days and how often it runs on one, or nil where these words would not be true.
    static func words(cron: String) -> String? {
        let fields = cron.split(separator: " ").map(String.init)
        guard fields.count == 5, fields[3] == "*" else { return nil }
        let (minute, hour, date, weekday) = (fields[0], fields[1], fields[2], fields[4])
        let days: String
        if date == "*" {
            guard let named = weekday == "*" ? "Every day" : weekdays(weekday) else { return nil }
            days = named
        } else {
            guard Int(date) != nil, weekday == "*" else { return nil }
            days = "Every month on day \(date)"
        }
        if Int(minute) != nil && Int(hour) != nil { return days }
        let often = hour == "*" && Int(minute) != nil ? every(minutes: 60)
            : hour == "*" ? step(minute, in: 60).map { every(minutes: $0) }
            : Int(minute) != nil ? step(hour, in: 24).map { every(minutes: $0 * 60) } : nil
        if days == "Every day" { return often ?? "Several times a day" }
        return "\(days), \(often?.lowercased() ?? "several times a day")"
    }

    /// 15 for "*/15". A step that does not divide the hour or day starts over early, so it has no one length.
    private static func step(_ field: String, in whole: Int) -> Int? {
        guard field.hasPrefix("*/"), let step = Int(field.dropFirst(2)), step > 0, whole % step == 0 else { return nil }
        return step
    }

    private static func weekdays(_ field: String) -> String? {
        let names = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
        var days = Set<Int>()
        for part in field.split(separator: ",") {
            // Cron counts from Sunday, as 0 and as 7, and also takes "mon".
            let ends = part.split(separator: "-").map { end in
                Int(end) ?? names.firstIndex { $0.lowercased().hasPrefix(end.lowercased()) }.map { $0 + 1 }
            }
            guard let first = ends.first ?? nil, let last = ends.last ?? nil, 0...7 ~= first, first...7 ~= last else { return nil }
            days.formUnion((first...last).map { ($0 + 6) % 7 })
        }
        let order = days.sorted()
        guard let first = order.first, let last = order.last else { return nil }
        if order.count == 7 { return "Every day" }
        if order.count == 1 { return "Every \(names[first])" }
        if order.count > 2 && last - first == order.count - 1 { return "\(names[first]) to \(names[last])" }
        return order.dropLast().map { names[$0] }.joined(separator: ", ") + " and " + names[last]
    }

    /// Nil for a run that went well.
    static func trouble(_ status: String?) -> String? {
        switch status {
        case nil, "ok": nil
        case "error", "failed": "failed"
        case "delivery_failed": "its message was not delivered"
        case "delivery_queued": "its message is still on the way"
        case "cancelled": "stopped"
        case "blocked_config": "not started, its settings need a fix in Hermes"
        case let other?: "ended as “\(other)”"
        }
    }
}

struct Skill: Equatable {
    var name: String
    var about: String
}

struct Toolset: Equatable {
    var name: String
    var label: String
    var on: Bool
    var tools: [String]
}

/// A reply in a chat that another app holds goes into a new chat. Hermes's own copy route would close the
/// original, and the next message in Telegram would then start from nothing. So the new chat's first
/// message is the person's words, then this line, then the earlier turns.
enum ChatCopy {
    static let mark = "\n\n--- healthr: earlier chat, copied here ---\n"
    static let limit = 12_000

    static func first(_ words: String, after lines: [HermesLine]) -> String {
        var kept: [String] = []
        var size = 0
        for line in lines.reversed() {
            let text = (line.you ? "Me: " : "You: ") + line.text
            size += text.count
            if size > limit && !kept.isEmpty { break }
            kept.append(String(text.suffix(limit)))
        }
        return words + mark + kept.reversed().joined(separator: "\n")
    }

    /// The person's words and, for a first message of a copy, the turns that came with them.
    static func split(_ text: String) -> (words: String, earlier: String?) {
        guard let range = text.range(of: mark) else { return (text, nil) }
        return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
    }

    /// Hermes puts spaces for line breaks in a preview and cuts it, maybe within the mark, before "...".
    static func words(preview: String) -> String {
        let mark = mark.replacingOccurrences(of: "\n", with: " ")
        if let range = preview.range(of: mark) { return String(preview[..<range.lowerBound]) }
        let cut = preview.dropLast(3)
        // From the first dash on: the two spaces before it may be the person's own.
        guard preview.hasSuffix("..."), let part = (3..<mark.count).last(where: { cut.hasSuffix(mark.prefix($0)) }) else { return preview }
        return String(cut.dropLast(part))
    }
}

extension HermesReader {
    /// Nil when the host does not serve the route.
    private func get(_ route: HermesRoute) async throws -> [String: Any]? {
        let data: Data
        do { data = try await perform(request(route)) }
        catch ReaderError.refused(let status) where status == 404 || status == 405 { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func date(_ value: Any?) -> Date? {
        if let seconds = value as? Double { return Date(timeIntervalSince1970: seconds) }
        guard let text = value as? String else { return nil }
        let form = ISO8601DateFormatter()
        form.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return form.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// The latest 200, whoever they belong to; the caller keeps only the person's.
    func chats() async throws -> [HermesChat]? {
        guard let list = try await get(.chats)?["data"] as? [[String: Any]] else { return nil }
        return list.compactMap { row in
            guard let id = row["id"] as? String, let source = row["source"] as? String else { return nil }
            return HermesChat(id: id, root: row["_lineage_root_id"] as? String ?? id, source: source,
                              user: row["user_id"] as? String, title: row["title"] as? String ?? "",
                              preview: row["preview"] as? String ?? "", lastActive: Self.date(row["last_active"]))
        }
    }

    /// The words of a chat; tool calls and their results are left out.
    func lines(of chat: HermesID) async throws -> [HermesLine]? {
        guard let list = try await get(.chat(chat))?["data"] as? [[String: Any]] else { return nil }
        return list.compactMap { row in
            guard let role = row["role"] as? String, role == "user" || role == "assistant" else { return nil }
            let parts = row["content"] as? [[String: Any]]
            let text = row["content"] as? String ?? parts?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
            return text.isEmpty ? nil : HermesLine(you: role == "user", text: text)
        }
    }

    /// The models of every provider the host is signed in to.
    func modelList() async throws -> [ModelProvider]? {
        guard let providers = try await get(.modelOptions)?["providers"] as? [[String: Any]] else { return nil }
        return providers.filter { $0["authenticated"] as? Bool != false }.compactMap { row in
            guard let provider = row["slug"] as? String, let models = row["models"] as? [String], !models.isEmpty else { return nil }
            return ModelProvider(name: row["name"] as? String ?? provider,
                                 models: models.map { ModelChoice(provider: provider, model: $0) })
        }
    }

    func routines() async throws -> [Routine]? {
        guard let list = try await get(.routines)?["jobs"] as? [[String: Any]] else { return nil }
        return list.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            let finished = row["state"] as? String == "completed", schedule = row["schedule"] as? [String: Any]
            let words = schedule?["kind"] as? String == "once" ? "Once"
                : (schedule?["minutes"] as? Int).map { Routine.every(minutes: $0) }
                ?? Routine.words(cron: schedule?["expr"] as? String ?? row["schedule_display"] as? String ?? "")
                ?? "On a schedule of its own"
            return Routine(id: id, name: row["name"] as? String ?? id, schedule: words,
                           paused: !finished && row["enabled"] as? Bool == false, finished: finished,
                           next: Self.date(row["next_run_at"]), last: Self.date(row["last_run_at"]),
                           trouble: Routine.trouble(row["last_status"] as? String))
        }
    }

    func act(_ action: RoutineAction, on routine: HermesID) async throws {
        _ = try await perform(request(.routine(routine, action)))
    }

    func skills() async throws -> [Skill]? {
        guard let list = try await get(.skills)?["data"] as? [[String: Any]] else { return nil }
        return list.compactMap { row in
            (row["name"] as? String).map { Skill(name: $0, about: row["description"] as? String ?? "") }
        }
    }

    func toolsets() async throws -> [Toolset]? {
        guard let list = try await get(.toolsets)?["data"] as? [[String: Any]] else { return nil }
        return list.compactMap { row in
            guard let name = row["name"] as? String else { return nil }
            return Toolset(name: name, label: row["label"] as? String ?? name, on: row["enabled"] as? Bool == true,
                           tools: row["tools"] as? [String] ?? [])
        }
    }
}

/// The host's profile and chats as they are on screen. None of it is written to the phone or the store.
@MainActor @Observable
final class HostProfile {
    /// Each is nil until the host has given it, and stays nil when it does not serve it.
    private(set) var chats: [HermesChat]?
    private(set) var models: [ModelProvider]?
    private(set) var routines: [Routine]?
    private(set) var skills: [Skill]?
    private(set) var toolsets: [Toolset]?
    /// Whether the host has answered for all of it, so that what is still nil is not served.
    private(set) var knowsChats = false
    private(set) var knowsProfile = false
    /// Counted, since a view that starts anew loads again before its cancelled load has ended.
    private var loads = 0
    var loading: Bool { loads > 0 }
    private(set) var problem: String?

    private(set) var opened: HermesChat?
    private(set) var lines: [HermesLine] = []
    /// Said above the chat: that a reply went into a copy, or why the chat is not shown.
    private(set) var note: String?
    private(set) var writing: String?
    private(set) var reading = false
    /// The chat that replies to the open one go into.
    private var target: String?
    /// Counts every open and close, so that a late answer never lands in another chat.
    private var turn = 0
    @ObservationIgnored private unowned let meals: Meals

    init(meals: Meals) { self.meals = meals }

    /// Whether the field's words go to the open chat. A chat that is not shown takes none.
    var canReply: Bool { opened.map { reading || $0.isApp || !lines.isEmpty } ?? false }

    /// Whether the next reply starts a copy of the open chat.
    var copies: Bool { opened.map { !$0.isApp && target == nil } ?? false }

    /// The conversation that the Chat card shows and goes on with.
    func isCurrent(_ chat: HermesChat) -> Bool { chat.root == meals.host.talk.session }

    /// Nil without a connected Hermes: the made-up host of the demo has no profile.
    private var reader: HermesReader? { meals.host.choice.none || meals.demo ? nil : meals.hostReader }

    func clear() {
        (chats, models, routines, skills, toolsets) = (nil, nil, nil, nil, nil)
        (knowsChats, knowsProfile) = (false, false)
        problem = meals.locked ? Meals.lockedProblem : nil
        close()
    }

    func close() {
        turn += 1
        (opened, lines, note, writing, reading, target) = (nil, [], nil, nil, false, nil)
    }

    func loadChats() async {
        guard let reader else { return clear() }
        problem = nil
        await asking {
            let all = try await reader.chats()
            self.chats = all?.filter { $0.isMine(telegram: self.meals.host.choice.telegram) }
            self.knowsChats = true
        }
    }

    func loadProfile() async {
        guard let reader else { return clear() }
        problem = nil
        // At once and each on its own: a model list that fails or is slow holds nothing else back.
        async let models: Void = asking { self.models = try await reader.modelList() }
        async let routines: Void = asking { self.routines = try await reader.routines() }
        async let skills: Void = asking { self.skills = try await reader.skills() }
        async let toolsets: Void = asking { self.toolsets = try await reader.toolsets() }
        _ = await (models, routines, skills, toolsets)
        if !Task.isCancelled { knowsProfile = problem == nil }
    }

    func open(_ chat: HermesChat) async {
        close()
        // Only a chat from the filtered list can be opened.
        guard let reader, let id = HermesID(chat.id), chats?.contains(chat) == true else { return }
        opened = chat
        reading = true
        let turn = turn
        problem = nil
        await asking {
            let found = try await reader.lines(of: id) ?? []
            guard turn == self.turn else { return }
            if chat.source == "telegram" && found.contains(where: { $0.you && HermesChat.namesSender($0.text) }) {
                self.note = "Other people write in this chat, so it is not shown."
            } else {
                self.lines = found.map { $0.you ? $0 : HermesLine(you: false, text: Self.words($0.text, in: chat)) }
                if chat.isApp { self.target = chat.id }
            }
        }
        if turn == self.turn { reading = false }
    }

    /// False leaves the words in the field: nothing was answered.
    func reply(_ words: String) async -> Bool {
        guard let reader, let chat = opened, writing == nil, !reading, chat.isApp || !lines.isEmpty else { return false }
        let turn = turn
        let session = target ?? "healthr-chat-" + UUID().uuidString
        let message = target == nil ? ChatCopy.first(words, after: lines) : words
        let system = "You are \(meals.host.name). Use no tools."
            + (chat.isTalk ? " Answer in words only.\n" + meals.host.diary() : "")
        writing = ""
        problem = nil
        do {
            let answer = try await reader.talk(session: session, system: system, history: [], words: message) { [weak self] text in
                await self?.write(text, turn)
            }
            guard turn == self.turn else { return true }
            if target == nil {
                target = session
                note = "Hermes keeps this chat for \(chat.sourceName), so your reply went into a copy. "
                    + "The \(chat.sourceName) chat is unchanged."
            }
            lines += [HermesLine(you: true, text: words), HermesLine(you: false, text: Self.words(answer, in: chat))]
            writing = nil
            return true
        } catch {
            guard turn == self.turn else { return false }
            writing = nil
            problem = error.localizedDescription
            return false
        }
    }

    private func write(_ text: String, _ turn: Int) {
        if turn == self.turn && writing != nil, let opened { writing = opened.isTalk ? HostForm.split(text).text : text }
    }

    /// An answer without the form that the app reads offers from.
    private static func words(_ answer: String, in chat: HermesChat) -> String {
        guard chat.isTalk else { return answer }
        let words = HostForm.split(answer).text
        return words.isEmpty ? "An offer without words." : words
    }

    /// The person's press asks for it; nothing else runs a routine.
    func act(_ action: RoutineAction, on routine: Routine) async {
        guard let reader, let id = HermesID(routine.id) else { return }
        problem = nil
        await asking {
            try await reader.act(action, on: id)
            self.routines = try await reader.routines()
        }
    }

    private func asking(_ work: @MainActor () async throws -> Void) async {
        loads += 1
        defer { loads -= 1 }
        do { try await work() }
        // A cancelled request also ends as a host that cannot be reached.
        catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
}
