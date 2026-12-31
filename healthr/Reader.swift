import Foundation
import Network

enum MealInput {
    case photo(Data)
    case words(String)
}

protocol MealReader {
    func read(_ input: MealInput) async throws -> [Food]
}

enum ReaderError: LocalizedError, Equatable {
    case address, wrongKey, unreachable, timedOut, lost, cannotSee, badAnswer
    case refused(Int)

    var errorDescription: String? {
        switch self {
        case .address: return "Enter the address of your Hermes. A remote address needs HTTPS, or Tailscale with the name that ends in ts.net."
        case .wrongKey: return "Hermes did not accept this key. Check the key and connect again."
        case .unreachable: return "Hermes cannot be reached."
        case .timedOut: return "Hermes took too long to answer."
        case .lost: return "The connection to Hermes was lost."
        case .cannotSee: return "The model behind this Hermes cannot see pictures. Choose a model that can, then connect again."
        case .badAnswer: return "Hermes did not return a usable food list."
        case .refused(let status): return "Hermes could not do this (error \(status))."
        }
    }

    /// Whether the same request can succeed later without changing what was captured.
    var canWait: Bool {
        switch self {
        case .badAnswer: return false
        case .refused(let status): return status == 409 || status == 429 || status >= 500
        default: return true
        }
    }
}

/// The key is sent with every request, so plain HTTP is allowed only where the link itself is private.
/// iOS also blocks plain HTTP to a Tailscale IP address, so Tailscale needs its ts.net name.
func hermesURL(_ text: String) throws -> URL {
    var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.contains("://") { text = "https://" + text }
    while text.hasSuffix("/") { text.removeLast() }
    if text.hasSuffix("/v1") { text.removeLast(3) }
    guard let parts = URLComponents(string: text), let host = parts.host?.lowercased(), !host.isEmpty,
          parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
          let url = parts.url,
          parts.scheme == "https" || (parts.scheme == "http" && isPrivateLink(host))
    else { throw ReaderError.address }
    return url
}

private func isPrivateLink(_ host: String) -> Bool {
    let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if host == "localhost" || host == "::1" || host.hasSuffix(".ts.net") { return true }
    // IPv4Address also accepts shorthand such as a single number, so require all four parts.
    guard host.split(separator: ".").count == 4, let bytes = IPv4Address(host)?.rawValue else { return false }
    return bytes.first == 127
}

/// Chats that may still exist on Hermes. An id is noted before its request leaves, so a lost
/// connection or a closed app cannot strand a chat.
actor ChatBook {
    private let file: URL?
    private(set) var ids: [String]
    /// Chats whose request is still out, which must not be cleared away under it.
    private var open: Set<String> = []

    var left: [String] { ids.filter { !open.contains($0) } }

    init(file: URL?) {
        self.file = file
        ids = file.flatMap { try? JSONDecoder().decode([String].self, from: Data(contentsOf: $0)) } ?? []
    }

    func add(_ id: String) throws {
        open.insert(id)
        ids.append(id)
        try save()
    }

    func answered(_ id: String) { open.remove(id) }

    func remove(_ id: String) {
        ids.removeAll { $0 == id }
        // A stale id only costs one more delete request, which Hermes answers with "not found".
        try? save()
    }

    private func save() throws {
        guard let file else { return }
        try JSONEncoder().encode(ids).write(to: file, options: .atomic)
    }
}

typealias HermesSend = @Sendable (URLRequest) async throws -> (Data, URLResponse)

struct HermesReader: MealReader {
    var address: URL
    var key: String
    var language: String
    var chats: ChatBook
    /// Well above the slowest reading seen (35 seconds).
    var timeLimit: Duration = .seconds(90)
    var send: HermesSend = hermesNetwork
    var lines: HermesLines = hermesLines
    /// Hermes takes any name; other hosts need the one they list.
    var model = "hermes-agent"
    /// The person's pick for answers. Meals are still read with the model checked for sight.
    var picked: ModelChoice?

    func read(_ input: MealInput) async throws -> [Food] {
        let shape = #"Use no tools. Answer with JSON only, in this shape: {"foods":[{"name":"...","grams":0}]}"#
        let system: String
        let content: Any
        switch input {
        case .photo(let jpeg):
            system = "You keep a food diary from photos. Look closely at the photo of one meal. Name every separate food you can see once, as specifically as the photo allows (which meat, which fish, which grain, which vegetable). Include small foods, sauces and drinks. Judge the weight of each food in grams from how much of the plate it covers and how high it is piled; foods on one plate usually differ in weight."
            content = photoContent("List the foods in this meal photo.", jpeg)
        case .words(let words):
            system = "You turn one sentence into food diary entries. Name each food or drink that was eaten once, with its weight in grams as eaten; for drinks, 1 ml is 1 gram. Use amounts the person gives, else a usual portion. Leave out food they did not eat. If the sentence names no food that was eaten, return no foods."
            content = words
        }
        let prompt = "\(system) Write every food name in \(language). \(shape)"
        let answer = try await ask(prompt, content)
        if let foods = Self.checked(answer) { return foods }
        let again = "\(prompt) An earlier answer did not fit this shape. Give every food a name and a weight from 1 to 1500 grams, and write nothing else."
        if let foods = Self.checked(try await ask(again, content)) { return foods }
        throw ReaderError.badAnswer
    }

    /// Reads a sample photo of known content. A model without sight gets only Hermes's written
    /// description of a picture, or nothing.
    func checkSight(sample jpeg: Data) async throws {
        let prompt = #"If the picture itself is attached for you to look at, "sees" is true. If you received only a written description of it, or no picture, "sees" is false. Name the foods in it in English, not in "# + language
            + #". Use no tools. Answer with JSON only, in this shape: {"sees":true,"foods":[{"name":"...","grams":0}]}"#
        let answer = try await ask(prompt, photoContent("List the foods in this meal photo.", jpeg))
        guard let object = Self.object(answer), let foods = object["foods"] as? [[String: Any]] else { throw ReaderError.badAnswer }
        let names = foods.compactMap { ($0["name"] as? String)?.lowercased() }
        // What the bundled sample shows; three of five leaves room for a weaker model that can see.
        let shown = ["chicken", "cauliflower", "tomato", "onion", "pepper"]
        let found = shown.filter { food in names.contains { $0.contains(food) } }
        if object["sees"] as? Bool == false || found.count < 3 { throw ReaderError.cannotSee }
    }

    /// Deletes chats left behind by an earlier lost connection or time-out.
    func deleteLeftoverChats() async {
        for id in await chats.left { await delete(id) }
    }

    private func photoContent(_ text: String, _ jpeg: Data) -> [[String: Any]] {
        [["type": "text", "text": text],
         ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + jpeg.base64EncodedString()]]]
    }

    /// The first model the host lists, or nil when it lists none.
    func listedModel() async -> String? {
        guard let data = try? await perform(request(.models)),
              let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (reply["data"] as? [[String: Any]])?.first?["id"] as? String
    }

    func request(_ route: HermesRoute) -> URLRequest {
        var url = address.appending(path: route.path)
        if !route.query.isEmpty { url.append(queryItems: route.query) }
        var request = URLRequest(url: url)
        request.httpMethod = route.method
        request.timeoutInterval = TimeInterval(timeLimit.components.seconds) + 1
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        return request
    }

    func ask(_ system: String, _ content: Any) async throws -> String {
        // Without an id of its own, Hermes continues the chat that began with the same words.
        let id = "healthr-" + UUID().uuidString
        var request = request(.completions)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(id, forHTTPHeaderField: "X-Hermes-Session-Id")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model,
            "messages": [["role": "system", "content": system], ["role": "user", "content": content]]
        ])
        try await chats.add(id)
        let result: Result<Data, Error>
        do { result = .success(try await perform(request)) } catch { result = .failure(error) }
        await chats.answered(id)
        await delete(id)
        let data = try result.get()
        let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let message = (reply?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        return message?["content"] as? String ?? ""
    }

    private func delete(_ id: String) async {
        guard let chat = HermesID(id) else { return await chats.remove(id) }
        do {
            _ = try await perform(request(.deleteChat(chat)))
        } catch ReaderError.refused(404) {
        } catch {
            return
        }
        await chats.remove(id)
    }

    func perform(_ request: URLRequest) async throws -> Data {
        let send = send, limit = timeLimit
        do {
            let (data, response) = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
                group.addTask { try await send(request) }
                group.addTask {
                    try await Task.sleep(for: limit)
                    throw ReaderError.timedOut
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || status == 403 { throw ReaderError.wrongKey }
            guard (200..<300).contains(status) else { throw ReaderError.refused(status) }
            return data
        } catch let error as URLError {
            throw error.code == .timedOut ? ReaderError.timedOut : ReaderError.unreachable
        }
    }

    private static func object(_ answer: String) -> [String: Any]? {
        guard let start = answer.firstIndex(of: "{"), let end = answer.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(answer[start...end].utf8)) as? [String: Any]
    }

    /// Nil when the list does not fit. Foods of 0 grams are dropped, not refused.
    static func checked(_ answer: String) -> [Food]? {
        object(answer)?["foods"].flatMap { checked(list: $0) }
    }

    static func checked(list: Any) -> [Food]? {
        guard let list = list as? [[String: Any]], list.count <= 40 else { return nil }
        var foods: [Food] = []
        for item in list {
            guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name.count <= 120,
                  let grams = (item["grams"] as? NSNumber)?.doubleValue, (0...1500).contains(grams) else { return nil }
            if grams.rounded() > 0 { foods.append(Food(name: name, grams: Int(grams.rounded()))) }
        }
        return foods
    }
}

/// A redirect could carry the key to an address that was never checked, so none is followed.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

let hermesNetwork: HermesSend = { try await session.data(for: $0) }

let hermesLines: HermesLines = { request in
    let (bytes, response) = try await session.bytes(for: request)
    return (response, AsyncThrowingStream { continuation in
        let reading = Task {
            do {
                for try await line in bytes.lines { continuation.yield(line) }
                continuation.finish()
            } catch { continuation.finish(throwing: error) }
        }
        continuation.onTermination = { _ in reading.cancel() }
    })
}
