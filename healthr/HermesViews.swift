import SwiftUI
import PhotosUI
import Security

/// The only place a key is kept. This-device-only keeps it out of backups and iCloud.
struct KeychainItem<Value: Codable> {
    let service: String
    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "connection"]
    }

    func load() throws -> Value? {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        return try JSONDecoder().decode(Value.self, from: data)
    }

    func save(_ value: Value) throws {
        try delete()
        var query = item
        query[kSecValueData as String] = try JSONEncoder().encode(value)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status) }
    }

    func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    private func failure(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}

struct HermesConnection: Codable {
    var address: URL
    var key: String
}

let hermesKeychain = KeychainItem<HermesConnection>(service: "org.healthr.hermes")
let storeKeychain = KeychainItem<StoreLink>(service: "org.healthr.store")

/// The connections to the person's Hermes and home store, or demo mode with a made-up host when there is neither.
/// Each has its own queue, so a real photo can never receive an invented answer.
/// A saved connection whose key cannot be read is still the person's own, never the demo.
@MainActor @Observable
final class Meals {
    /// One instance, so that each queue file has a single writer.
    static let shared = Meals()
    /// Called after the diary changes. Static, so that setting it does not start a diary on a locked device.
    static var changed: (@MainActor () -> Void)?

    private(set) var reader: HermesReader?
    private(set) var queue: ReadingQueue?
    private(set) var connecting = false
    var reading: Bool { pass != nil }
    private var pass: Task<Void, Never>?
    private var queues: [Bool: ReadingQueue] = [:]
    var problem: String?
    var connected: Bool { reader != nil || locked }
    /// Neither a Hermes nor a store: everything shown is invented and nothing of it leaves the device.
    var demo: Bool { !connected && link == nil && !storeLocked }
    /// The home store that keeps a second copy of the diary.
    private(set) var link: StoreLink?
    private(set) var storeLocked = false
    private(set) var lastCopied: Date?
    var storeProblem: String?
    private var syncPass: Task<Void, Never>?
    /// A connection is saved but its key cannot be read, so only Hermes waits.
    private(set) var locked = false
    static let lockedProblem = "The saved Hermes key cannot be read right now. Meals wait until it can."
    /// The draft logged last, kept so that Log can be taken back without losing it.
    private(set) var lastLog: Reading?
    /// The step that brought in an imported diary, while it can still be taken back.
    private var importStep: UUID?
    /// Nil when the diary cannot be read, so that it is never overwritten by an empty one.
    private(set) var store: LocalStore?
    /// Barcode products found before.
    private(set) var known: [FoodFacts] = []
    static let person = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    static let food = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    @ObservationIgnored private lazy var table = try? FoodTable.bundled()
    @ObservationIgnored private lazy var products = ProductLookup(file: support.appendingPathComponent("products.json"))
    var address: String { reader?.address.absoluteString ?? "" }

    private let demoHost = MadeUpHost()
    private let support: URL
    private let chatBook: ChatBook
    private(set) var host: HostChat!
    private(set) var profile: HostProfile!
    private let saved: () throws -> (address: URL, key: String)?
    private let savedStore: () throws -> StoreLink?
    private let client: StoreClient
    private let reach: (HermesReader) -> HermesReader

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

    /// Tests give their own folder and saved connection.
    init(support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
         saved: @escaping () throws -> (address: URL, key: String)? = { try hermesKeychain.load().map { ($0.address, $0.key) } },
         savedStore: @escaping () throws -> StoreLink? = storeKeychain.load,
         client: StoreClient = StoreClient(),
         reach: @escaping (HermesReader) -> HermesReader = { $0 }) {
        self.support = support
        self.saved = saved
        self.savedStore = savedStore
        self.client = client
        self.reach = reach
        chatBook = ChatBook(file: support.appendingPathComponent("chats.json"))
        host = HostChat(meals: self, support: support)
        profile = HostProfile(meals: self)
        loadKey()
        loadStoreKey()
        if locked { problem = Self.lockedProblem }
        do { try openQueue() } catch { problem = error.localizedDescription }
    }

    private func loadKey() {
        do {
            if let saved = try saved() {
                var next = HermesReader(address: saved.address, key: saved.key, language: language, chats: chatBook)
                if let model = host.choice.model { next.model = model }
                reader = reach(next)
            }
            locked = false
        } catch { locked = true }
    }

    private func openQueue() throws {
        queue = nil
        // Or the diary of the connection before could be saved under the new one's file.
        store = nil
        let next = try queues[demo] ?? ReadingQueue(folder: support.appendingPathComponent(demo ? "demo-readings" : "readings"))
        queues[demo] = next
        queue = next
        host.open(support.appendingPathComponent(demo ? "demo-talk.json" : "talk.json"))
        try openDiary()
    }

    private var diaryFile: URL { support.appendingPathComponent(demo ? "demo.json" : "diary.json") }
    private var photos: URL { support.appendingPathComponent(demo ? "demo-photos" : "photos") }

    private func openDiary() throws {
        store = nil
        lastLog = nil
        importStep = nil
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        var folder = photos
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        if FileManager.default.fileExists(atPath: diaryFile.path) {
            store = try LocalStore.load(from: diaryFile)
            tidy()
        } else {
            store = LocalStore()
            if demo, let table { save { $0.addDemoMeals(table: table, areaID: Self.food, makerID: Self.person) } }
        }
        Self.changed?()
        Task {
            do { known = try await products.kept() } catch { problem = error.localizedDescription }
        }
    }

    /// Nothing changes on screen unless it is on disk.
    @discardableResult
    func save(_ edit: (inout LocalStore) -> Void) -> Bool {
        guard var next = store else {
            problem = "The diary could not be read, so nothing is written to it."
            return false
        }
        edit(&next)
        do {
            try next.save(to: diaryFile)
            store = next
        } catch {
            problem = error.localizedDescription
            return false
        }
        removeUnusedPhotos()
        Self.changed?()
        // A pass under way picks the change up itself.
        if link != nil && syncPass == nil { Task { await sync() } }
        return true
    }

    /// Ends the undo of old steps, and with it the need for their photos.
    func tidy(at now: Date = Date()) {
        guard var next = store else { return }
        let steps = next.changes.count
        next.expire(at: now)
        if next.changes.count < steps {
            do { try next.save(to: diaryFile) } catch { return problem = error.localizedDescription }
            store = next
        }
        removeUnusedPhotos()
    }

    /// Looks at the whole folder, so that a photo left behind by an interrupted save goes too.
    private func removeUnusedPhotos() {
        guard let used = store?.photos else { return }
        do {
            for file in try FileManager.default.contentsOfDirectory(at: photos, includingPropertiesForKeys: nil) {
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !used.contains(id) {
                    try FileManager.default.removeItem(at: file)
                }
            }
        } catch { problem = error.localizedDescription }
    }

    private var memory: FoodMemory { store?.snapshot.foodMemory ?? FoodMemory() }

    func plate(_ reading: Reading) -> Plate? {
        table.flatMap { reading.plate(table: $0, memory: memory, known: known) }
    }

    func item(_ food: Food) -> MealItem {
        table?.item(food, memory: memory, known: known) ?? MealItem(name: food.name, grams: food.grams)
    }

    func food(id: String) -> FoodFacts? { table?.food(id: id) }

    func match(_ words: String) -> FoodMatch {
        table?.match(words, memory: memory, known: known) ?? .unknown(suggestions: [])
    }

    /// Other foods the row might be.
    func close(to item: MealItem) -> [FoodFacts] {
        let found: [FoodFacts]
        switch match(item.name) {
        case .found(let best, let close): found = [best] + close
        case .unknown(let suggestions): found = suggestions
        }
        return Array(found.filter { $0.id != item.food?.id }.prefix(3))
    }

    func photo(_ id: UUID) -> URL { photos.appendingPathComponent(id.uuidString + ".jpg") }

    @ObservationIgnored private var thumbnails: [UUID: Data] = [:]

    /// Small pictures of the last three meals that have one, newest first.
    var recentPhotos: [Data] {
        let ids = (store?.snapshot.entries ?? []).filter { $0.kind == "meal" && !$0.photos.isEmpty }
            .sorted { $0.time > $1.time }.prefix(3).compactMap(\.photos.first)
        return ids.compactMap { id in
            if let found = thumbnails[id] { return found }
            let made = thumbnail(of: photo(id))
            thumbnails[id] = made
            return made
        }
    }

    /// Writes meals, goals, Home's blocks and every meal photo into one file. Drafts that are not
    /// logged, settings and the keys stay here.
    func exportDiary(to file: URL) -> Bool {
        problem = nil
        guard let diary = store?.snapshot else {
            problem = "The diary could not be read, so it cannot be exported."
            return false
        }
        let kept = Set(diary.entries.flatMap(\.photos)).filter { FileManager.default.fileExists(atPath: photo($0).path) }
        do {
            let encoder = JSONEncoder()
            try encoder.encode(DiaryHeader(own: !demo, photos: Array(kept), diary: diary)).write(to: file, options: .atomic)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            for id in kept {
                try autoreleasepool {
                    let line = try encoder.encode(DiaryPhoto(id: id, jpeg: Data(contentsOf: photo(id))))
                    try handle.write(contentsOf: Data("\n".utf8) + line)
                }
            }
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    /// Replaces this diary with the file's. The replaced one can be brought back like any other step.
    func importDiary(from file: URL) -> Bool {
        problem = nil
        guard store != nil else {
            problem = "The diary could not be read, so nothing is written to it."
            return false
        }
        do {
            let lines = try Data(contentsOf: file, options: .mappedIfSafe).split(separator: UInt8(ascii: "\n"))
            let decoder = JSONDecoder()
            guard let first = lines.first, let header = try? decoder.decode(DiaryHeader.self, from: first),
                  header.healthr == 1 else { throw DiaryFileError.unreadable }
            // The demo's invented meals and the person's own must never end up in one diary.
            guard header.own == !demo else { throw header.own ? DiaryFileError.needsHermes : .demo }
            var missing = Set(header.photos)
            for line in lines.dropFirst() {
                try autoreleasepool {
                    let next = try decoder.decode(DiaryPhoto.self, from: line)
                    missing.remove(next.id)
                    if !FileManager.default.fileExists(atPath: photo(next.id).path) {
                        try next.jpeg.write(to: photo(next.id), options: .atomic)
                    }
                }
            }
            guard missing.isEmpty else { throw DiaryFileError.unreadable }
            let before = store?.changes.last?.id
            guard save({ $0.update { $0 = header.diary } }) else { return false }
            lastLog = nil
            // A file equal to this diary makes no step, and then there is nothing to take back.
            let step = store?.changes.last?.id
            importStep = step == before ? nil : step
            return true
        } catch {
            problem = error is DecodingError ? DiaryFileError.unreadable.errorDescription : error.localizedDescription
            removeUnusedPhotos()
            return false
        }
    }

    var canUndoImport: Bool { importStep != nil && store?.changes.last?.id == importStep }

    func undoImport() {
        if canUndoImport, save({ $0.undo() }) { importStep = nil }
    }

    /// Nil for a meal restored from the store, which keeps no photo.
    func storedPhoto(_ entry: Entry) -> URL? {
        entry.photos.last.map(photo).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// The photo and the diary are written before the draft goes, so a failure loses neither.
    func log(_ reading: Reading, _ plate: Plate) -> Bool {
        guard let queue else { return false }
        do {
            if reading.isPhoto, !FileManager.default.fileExists(atPath: photo(reading.id).path) {
                try FileManager.default.copyItem(at: queue.photo(reading), to: photo(reading.id))
            }
        } catch {
            problem = error.localizedDescription
            return false
        }
        let saved = save { store in
            if let replaced = reading.replaces, store.snapshot.entries.contains(where: { $0.id == replaced }) {
                store.change(replaced, to: plate, makerID: Self.person, photos: [reading.id])
            } else {
                store.log(plate, id: reading.id, areaID: Self.food, makerID: Self.person, time: reading.eaten,
                          words: reading.said.joined(separator: ". "), photos: reading.isPhoto ? [reading.id] : [])
            }
        }
        guard saved, change({ try $0.remove(reading) }) else { return false }
        lastLog = reading
        return true
    }

    /// The draft comes back before the entry goes.
    func undoLog() {
        guard let reading = lastLog,
              change({ try $0.restore(reading, photo: reading.isPhoto ? Data(contentsOf: photo(reading.id)) : nil) })
        else { return }
        if save({ store in
            if let replaced = reading.replaces { store.undoMealChange(replaced) } else { store.remove(entry: reading.id) }
        }) { lastLog = nil }
    }

    func setGoal(_ split: Macros) -> UUID? {
        var id: UUID?
        return save { id = $0.setGoal(split, area: Self.food, maker: Self.person) } ? id : nil
    }

    func logAgain(_ plate: Plate) -> UUID? {
        let id = UUID()
        return save { $0.log(plate, id: id, areaID: Self.food, makerID: Self.person, time: Date()) } ? id : nil
    }

    /// A new draft from the same photo; the logged meal stays as it is until the draft replaces it.
    func readAgain(_ entry: Entry) -> UUID? {
        guard let last = entry.photos.last else { return nil }
        var id: UUID?
        change { id = try $0.add(photo: Data(contentsOf: photo(last)), replaces: entry.id) }
        return id
    }

    /// Nil, with the reason in `problem`, when Hermes cannot read the words now.
    func read(words: String) async -> [Food]? {
        problem = nil
        guard !locked else {
            problem = Self.lockedProblem
            return nil
        }
        guard let reader = hostReader else {
            problem = host.choice.none ? "No host reads words. Pick one under the profile." : "Connect your Hermes to read words."
            return nil
        }
        do { return try await reader.read(.words(words)) }
        catch {
            problem = error.localizedDescription
            return nil
        }
    }

    /// A draft of the scanned product, at its usual amount or 100 g.
    func scan(_ barcode: String) async -> UUID? {
        problem = nil
        do {
            guard let food = try await products.product(barcode: barcode) else {
                problem = "Open Food Facts has no numbers for this barcode."
                return nil
            }
            known = try await products.kept()
            let usual = memory.usualGrams(of: food.id)
            var id: UUID?
            change { id = try $0.add(barcode: barcode, item: MealItem(name: food.name, grams: Int(usual ?? 100),
                                                                      food: food, usual: usual != nil)) }
            return id
        } catch {
            problem = "The barcode could not be looked up. Scan it again later, or say what you ate."
            return nil
        }
    }

    /// Nothing is kept until the sample photo has been read.
    func connect(address: String, key: String) async -> Bool {
        connecting = true
        defer { connecting = false }
        problem = nil
        do {
            var next = HermesReader(address: try hermesURL(address), key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                    language: language, chats: chatBook)
            let model = await next.listedModel()
            if let model { next.model = model }
            try await next.checkSight(sample: Self.sample)
            try hermesKeychain.save(HermesConnection(address: next.address, key: next.key))
            pass?.cancel()
            reader = next
            locked = false
            try openQueue()
            host.forget(model: model)
            profile.clear()
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    func disconnect() {
        do {
            try hermesKeychain.delete()
            // Nothing more goes to a Hermes the person has left.
            pass?.cancel()
            host.forget(model: nil)
            profile.clear()
            reader = nil
            locked = false
            problem = nil
            try openQueue()
        } catch { problem = error.localizedDescription }
    }

    /// Runs in a task of its own: leaving the foreground must not abort a reading in flight.
    func readWaiting() async {
        if let pass { return await pass.value }
        if locked {
            loadKey()
            // The key can be read now; a connection that turns out to be gone leads to the demo.
            if !locked {
                if problem == Self.lockedProblem { problem = nil }
                if reader == nil {
                    do { try openQueue() } catch { problem = error.localizedDescription }
                }
            }
        }
        // Without a Hermes, the person's own meals wait; only the demo has a made-up host.
        guard !locked, let queue, let current = hostReader else { return }
        let reader = reader
        let task = Task {
            // The sample check's chat is in use while connecting.
            if !connecting { await reader?.deleteLeftoverChats() }
            do {
                try await queue.readWaiting(with: current)
                // Matching the table is slow enough that it is done once, not on every redraw.
                for reading in queue.readings where reading.plate == nil {
                    if let plate = plate(reading) { try queue.keep(plate, for: reading.id) }
                }
            } catch { problem = error.localizedDescription }
        }
        pass = task
        await task.value
        pass = nil
    }

    /// Who is asked: nobody when the person wants no host. The made-up host answers the demo only, never
    /// a person's own meal.
    var hostReader: HermesReader? {
        if host.choice.none || locked { return nil }
        var chosen = reader ?? (demo ? demoHost.reader(language: language) : nil)
        chosen?.picked = host.choice.picked
        return chosen
    }

    private func loadStoreKey() {
        do {
            link = try savedStore()
            storeLocked = false
        } catch { storeLocked = true }
    }

    /// Uses up the link's code. The phone's diary and the store's are then merged.
    func pair(_ pairing: PairLink, name: String) async {
        storeProblem = nil
        do {
            let next = try await client.pair(pairing, name: name)
            try storeKeychain.save(next)
            try adopt(next)
        } catch {
            storeProblem = error.localizedDescription
            return
        }
        await sync()
    }

    /// Takes up a new connection. Tests call it in place of `pair`, which needs the Keychain.
    func adopt(_ next: StoreLink) throws {
        link = next
        storeLocked = false
        lastCopied = nil
        try openQueue()
        save { $0.synced?.read = false }
    }

    /// What the profile card shows of agents, and its switches. Each throws what the store said.
    func agents() async throws -> Agents {
        guard let link else { return Agents() }
        return try await client.agents(link)
    }

    func addAgent(name: String, wake: String) async throws -> NewAgent {
        guard let link else { throw StoreError.unreachable }
        return try await client.addAgent(name: name, wake: wake, to: link)
    }

    func set(_ right: String, on: Bool, agent: Int) async throws {
        guard let link else { throw StoreError.unreachable }
        try await client.set(right, on: on, agent: agent, at: link)
    }

    func undo(change: Int) async throws {
        guard let link else { throw StoreError.unreachable }
        try await client.undo(change: change, at: link)
        await sync()
    }

    func answer(card: UUID, _ answer: String) {
        save { $0.answer(card: card, answer, area: Self.food, maker: Self.person) }
    }

    /// Keeps the diary on the phone and what the store already has.
    func disconnectStore() {
        do {
            try storeKeychain.delete()
            link = nil
            storeLocked = false
            storeProblem = nil
            try openQueue()
        } catch { storeProblem = error.localizedDescription }
    }

    /// Sends what waits, after taking in the store's records when this phone has just connected.
    func sync() async {
        if let syncPass { return await syncPass.value }
        if storeLocked {
            loadStoreKey()
            if !storeLocked {
                do { try openQueue() } catch { problem = error.localizedDescription }
            }
        }
        guard let link, store != nil else { return }
        let task = Task {
            do {
                let answered = try await copy(to: link)
                if answered, self.link == link { (lastCopied, storeProblem) = (Date(), nil) }
            } catch {
                if self.link == link { storeProblem = error.localizedDescription }
            }
            syncPass = nil
        }
        syncPass = task
        await task.value
    }

    /// Each answer is checked against the connection, which the person may have changed meanwhile.
    /// True when the store answered.
    private func copy(to link: StoreLink) async throws -> Bool {
        var answered = false
        let state = store?.synced
        var mark = state?.read == true && state?.store == link.store ? state?.mark : nil
        var pulled = try await client.records(link, since: mark ?? -1)
        // A store put back from a backup counts again from its older mark, so all of it is read and merged,
        // as on connecting.
        var putBack = false
        if let seen = mark, pulled.mark < seen {
            pulled = try await client.records(link)
            (mark, putBack) = (nil, true)
        }
        answered = true
        guard self.link == link, var merged = store else { return answered }
        if mark == nil || !pulled.records.isEmpty || pulled.mark != mark {
            let taken: [StoreRecord]
            if mark != nil {
                taken = try merged.take(pulled.records)
            } else {
                taken = try merged.restore(pulled.records, from: link.store)
                if putBack {
                    // Versions above the store's mark would hide its later changes.
                    let versions = merged.synced?.versions?.mapValues { min($0, pulled.mark) }
                    merged.synced?.versions = versions
                }
            }
            try merged.count(taken, item: item, by: Self.person)
            merged.synced?.mark = pulled.mark
            guard save({ $0 = merged }) else { throw CocoaError(.fileWriteUnknown) }
        }
        // Each version goes once a pass, so a record that never counts as sent cannot keep the loop alive.
        var tried: Set<String> = []
        while self.link == link, let waiting = try store?.waiting() {
            let batch = Array(waiting.filter { !tried.contains($0.key + ($0.hash ?? "")) }.prefix(200))
            if batch.isEmpty { break }
            tried.formUnion(batch.map { $0.key + ($0.hash ?? "") })
            guard save({ $0.sending(batch) }) else { break }
            let answer = try await client.write(batch, to: link)
            answered = true
            guard self.link == link, var next = store else { break }
            let refused = Set(answer.kept.map(\.key))
            next.sent(batch.filter { !refused.contains($0.key) }, versions: answer.versions)
            if !answer.kept.isEmpty {
                try next.count(next.take(answer.kept, forced: true), item: item, by: Self.person)
            }
            guard save({ $0 = next }) else { break }
        }
        return answered
    }

    /// Nil leaves the words in the field, so that nothing typed is lost.
    func add(words: String) -> UUID? {
        var id: UUID?
        change { id = try $0.add(words: words) }
        return id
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

/// The first line of an exported diary. Each further line is one photo, so that a year of photos
/// is never in memory at once.
private struct DiaryHeader: Codable {
    var healthr = 1
    /// The person's own diary, not the demo's.
    var own: Bool
    var photos: [UUID]
    var diary: Snapshot
}

private struct DiaryPhoto: Codable {
    var id: UUID
    var jpeg: Data
}

enum DiaryFileError: LocalizedError {
    case unreadable, needsHermes, demo

    var errorDescription: String? {
        switch self {
        case .unreadable: "This file is not a healthr diary, or it is incomplete. Nothing was changed."
        case .needsHermes: "This diary was kept with a Hermes or a home store. Connect yours first, then import it."
        case .demo: "This file holds the demo’s invented diary, so it was not put into yours."
        }
    }
}

// The views use iPhone controls; `Meals` above also builds on macOS, where its tests run.
#if os(iOS)
struct StoreSetup: View {
    let meals: Meals
    let health: Health

    var body: some View {
        Text("Your store").font(.title2)
        if let link = meals.link {
            Text("A copy of your diary is kept at \(link.address.host() ?? link.address.absoluteString).")
            if let time = meals.lastCopied {
                Text("Last copied \(time.formatted(date: .omitted, time: .shortened)).").foregroundStyle(.secondary)
            }
            Button("Disconnect", role: .destructive) { meals.disconnectStore() }.frame(minHeight: 44)
        } else if meals.storeLocked {
            Text("The saved store key cannot be read right now.")
        } else {
            Text("A home store keeps a second copy of your diary and gives it back to a new phone.")
            Text("To connect, open the link your store prints.").foregroundStyle(.secondary)
        }
        Text("Photos stay on this phone.").foregroundStyle(.secondary)
        if let problem = meals.storeProblem ?? (meals.link == nil ? nil : health.storeProblem) { Text(problem) }
    }
}

struct HermesSetup: View {
    let meals: Meals
    @Binding var address: String
    @Binding var key: String

    var body: some View {
        Text("Your Hermes").font(.title2)
        if meals.connected {
            Text(meals.locked ? Meals.lockedProblem : "Connected to \(meals.address)")
            Button("Disconnect", role: .destructive) { meals.disconnect() }
        }
        Text("This key opens all tools of that agent, including terminal commands. Use a Hermes profile without terminal, file and browser tools.")
        Text("Photos, sentences and questions go to that Hermes and to wherever its model runs, and so do your goal and your meals of the last two weeks. Hermes keeps your conversation, and a copy of each photo for about a day.")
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
        if let problem = meals.problem, !meals.locked || problem != Meals.lockedProblem { Text(problem) }
    }
}

struct MealPhotoPicker: View {
    let meals: Meals
    let added: (UUID) -> Void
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
                        var id: UUID?
                        if meals.change({ id = try $0.add(photo: data) }), let id { added(id) }
                    } catch { meals.problem = error.localizedDescription }
                }
            }
    }
}
#endif
