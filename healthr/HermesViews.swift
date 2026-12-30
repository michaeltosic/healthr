import SwiftUI
import PhotosUI
import Security

/// The only place the key is kept. This-device-only keeps it out of backups and iCloud.
enum HermesKeychain {
    private struct Connection: Codable {
        var address: URL
        var key: String
    }
    private static let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: "org.healthr.hermes",
                                              kSecAttrAccount as String: "connection"]

    static func load() throws -> (address: URL, key: String)? {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        let connection = try JSONDecoder().decode(Connection.self, from: data)
        return (connection.address, connection.key)
    }

    static func save(address: URL, key: String) throws {
        try delete()
        var query = item
        query[kSecValueData as String] = try JSONEncoder().encode(Connection(address: address, key: key))
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status) }
    }

    static func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    private static func failure(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}

/// The connection to the person's Hermes, or demo mode with a made-up host when there is none.
/// Each has its own queue, so a real photo can never receive an invented answer.
@MainActor @Observable
final class Meals {
    /// One instance, so that each queue file has a single writer.
    static let shared = Meals()

    private(set) var reader: HermesReader?
    private(set) var queue: ReadingQueue?
    private(set) var connecting = false
    var reading: Bool { pass != nil }
    private var pass: Task<Void, Never>?
    private var queues: [Bool: ReadingQueue] = [:]
    var problem: String?
    var connected: Bool { reader != nil }
    var address: String { reader?.address.absoluteString ?? "" }

    private let demoHost = MadeUpHost()
    private let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    private let chatBook: ChatBook

    static var sample: Data {
        get throws {
            guard let url = Bundle.main.url(forResource: "SampleMeal", withExtension: "jpg") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try Data(contentsOf: url)
        }
    }

    private var language: String {
        let code = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }

    private init() {
        chatBook = ChatBook(file: support.appendingPathComponent("chats.json"))
        do {
            if let saved = try HermesKeychain.load() {
                reader = HermesReader(address: saved.address, key: saved.key, language: language, chats: chatBook)
            }
            try openQueue()
        } catch { problem = error.localizedDescription }
    }

    private func openQueue() throws {
        queue = nil
        let next = try queues[connected] ?? ReadingQueue(folder: support.appendingPathComponent(connected ? "readings" : "demo-readings"))
        queues[connected] = next
        queue = next
    }

    /// Nothing is kept until the sample photo has been read.
    func connect(address: String, key: String) async -> Bool {
        connecting = true
        defer { connecting = false }
        problem = nil
        do {
            let next = HermesReader(address: try hermesURL(address), key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                    language: language, chats: chatBook)
            try await next.checkSight(sample: Self.sample)
            try HermesKeychain.save(address: next.address, key: next.key)
            pass?.cancel()
            reader = next
            try openQueue()
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func disconnect() {
        do {
            try HermesKeychain.delete()
            // Nothing more goes to a Hermes the person has left.
            pass?.cancel()
            reader = nil
            problem = nil
            try openQueue()
        } catch { problem = error.localizedDescription }
    }

    /// Runs in a task of its own: leaving the foreground must not abort a reading in flight.
    func readWaiting() async {
        if let pass { return await pass.value }
        guard let queue else { return }
        let reader = reader
        let task = Task {
            // The sample check's chat is in use while connecting.
            if !connecting { await reader?.deleteLeftoverChats() }
            do { try await queue.readWaiting(with: reader ?? demoHost.reader(language: language)) }
            catch { problem = error.localizedDescription }
        }
        pass = task
        await task.value
        pass = nil
    }

    /// False leaves the words in the field, so that nothing typed is lost.
    func add(words: String) -> Bool {
        change { try $0.add(words: words) }
    }

    @discardableResult
    func change(_ edit: (ReadingQueue) throws -> Void) -> Bool {
        guard let queue else { return false }
        do {
            try edit(queue)
            problem = nil
            Task { await readWaiting() }
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }
}

struct HermesSetup: View {
    let meals: Meals
    @Binding var address: String
    @Binding var key: String

    var body: some View {
        Text("Your Hermes").font(.title2)
        if meals.connected {
            Text("Connected to \(meals.address)")
            Button("Disconnect", role: .destructive) { meals.disconnect() }
        }
        Text("This key opens all tools of that agent, including terminal commands. Use a Hermes profile without terminal, file and browser tools.")
        Text("Photos and sentences go to that Hermes and to wherever its model runs. Hermes keeps a copy of each photo for about a day.")
            .foregroundStyle(.secondary)
        if !meals.connected {
            TextField("Address, such as hermes.example.ts.net", text: $address)
                .keyboardType(.URL).textContentType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            SecureField("Key", text: $key).textFieldStyle(.roundedBorder)
            if meals.connecting {
                ProgressView("Reading a sample photo…")
            }
        }
        if let problem = meals.problem { Text(problem) }
    }
}

struct ReadingList: View {
    let meals: Meals

    var body: some View {
        if !meals.connected {
            Text("Made-up host · invented results").font(.caption).foregroundStyle(.secondary)
        }
        Text("Nothing here is counted yet.").font(.caption).foregroundStyle(.secondary)
        if let problem = meals.problem { Text(problem) }
        if let queue = meals.queue {
            if queue.readings.isEmpty { Text("No meals to check.").foregroundStyle(.secondary) }
            ForEach(queue.readings.reversed()) { reading in
                VStack(alignment: .leading, spacing: 6) {
                    if let words = reading.words {
                        Text(words).font(.headline)
                    } else if let image = UIImage(contentsOfFile: queue.photo(reading).path) {
                        Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .accessibilityLabel("Meal photo")
                    }
                    Text(reading.time, format: .dateTime.weekday().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                    if let foods = reading.foods {
                        if foods.isEmpty { Text("No food found.") }
                        ForEach(Array(foods.enumerated()), id: \.offset) { _, food in
                            HStack {
                                Text(food.name)
                                Spacer()
                                Text("\(food.grams) g").monospacedDigit()
                            }.accessibilityElement(children: .combine)
                        }
                    } else if reading.failed {
                        Text(reading.problem ?? "")
                        Button("Try again") { meals.change { try $0.retry(reading) } }
                    } else {
                        Text(meals.reading ? "Reading…" : "Waiting. " + (reading.problem ?? ""))
                    }
                    Button("Remove", role: .destructive) { meals.change { try $0.remove(reading) } }
                        .font(.caption)
                }
                Divider()
            }
        }
    }
}

struct MealPhotoPicker: View {
    let meals: Meals
    let added: () -> Void
    @State private var picked: PhotosPickerItem?

    var body: some View {
        PhotosPicker("Choose a meal photo", selection: $picked, matching: .images)
            .onChange(of: picked) { _, item in
                guard let item else { return }
                picked = nil
                Task {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            throw CocoaError(.fileReadUnknown)
                        }
                        if meals.change({ try $0.add(photo: data) }) { added() }
                    } catch { meals.problem = error.localizedDescription }
                }
            }
    }
}
