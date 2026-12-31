import SwiftUI
import Speech
import AVFoundation

@main
struct HealthrApp: App {
    // iOS starts the app in the background for new Apple Health data only if it listens from the launch.
    init() {
        Reminders.shared.start()
        Health.shared.diary = {
            // Locked, the diary and the Hermes key cannot be read, and Meals must not start up without them.
            guard UIApplication.shared.isProtectedDataAvailable, let snapshot = Meals.shared.store?.snapshot else { return nil }
            return (snapshot, !Meals.shared.demo)
        }
        // Asked at each send, after `diary` has found the device unlocked.
        Health.shared.home = { Meals.shared.link.map { StoreDays(link: $0) } }
        Health.shared.observe()
    }

    var body: some Scene {
        WindowGroup { HomeFrame() }
            .backgroundTask(.appRefresh(Reminders.taskID)) {
                await Reminders.shared.askForBackgroundRefresh()
                await Reminders.shared.refresh()
            }
    }
}

struct HomeFrame: View {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var scenePhase
    @State private var flow = DemoFlow()
    @State private var words = ""
    @StateObject private var speech = SpeechInput()
    @State private var meal = MealSession()
    @StateObject private var camera = Camera()
    @State private var holding = false
    @State private var logged: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blink = false
    @State private var goalDraft = GoalDraft()
    @State private var goalAnswers = 0
    @State private var storageError: String?
    @State private var pairing: PairLink?
    @State private var meals = Meals.shared
    @State private var hermesAddress = ""
    @State private var hermesKey = ""
    @State private var health = Health.shared
    @State private var shown = Metric.protein
    @State private var numberFace = "today"
    /// The agent that offered the block the number card was opened from.
    @State private var shownBy: String?
    @State private var selectedBlock: UUID?
    @ScaledMetric(relativeTo: .largeTitle) private var headlineSize = 32.0
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize = 54.0

    init() {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-demo-card"),
           arguments.indices.contains(index + 1), let card = DemoCard(rawValue: arguments[index + 1]) {
            _flow = State(initialValue: DemoFlow(stack: [card]))
        }
        if let index = arguments.firstIndex(of: "-demo-number"), arguments.indices.contains(index + 2),
           let metric = Metric(rawValue: arguments[index + 1]) {
            _shown = State(initialValue: metric)
            _numberFace = State(initialValue: arguments[index + 2])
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
            // The primary tint is white in dark mode, which would hide a switched-on switch's white knob.
            .toggleStyle(SwitchToggleStyle(tint: .green))
            .remindsBeforeMeals(meals)
            #if DEBUG
            // Connects as the Connect button does, for checks that cannot tap.
            .onAppear {
                let arguments = ProcessInfo.processInfo.arguments
                if let index = arguments.firstIndex(of: "-store-link"), arguments.indices.contains(index + 1),
                   let url = URL(string: arguments[index + 1]), let link = try? PairLink(url) {
                    connect(store: link)
                }
            }
            #endif
            #if DEBUG
            // Opens what a typed sentence opens, for checks that cannot type.
            .onAppear {
                #if targetEnvironment(simulator)
                if ProcessInfo.processInfo.arguments.contains("-seed-health") {
                    Task {
                        do { try await health.seedSimulator() } catch { storageError = error.localizedDescription }
                    }
                }
                #endif
                let arguments = ProcessInfo.processInfo.arguments
                if arguments.contains("-open-meal"), let entry = meals.store?.snapshot.entries.last { show(.logged(entry.id)) }
                if let index = arguments.firstIndex(of: "-demo-words"), arguments.indices.contains(index + 1) {
                    words = arguments[index + 1]
                    send()
                }
            }
            #endif
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { speech.end(); meal.save() }
            }
            // The store's link. Any page or app can open one, so nothing is sent before the person agrees.
            .onOpenURL { url in
                do { pairing = try PairLink(url) } catch { storageError = error.localizedDescription }
            }
            .alert("Connect to this store?", isPresented: Binding(
                get: { pairing != nil },
                set: { if !$0 { pairing = nil } }
            ), presenting: pairing) { link in
                Button("Connect") { connect(store: link) }
                Button("Cancel", role: .cancel) {}
            } message: { link in
                Text("\(meals.link == nil ? "" : "This replaces your present store. ")Your diary, without photos, is copied to \(link.address.host() ?? link.address.absoluteString), and what that store holds is added here.")
            }
            // The Action button's shortcut.
            .onChange(of: GrabRequest.shared.pending, initial: true) { _, pending in
                guard pending else { return }
                GrabRequest.shared.pending = false
                if current != .camera { open(.camera) }
            }
            // Meals that waited for Hermes are read when the app is in front, and again each minute.
            .task(id: scenePhase) {
                if scenePhase == .active {
                    await health.refresh()
                }
                // The store's sends run on their own: one that does not answer must not hold up waiting meals.
                if scenePhase == .active { Task { await health.sync() } }
                while scenePhase == .active && !Task.isCancelled {
                    Task { await meals.sync() }
                    await meals.readWaiting()
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
            // Apple Health follows a meal as soon as it is logged, corrected or taken back.
            .onChange(of: meals.store?.snapshot.entries) { Task { await health.sync() } }
            // A problem with Apple Health is told like any other.
            .onChange(of: health.problem) { _, value in
                if let value { storageError = value; health.problem = nil }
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
                // Home stays in reach while its blocks are edited.
                if width != .regular && current != .blocks { Color.black.opacity(0.3).ignoresSafeArea() }
                card(current).padding(.horizontal, 8).padding(.top, 8)
            }
        }
        // Without a card the iPad column is empty; it must still hold the dock at the bottom.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var home: some View {
        ScrollViewReader { scroll in
            homeScroll
                // The blocks being edited come into view above the Edit Home card.
                .task(id: current == .blocks) { if current == .blocks { scroll.scrollTo("blocks", anchor: .top) } }
        }
    }

    private var homeScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if meals.demo {
                    Text(health.reads.isEmpty ? "DEMO · INVENTED DATA" : "DEMO MEALS · INVENTED").font(.caption).foregroundStyle(.secondary)
                }
                Text(daySentence(goal: todaysGoal, eaten: eatenToday)).font(.system(size: headlineSize, weight: .light))
                Button { goalDraft = GoalDraft(); open(.goal) } label: {
                    GoalBand(goal: todaysGoal, eaten: eatenToday)
                        .padding().frame(maxWidth: .infinity, alignment: .leading)
                        .background(panel, in: RoundedRectangle(cornerRadius: 24))
                }.buttonStyle(.plain)
                Text("Today’s meals").font(.subheadline)
                let today = meals.store?.snapshot.meals(on: Date()) ?? []
                if today.isEmpty { Text("Nothing logged yet.").foregroundStyle(.secondary) }
                ForEach(today) { entry in
                    Button { show(.logged(entry.id)) } label: { MealRow(meal: entry) }.buttonStyle(.plain)
                }
                NumberBlocks(figures: figures, selected: current == .blocks ? selectedBlock : nil) { block in
                    if current == .blocks { selectedBlock = block.id; return }
                    guard let metric = block.number.flatMap(Metric.init(rawValue:)) else { return }
                    showNumber(metric, block.face, by: block.by)
                }.id("blocks")
                if meals.lastLog != nil {
                    Button("Undo last log", action: meals.undoLog).frame(minHeight: 44)
                }
                DraftList(meals: meals) { show(.draft($0)) }
                HStack {
                    Button("Diary") { open(.diary) }
                    Spacer()
                    Button("Apple Health") { open(.health) }
                    Spacer()
                    Button("Edit Home") { selectedBlock = nil; open(.blocks) }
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
                // Room to scroll the last block clear of the Edit Home card.
                .padding(.bottom, current == .blocks && width != .regular ? 348 : 0)
        }
        #if targetEnvironment(simulator)
        // For pictures of the lower blocks, which checks without touch cannot scroll to.
        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-home-bottom") ? .bottom : .top)
        #endif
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
        VStack(spacing: 0) {
            if flow.stack.isEmpty { ReminderCard(meals: meals, accent: accent) { AgentCard(meals: meals, accent: accent) } }
            field
        }.background(background)
    }

    private var field: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button { open(.profile) } label: { face }.accessibilityLabel("Open Pip’s profile")
                TextField(current == .meal ? (meal.selected == nil ? "Add or correct" : "What is it instead?") : "Ask or tell Pip", text: $words)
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
            Text("Grab")
                .fontWeight(.semibold).foregroundStyle(.black)
                .padding(.horizontal, 18).frame(height: 60)
                .background(accent, in: Capsule())
                .contentShape(Capsule())
                .onTapGesture(perform: grab)
                .onLongPressGesture(minimumDuration: 0.4) {
                    holding = true
                    speech.toggle()
                } onPressingChanged: { pressing in
                    guard !pressing, holding else { return }
                    holding = false
                    speech.finish(send)
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, grab)
                .accessibilityAction(named: speech.listening ? "Stop speaking" : "Speak your meal") {
                    if speech.listening { speech.finish(send) } else { speech.toggle() }
                }
        }.padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func open(_ card: DemoCard) {
        if card == .camera { logged = nil }
        flow.open(card)
    }
    /// Leaves the meal card for the diary it was opened from, or else for Home.
    private func finishMeal() {
        if flow.stack.contains(.diary) || flow.stack.contains(.number) { flow.close() } else { flow.finish() }
    }
    private func close() {
        if current == .meal { meal.save() }
        flow.close()
    }
    private func send() {
        let sentence = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty else { return }
        speech.end()
        if current == .meal {
            Task { if await meal.say(sentence), words.trimmingCharacters(in: .whitespacesAndNewlines) == sentence { words = "" } }
        } else if let draft = GoalDraft(GoalRules.read(sentence, current: todaysGoal, asking: current == .goal), words: sentence) {
            goalDraft = draft
            goalAnswers += 1
            words = ""
            if current != .goal { open(.goal) }
        } else if let id = meals.add(words: sentence) {
            words = ""
            show(.draft(id))
        }
    }

    private var todaysGoal: Macros? { meals.store?.snapshot.goal(on: Date()).map { Macros(values: $0.values) } }
    private var eatenToday: Macros { figures.food(on: Date()) ?? Macros() }
    private var figures: Figures {
        Figures(health: health.days, reads: health.reads, snapshot: meals.store?.snapshot ?? Snapshot(),
                real: !meals.demo, countsFrom: meals.demo ? nil : health.countsFrom)
    }

    private func showNumber(_ metric: Metric, _ face: String, by maker: String? = nil) {
        shownBy = maker
        shown = metric
        numberFace = face
        open(.number)
    }

    private func setGoal() {
        guard let split = goalDraft.split else { return close() }
        if let id = meals.setGoal(split) {
            goalDraft = GoalDraft()
            goalDraft.setID = id
            goalAnswers += 1
        } else {
            storageError = meals.problem
        }
    }

    private func undoGoal() {
        guard let id = goalDraft.setID else { return }
        if meals.save({ $0.removeGoal(id) }) { goalDraft = GoalDraft() } else { storageError = meals.problem }
    }

    private func logAsFood(_ sentence: String) {
        guard let id = meals.add(words: sentence) else { return storageError = meals.problem }
        goalDraft = GoalDraft()
        close()
        show(.draft(id))
    }

    private func show(_ target: MealSession.Target) {
        meal.open(target)
        // One meal card at a time, so closing it leads back to Home or the diary.
        flow.stack.removeAll { $0 == .meal || $0 == .camera }
        open(.meal)
    }

    private func grab() {
        guard current == .camera else { return open(.camera) }
        if meals.demo { takeSample() }
        else if Camera.available { camera.capture() }
    }

    private func takeSample() {
        var id: UUID?
        if meals.change({ id = try $0.add(photo: Meals.sample) }), let id { show(.draft(id)) }
    }

    private func card(_ card: DemoCard) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(cardTitle(card)).font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .accessibilityLabel("Close card")
            }.padding()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    cardBody(card)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.bottom)
            }
            #if targetEnvironment(simulator)
            // For pictures of the foot of a card, which checks without touch cannot scroll to.
            .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-card-bottom") ? .bottom : .top)
            #endif
            // A new answer on the goal card shows from the top; a stepper press must not scroll.
            .id(card == .goal ? goalAnswers : 0)
            Divider()
            if card == .number { FacePicker(face: $numberFace).padding(.horizontal).padding(.top, 8) }
            if card == .meal {
                MealFoot(session: meal, done: finishMeal)
            } else {
                Button(actionTitle(card)) { action(card) }
                    .frame(maxWidth: .infinity).frame(minHeight: 52)
                    .foregroundStyle(background)
                    .background(Color.primary, in: Capsule())
                    .padding()
            }
        }
        // Edit Home is a small card, so that Home shows above it.
        .frame(maxWidth: .infinity, maxHeight: card == .blocks ? 340 : .infinity)
        .background(panel, in: RoundedRectangle(cornerRadius: 30))
        .clipShape(RoundedRectangle(cornerRadius: 30))
    }

    @ViewBuilder private func cardBody(_ card: DemoCard) -> some View {
        switch card {
        case .camera:
            cameraCard
        case .meal:
            MealCard(session: meal, opened: show, done: finishMeal)
        case .answer:
            if !words.isEmpty { Text(words).padding().background(accent, in: RoundedRectangle(cornerRadius: 18)) }
            Text("This is an offline demo. Pip is a made-up host.").font(.system(size: 22, weight: .light))
            Button("Open a number") { showNumber(.protein, "today") }
        case .number:
            if let shownBy { Text("Added by \(shownBy)").font(.caption).foregroundStyle(.secondary) }
            NumberCard(metric: shown, face: numberFace, figures: figures,
                       turnOn: { kind in Task { await health.turnOn(kind) } },
                       setGoal: { value, gain in
                           if !meals.save({ $0.setTarget(shown, value, gain: gain, area: Meals.food, maker: Meals.person) }) {
                               storageError = meals.problem
                           }
                       },
                       open: { show(.logged($0)) })
                .id(shown)
        case .blocks:
            EditHomeCard(home: meals.store?.snapshot.home ?? Snapshot.firstHome, selected: $selectedBlock) { edit in
                if !meals.save({ $0.update { $0.editHome(edit) } }) { storageError = meals.problem }
            }
        case .health:
            HealthCard(health: health, connected: !meals.demo)
        case .profile:
            HStack { face; Text("Pip").font(.system(size: headlineSize, weight: .light)) }
            Text(meals.connected ? "Meals are read by your Hermes" : meals.demo ? "Made-up host · offline demo" : "Connect your Hermes to read meals")
                .foregroundStyle(.secondary)
            Button("Your Hermes") { open(.hermes) }
            Button("Apple Health") { open(.health) }
            Button("Your store") { open(.store) }
            Button("Chats") { open(.chats) }
            Text("Model, routines and skills")
            Button("Credits and privacy") { open(.about) }
            AgentsSection(meals: meals)
        case .about:
            AboutCard()
        case .hermes:
            HermesSetup(meals: meals, address: $hermesAddress, key: $hermesKey)
        case .store:
            StoreSetup(meals: meals, health: health)
        case .chats:
            Text("Your conversations will appear here.").foregroundStyle(.secondary)
        case .diary:
            DiaryList(meals: meals) { show(.logged($0)) }
            DiaryTransfer(meals: meals)
        case .goal:
            GoalCard(goal: meals.store?.snapshot.goal(on: Date()), eaten: eatenToday, draft: $goalDraft,
                     insight: meals.store?.snapshot.cards.filter { $0.by == nil }.compactMap(\.result).last, undo: undoGoal, logAsFood: logAsFood)
        }
    }

    @ViewBuilder private var cameraCard: some View {
        if let id = logged, let entry = meals.store?.snapshot.entries.first(where: { $0.id == id }) {
            HStack {
                Text("Logged \(Int(entry.values["kcal"] ?? 0)) kcal.")
                Spacer()
                Button("Undo") { meals.save { $0.remove(entry: id) } }.frame(minWidth: 44, minHeight: 44)
            }.padding(.horizontal).background(background, in: Capsule())
        }
        if meals.demo {
            demoPlate
            Text("Demo camera").font(.system(size: headlineSize, weight: .light))
            Text("Take a sample meal to explore. No camera or photo of yours is used.").foregroundStyle(.secondary)
        } else if Camera.available {
            CameraView(session: camera.session)
                .frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 22))
                .accessibilityLabel("Camera. A barcode in view is read by itself.")
                .onAppear {
                    camera.photo = { data in
                        var id: UUID?
                        if meals.change({ id = try $0.add(photo: data) }), let id { show(.draft(id)) }
                    }
                    camera.failed = { meals.problem = $0.localizedDescription }
                    camera.barcode = { code in
                        Task { if let id = await meals.scan(code), current == .camera { show(.draft(id)) } }
                    }
                    camera.start()
                }
                .onDisappear { camera.stop() }
            if camera.denied { Text("Camera access is off. Allow it in Settings, or choose a photo.") }
        }
        if !meals.demo { MealPhotoPicker(meals: meals) { show(.draft($0)) }.frame(minHeight: 44) }
        if let problem = meals.problem { Text(problem) }
        let usual = meals.store?.snapshot.usualMeals ?? []
        if !usual.isEmpty {
            Text("Your usual meals, one tap logs one").font(.subheadline)
            ForEach(usual) { item in
                Button { logged = meals.logAgain(item.plate) } label: {
                    HStack {
                        Text(item.plate.title).multilineTextAlignment(.leading)
                        Spacer()
                        Text("\(Int(item.plate.values["kcal"] ?? 0)) kcal").font(.callout).monospacedDigit()
                    }.padding(.horizontal, 14).frame(minHeight: 52)
                        .background(background, in: RoundedRectangle(cornerRadius: 18))
                }.buttonStyle(.plain)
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

    private func cardTitle(_ card: DemoCard) -> String {
        switch card {
        case .number: return shown.title
        case .blocks: return "Edit Home"
        case .health: return "Apple Health"
        case .about: return "Credits and privacy"
        default: return card.rawValue.capitalized
        }
    }

    private func actionTitle(_ card: DemoCard) -> String {
        switch card {
        case .camera: return meals.demo ? "Take sample" : Camera.available ? "Take photo" : "Done"
        case .profile: return "Open chats"
        case .hermes: return meals.connected ? "Done" : "Connect"
        case .goal: return goalDraft.split == nil ? "Done" : "Set this goal"
        default: return "Done"
        }
    }
    private func action(_ card: DemoCard) {
        switch card {
        case .camera: if !meals.demo && !Camera.available { close() } else { grab() }
        case .profile: open(.chats)
        case .goal: setGoal()
        case .hermes:
            if meals.connected { close() } else { connect() }
        default: close()
        }
    }

    private func connect(store link: PairLink) {
        flow.finish()
        open(.store)
        Task {
            await meals.pair(link, name: UIDevice.current.model)
            await health.sync()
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
    private var finished: (() -> Void)?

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

    /// Stops listening and calls `then` once the last words are in.
    func finish(_ then: @escaping () -> Void) {
        guard listening else { return end() }
        finished = then
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        request?.endAudio()
    }

    func end() {
        finished = nil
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
            try input.installAudioTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(AVAudioPCMBuffer(copying: buffer))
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
                    guard failure != nil || result?.isFinal == true else { return }
                    let finished = self.finished
                    self.finished = nil
                    self.stop()
                    if failure != nil { self.error = "Speech could not be recognized. You can type instead." }
                    else { finished?() }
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
