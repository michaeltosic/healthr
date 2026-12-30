import SwiftUI
import Speech
import AVFoundation

@main
struct HealthrApp: App {
    var body: some Scene {
        WindowGroup { HomeFrame() }
    }
}

struct HomeFrame: View {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var scenePhase
    @State private var flow = DemoFlow()
    @State private var words = ""
    @StateObject private var speech = SpeechInput()
    @State private var meal = DemoMeal()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blink = false
    @State private var store = LocalStore()
    @State private var goalDraft = GoalDraft()
    @State private var goalAnswers = 0
    @State private var openedMeal: UUID?
    @State private var storageError: String?
    @State private var meals = Meals.shared
    @State private var hermesAddress = ""
    @State private var hermesKey = ""
    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize = 32.0
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize = 54.0
    private let areaID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let makerID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    init() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-demo-card"),
           arguments.indices.contains(index + 1), let card = DemoCard(rawValue: arguments[index + 1]) {
            _flow = State(initialValue: DemoFlow(stack: [card]))
        }
        #endif
    }

    private var current: DemoCard? { flow.stack.last }
    private var background: Color { Color(uiColor: .systemBackground) }
    private var panel: Color { Color(uiColor: .secondarySystemBackground) }
    private var accent: Color { Color(red: 1, green: 0.66, blue: 0.25) }

    var body: some View {
        GeometryReader { geometry in
            let wide = width == .regular && geometry.size.width > 700
            Group {
                if wide {
                    HStack(spacing: 0) {
                        home
                        VStack(spacing: 0) { stage; dock }
                            .frame(width: min(geometry.size.width * 0.48, 560))
                    }
                } else {
                    VStack(spacing: 0) { stage; dock }
                }
            }
            .background(background)
            .tint(.primary)
            .onAppear {
                loadStore()
                #if DEBUG
                // Opens what a typed sentence opens, for checks that cannot type.
                let arguments = ProcessInfo.processInfo.arguments
                if let index = arguments.firstIndex(of: "-demo-words"), arguments.indices.contains(index + 1) {
                    words = arguments[index + 1]
                    send()
                }
                #endif
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { speech.end() }
            }
            // Meals that waited for Hermes are read when the app is in front, and again each minute.
            .task(id: scenePhase) {
                while scenePhase == .active && !Task.isCancelled {
                    await meals.readWaiting()
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
            .onReceive(speech.$transcript) { value in
                if !value.isEmpty { words = value }
            }
            .onReceive(speech.$error) { value in
                if let value { storageError = value }
            }
            .alert("Unable to complete action", isPresented: Binding(
                get: { storageError != nil },
                set: { if !$0 { storageError = nil } }
            )) { Button("OK") { storageError = nil } } message: { Text(storageError ?? "") }
        }
    }

    private var stage: some View {
        ZStack(alignment: .bottom) {
            if width != .regular { home }
            if let current {
                if width != .regular { Color.black.opacity(0.3).ignoresSafeArea() }
                card(current).padding(.horizontal, 8).padding(.top, 8)
            }
        }
        // Without a card the iPad column is empty; it must still hold the dock at the bottom.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("DEMO · INVENTED DATA").font(.caption).foregroundStyle(.secondary)
                Text(daySentence(goal: todaysGoal, eaten: eatenToday)).font(.system(size: headlineSize, weight: .light))
                Button { goalDraft = GoalDraft(); open(.goal) } label: {
                    GoalBand(goal: todaysGoal, eaten: eatenToday)
                        .padding().frame(maxWidth: .infinity, alignment: .leading)
                        .background(panel, in: RoundedRectangle(cornerRadius: 24))
                }.buttonStyle(.plain)
                Text("Today’s meals").font(.subheadline)
                let today = store.snapshot.meals(on: Date())
                if today.isEmpty { Text("Nothing logged yet.").foregroundStyle(.secondary) }
                ForEach(today) { entry in
                    Button { show(entry) } label: { MealRow(meal: entry) }.buttonStyle(.plain)
                }
                FoodNumbers(eaten: eatenToday)
                if let change = store.changes.last, Date().timeIntervalSince(change.time) <= 30 * 24 * 60 * 60 {
                    Button("Undo last demo change", action: undoChange)
                }
                HStack {
                    Button("Diary") { open(.diary) }
                    Spacer()
                    Button("Edit Home") { open(.blocks) }
                }.foregroundStyle(.primary)
                Button { open(.answer) } label: {
                    HStack(alignment: .top) {
                        face
                        VStack(alignment: .leading) {
                            Text("A note from Pip").font(.caption).foregroundStyle(.secondary)
                            Text("What would you like to keep track of today?")
                        }
                        Spacer()
                    }.padding().frame(maxWidth: .infinity, alignment: .leading)
                        .background(panel, in: RoundedRectangle(cornerRadius: 24))
                }.buttonStyle(.plain)
            }.padding(18)
        }
    }

    private var face: some View {
        ZStack {
            Circle().fill(Color.mint).frame(width: 36, height: 36)
            HStack(spacing: 7) {
                Capsule().frame(width: 3, height: blink ? 1 : 7)
                Capsule().frame(width: 3, height: blink ? 1 : 7)
            }.foregroundStyle(.black)
        }.accessibilityHidden(true)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 2).repeatForever(autoreverses: true)) { blink = true }
            }
    }

    private var dock: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button { open(.profile) } label: { face }.accessibilityLabel("Open Pip’s profile")
                TextField("Ask or tell Pip", text: $words)
                    .submitLabel(.send)
                    .onSubmit(send)
                Button { speech.toggle() } label: {
                    Image(systemName: speech.listening ? "stop.circle.fill" : "mic")
                }.accessibilityLabel(speech.listening ? "Stop speaking" : "Speak")
                Button(action: send) { Image(systemName: "arrow.up.circle.fill") }
                    .accessibilityLabel("Send")
            }
            .padding(.horizontal, 8).frame(height: 60)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            Button("Grab") { open(.camera) }
                .fontWeight(.semibold).foregroundStyle(.black)
                .padding(.horizontal, 18).frame(height: 60)
                .background(accent, in: Capsule())
        }.padding(.horizontal, 10).padding(.vertical, 8).background(background)
    }

    private func open(_ card: DemoCard) { flow.open(card) }
    private func close() { flow.close() }
    private func send() {
        let sentence = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty else { return }
        speech.end()
        let reply = GoalRules.read(sentence, current: todaysGoal, asking: current == .goal)
        if let draft = GoalDraft(reply, words: sentence) {
            goalDraft = draft
            goalAnswers += 1
            words = ""
            if current != .goal { open(.goal) }
            return
        }
        if meals.add(words: sentence) { words = "" }
        showReadings()
    }

    private var todaysGoal: Macros? { store.snapshot.goal(on: Date()).map { Macros(values: $0.values) } }
    private var eatenToday: Macros { store.snapshot.eaten(on: Date()) }

    private func show(_ entry: Entry) {
        openedMeal = entry.id
        open(.logged)
    }

    private func setGoal() {
        guard let split = goalDraft.split else { return close() }
        var id: UUID?
        if commit({ id = $0.setGoal(split, area: areaID, maker: makerID) }) {
            goalDraft = GoalDraft()
            goalDraft.setID = id
            goalAnswers += 1
        }
    }

    private func undoGoal() {
        guard let id = goalDraft.setID else { return }
        if commit({ $0.removeGoal(id) }) { goalDraft = GoalDraft() }
    }

    private func logAsFood(_ sentence: String) {
        if meals.add(words: sentence) {
            goalDraft = GoalDraft()
            close()
            showReadings()
        }
    }

    private func showReadings() {
        if current != .reading { open(.reading) }
    }

    private func card(_ card: DemoCard) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(card.rawValue.capitalized).font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .accessibilityLabel("Close card")
            }.padding()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    cardBody(card)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.bottom)
            }
            // A new answer on the goal card shows from the top; a stepper press must not scroll.
            .id(card == .goal ? goalAnswers : 0)
            Divider()
            if card == .meal {
                VStack {
                    Text("How much did you eat? \(meal.amount, specifier: "%.1f")×").font(.subheadline)
                    Slider(value: $meal.amountIndex, in: 0...Double(meal.shares.count - 1), step: 1)
                        .accessibilityLabel("How much did you eat?")
                        .accessibilityValue("\(meal.amount, specifier: "%.1f") times")
                }.padding(.horizontal).padding(.top, 8)
            }
            Button(card == .meal ? "Log" : actionTitle(card)) { action(card) }
                .frame(maxWidth: .infinity).frame(minHeight: 52)
                .foregroundStyle(card == .meal ? .black : background)
                .background(card == .meal ? accent : Color.primary, in: Capsule())
                .padding()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(panel, in: RoundedRectangle(cornerRadius: 30))
        .clipShape(RoundedRectangle(cornerRadius: 30))
    }

    @ViewBuilder private func cardBody(_ card: DemoCard) -> some View {
        switch card {
        case .camera:
            if meals.connected {
                MealPhotoPicker(meals: meals, added: showReadings).font(.title2)
                Text("Your Hermes lists the foods and grams.").foregroundStyle(.secondary)
            } else {
                demoPlate
                Text("Demo camera").font(.system(size: headlineSize, weight: .light))
                Text("Take a sample meal to explore the frame. No camera or photo is used.").foregroundStyle(.secondary)
                Button("Read a sample photo with the made-up host") {
                    if meals.change({ try $0.add(photo: Meals.sample) }) { showReadings() }
                }
            }
        case .meal:
            demoPlate.overlay(alignment: .bottomLeading) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(meal.calories)").font(.system(size: numberSize, weight: .light)).monospacedDigit()
                    Text("kcal").font(.caption)
                }.padding(.horizontal, 12).padding(.vertical, 4)
                    .foregroundStyle(.white).background(.black.opacity(0.8), in: Capsule())
                    .padding(10)
            }
            Text("Sample meal").font(.system(size: headlineSize, weight: .light))
            Text("Invented example · not counted until you log it").font(.caption).foregroundStyle(.secondary)
            PlateLines(plate: meal.macros, goal: todaysGoal, eaten: eatenToday, logged: false)
            ForEach(meal.rows.indices, id: \.self) { i in
                HStack {
                    VStack(alignment: .leading) {
                        Text(meal.rows[i].0)
                        Text("\(meal.rowCalories(meal.rows[i])) kcal").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button("−") { meal.adjust(i, direction: -1) }.frame(minWidth: 44, minHeight: 44).accessibilityLabel("Decrease \(meal.rows[i].0)")
                    Text("\(meal.rows[i].1) g").monospacedDigit()
                    Button("+") { meal.adjust(i, direction: 1) }.frame(minWidth: 44, minHeight: 44).accessibilityLabel("Increase \(meal.rows[i].0)")
                }.padding(.vertical, 8)
            }
            Text("What might be missing?")
            if !meal.rows.contains(where: { $0.0 == "Yogurt" }) {
                Button("Add yogurt · 100 g") { meal.rows.append(("Yogurt", 100)) }
            }
        case .answer:
            if !words.isEmpty { Text(words).padding().background(accent, in: RoundedRectangle(cornerRadius: 18)) }
            Text("This is an offline demo. Pip is a made-up host.").font(.system(size: 22, weight: .light))
            Button("Open a number") { open(.number) }
        case .number:
            Text("\(eatenToday.protein) g").font(.system(size: numberSize, weight: .light)).monospacedDigit().foregroundStyle(.pink)
            Text("Protein eaten today").foregroundStyle(.secondary)
            Text("Today     Trend     Pareto     Widget")
            Button("Edit this block") { open(.blocks) }
        case .blocks:
            Text("Build your Home").font(.system(size: 22, weight: .light))
            Text("Blocks and widgets use the same description.").foregroundStyle(.secondary)
        case .profile:
            HStack { face; Text("Pip").font(.system(size: headlineSize, weight: .light)) }
            Text(meals.connected ? "Meals are read by your Hermes" : "Made-up host · offline demo").foregroundStyle(.secondary)
            Button("Your Hermes") { open(.hermes) }
            Button("Meals to check") { open(.reading) }
            Button("Chats") { open(.chats) }
            Text("Model, rights, routines and skills")
        case .hermes:
            HermesSetup(meals: meals, address: $hermesAddress, key: $hermesKey)
        case .reading:
            ReadingList(meals: meals)
        case .chats:
            Text("Your conversations will appear here.").foregroundStyle(.secondary)
        case .diary:
            if store.snapshot.entries.isEmpty {
                Text("No demo entries yet.").foregroundStyle(.secondary)
            }
            ForEach(store.snapshot.entries) { entry in
                Text(entry.time, format: .dateTime.weekday().day().month()).font(.caption).foregroundStyle(.secondary)
                Button { show(entry) } label: { MealRow(meal: entry) }.buttonStyle(.plain)
            }
            Text("This diary contains invented data.").foregroundStyle(.secondary)
        case .goal:
            GoalCard(goal: store.snapshot.goal(on: Date()), eaten: eatenToday, draft: $goalDraft,
                     insight: store.snapshot.cards.compactMap(\.result).last, undo: undoGoal, logAsFood: logAsFood)
        case .logged:
            if let entry = store.snapshot.entries.first(where: { $0.id == openedMeal }) {
                MealRow(meal: entry)
                PlateLines(plate: Macros(values: entry.values), goal: store.snapshot.goal(on: entry.time).map { Macros(values: $0.values) },
                           eaten: store.snapshot.eaten(on: entry.time), logged: true)
            } else {
                Text("This meal is no longer in the diary.")
            }
        }
    }

    private var demoPlate: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22).fill(Color.gray.opacity(0.45))
            Circle().fill(Color.white.opacity(0.75)).padding(18)
            Circle().fill(Color.brown.opacity(0.65)).padding(40)
            HStack(spacing: 18) {
                ForEach(0..<3) { _ in Circle().fill(Color.pink.opacity(0.8)).frame(width: 20, height: 20) }
            }
        }.frame(height: 160).accessibilityLabel("Illustration of a sample meal")
    }

    private func actionTitle(_ card: DemoCard) -> String {
        switch card {
        case .camera: return meals.connected ? "Done" : "Take sample"
        case .profile: return "Open chats"
        case .hermes: return meals.connected ? "Done" : "Connect"
        case .goal: return goalDraft.split == nil ? "Done" : "Set this goal"
        default: return "Done"
        }
    }
    private func action(_ card: DemoCard) {
        switch card {
        case .camera:
            if meals.connected { close() } else { open(.meal) }
        case .profile: open(.chats)
        case .meal: saveMeal()
        case .goal: setGoal()
        case .hermes:
            if meals.connected { close() } else { connect() }
        default: close()
        }
    }

    private func connect() {
        guard !meals.connecting else { return }
        Task {
            if await meals.connect(address: hermesAddress, key: hermesKey) {
                hermesKey = ""
                await meals.readWaiting()
            }
        }
    }

    private var storeURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("demo.json")
    }

    private var demoArea: Area { Area(id: areaID, name: "Demo", color: "pink", kinds: ["meal"]) }

    private func loadStore() {
        do {
            if FileManager.default.fileExists(atPath: storeURL.path) {
                store = try LocalStore.load(from: storeURL)
            } else {
                store = .demo(area: demoArea, maker: makerID)
            }
        } catch { storageError = error.localizedDescription }
    }

    /// Shows a change only once it is on disk.
    @discardableResult
    private func commit(_ edit: (inout LocalStore) -> Void) -> Bool {
        var next = store
        edit(&next)
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try next.save(to: storeURL)
            store = next
            return true
        } catch {
            storageError = error.localizedDescription
            return false
        }
    }

    private func undoChange() {
        commit { $0.undo() }
    }

    private func saveMeal() {
        let saved = commit { store in
            store.update { snapshot in
                if !snapshot.areas.contains(where: { $0.id == areaID }) { snapshot.areas.append(demoArea) }
                var values = Dictionary(meal.rows.map { ($0.0, Double($0.1) * meal.amount) }, uniquingKeysWith: +)
                values.merge(meal.macros.values) { $1 }
                snapshot.entries.append(Entry(id: UUID(), areaID: areaID, time: Date(), kind: "meal", values: values,
                                              words: "Sample meal", photos: [], makerID: makerID, earlierVersionID: nil))
            }
        }
        if saved { flow.finish() }
    }
}

@MainActor
final class SpeechInput: ObservableObject {
    @Published var transcript = ""
    @Published var listening = false
    @Published var error: String?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var sessionActive = false
    private var requestID = UUID()

    func toggle() {
        if listening { end(); return }
        requestID = UUID()
        let currentID = requestID
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard self.requestID == currentID else { return }
                guard status == .authorized else { self.error = "Speech recognition is not available."; return }
                AVAudioApplication.requestRecordPermission { allowed in
                    DispatchQueue.main.async {
                        guard self.requestID == currentID else { return }
                        guard allowed else { self.error = "Microphone access is not available."; return }
                        self.start()
                    }
                }
            }
        }
    }

    func end() {
        requestID = UUID()
        if listening || sessionActive || tapInstalled { stop() }
    }

    private func start() {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            error = "On-device speech recognition is not available. You can type instead."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            sessionActive = true
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            self.request = request
            let input = engine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
            }
            tapInstalled = true
            engine.prepare()
            try engine.start()
            transcript = ""
            listening = true
            task = recognizer.recognitionTask(with: request) { result, failure in
                DispatchQueue.main.async {
                    guard self.listening else { return }
                    if let result { self.transcript = result.bestTranscription.formattedString }
                    if failure != nil || result?.isFinal == true { self.stop() }
                    if failure != nil { self.error = "Speech could not be recognized. You can type instead." }
                }
            }
        } catch {
            stop()
            self.error = "The microphone could not start. You can type instead."
        }
    }

    private func stop() {
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        listening = false
        if sessionActive {
            do {
                try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                sessionActive = false
            } catch {
                self.error = "The microphone session could not be closed."
            }
        }
    }
}
