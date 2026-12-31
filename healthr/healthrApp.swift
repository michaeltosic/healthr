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
        Health.shared.changed = { WidgetFeed.publish() }
        // The diary also changes while Meals.shared is being made, so publishing waits until it is there.
        Meals.changed = { Task { WidgetFeed.publish() } }
        Health.shared.observe()
    }

    var body: some Scene {
        WindowGroup { HomeFrame() }
            .backgroundTask(.appRefresh(Reminders.taskID)) {
                await Reminders.shared.askForBackgroundRefresh()
                // What an agent wrote since the app was last open belongs on the next reminder.
                await Meals.shared.sync()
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
    @State private var goalDraft = GoalDraft()
    @State private var goalAnswers = 0
    @State private var goalAsking: Task<Void, Never>?
    /// The draft of the app's own rules, shown when the host is not waited for.
    @State private var ownDraft = GoalDraft()
    @State private var goalNote: String?
    @State private var folded = false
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
    /// The block the number card was opened from, which its Widget face makes a widget of.
    @State private var shownBlock: UUID?
    @State private var selectedBlock: UUID?
    @State private var placed: Set<UUID> = []
    @State private var partsNote: String?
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
                // What a yes did can be taken back until the person leaves the app.
                if phase == .background { meals.host.dismiss() }
            }
            // The store's link. Any page or app can open one, so nothing is sent before the person agrees.
            .onOpenURL { url in
                // A widget's own links. "home" is that of a widget whose block is gone.
                if url.scheme == "healthr" && url.host() == "home" { return flow.finish() }
                if url.scheme == "healthr" && url.host() == "block" {
                    if let id = UUID(uuidString: url.lastPathComponent),
                       let block = meals.store?.snapshot.home.first(where: { $0.id == id }) {
                        flow.finish()
                        tap(block)
                    }
                    return
                }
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
                    Task { await meals.host.checkIn() }
                    await meals.readWaiting()
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
            .onChange(of: meals.host.noParts) {
                partsNote = "\(HostChat.noPart) These are the parts."
                if current != .parts { open(.parts) }
            }
            // The widgets' copy may be older than the diary.
            .onAppear { WidgetFeed.publish() }
            // Apple Health follows a meal as soon as it is logged, corrected or taken back.
            .onChange(of: meals.store?.snapshot.entries) {
                Task { await health.sync() }
                Task { await meals.host.checkIn() }
            }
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
                if figures.uncounted(on: Date()) > 0,
                   let meal = meals.store?.snapshot.meals(on: Date()).first(where: { $0.uncounted > 0 }) {
                    Button { openLogged(meal.id) } label: {
                        UncountedNote(count: figures.uncounted(on: Date())).font(.headline).frame(minHeight: 44)
                    }.buttonStyle(.plain)
                }
                // The goal band stands above today's meals while it is the first block.
                // The sentence's own note stands right above the band, which does not repeat it.
                if let first = blocks.first, first.isGoal { homeBlocks([first], noted: true) }
                // Advice runs out by the clock alone.
                TimelineView(.everyMinute) { context in
                    if let advice = meals.store?.snapshot.advice(at: context.date) {
                        AgentAdvice(card: advice)
                            .padding().frame(maxWidth: .infinity, alignment: .leading)
                            .background(panel, in: RoundedRectangle(cornerRadius: 24))
                    }
                }
                Text("Today’s meals").font(.subheadline)
                let today = meals.store?.snapshot.meals(on: Date()) ?? []
                if today.isEmpty { Text("Nothing logged yet.").foregroundStyle(.secondary) }
                ForEach(today) { entry in
                    Button { openLogged(entry.id) } label: { MealRow(meal: entry) }.buttonStyle(.plain)
                }
                homeBlocks(blocks.first?.isGoal == true ? Array(blocks.dropFirst()) : blocks).id("blocks")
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
                if !meals.host.choice.none, let said = meals.host.talk.turns.last(where: { !$0.you }) {
                    Button { open(.answer) } label: {
                        HStack(alignment: .top) {
                            HostFace(choice: meals.host.choice)
                            VStack(alignment: .leading) {
                                Text("From \(meals.host.name)").font(.caption).foregroundStyle(.secondary)
                                Text(said.text).lineLimit(3).multilineTextAlignment(.leading)
                            }
                            Spacer()
                        }.padding().frame(maxWidth: .infinity, alignment: .leading)
                            .background(panel, in: RoundedRectangle(cornerRadius: 24))
                    }.buttonStyle(.plain)
                }
            }.padding(18)
                // Room to scroll the last block clear of the Edit Home card.
                .padding(.bottom, current == .blocks && width != .regular ? 348 : 0)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 36 } action: { folded = $1 }
        #if targetEnvironment(simulator)
        // For pictures of the lower blocks, which checks without touch cannot scroll to.
        .defaultScrollAnchor(ProcessInfo.processInfo.arguments.contains("-home-bottom") ? .bottom : .top)
        #endif
    }

    private var blocks: [Block] { meals.store?.snapshot.home ?? Snapshot.firstHome }

    private func homeBlocks(_ blocks: [Block], noted: Bool = false) -> some View {
        var figures = figures
        figures.noted = noted
        return HomeBlocks(blocks: blocks, figures: figures, selected: current == .blocks ? selectedBlock : nil) { block in
            if current == .blocks { selectedBlock = block.id } else { tap(block) }
        }
    }

    /// Opens what a block is about: its number's card, the goal, the diary for photos or the host's words.
    private func tap(_ block: Block) {
        let part = block.parts.compactMap(Part.init).first
        if block.isGoal {
            goalDraft = GoalDraft()
            open(.goal)
        } else if let metric = block.metric ?? block.parts.compactMap(Part.init).compactMap(\.metric).first {
            showNumber(metric, block.number == nil ? "today" : block.face, block: block)
        } else {
            open(part?.kind == .note ? .answer : .diary)
        }
    }

    private var dock: some View {
        VStack(spacing: 0) {
            if flow.stack.isEmpty {
                ReminderCard(meals: meals, accent: accent) {
                    HostDock(meals: meals, accent: accent, folded: $folded, openDraft: { show(.draft($0)) }) {
                        AgentCard(meals: meals, accent: accent)
                    }
                }
            }
            field
        }.background(background)
    }

    private var field: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button { open(.profile) } label: { HostFace(choice: meals.host.choice) }.accessibilityLabel("Open profile")
                TextField(current == .meal ? (meal.selected == nil ? "Add or correct" : "What is it instead?")
                          : current == .chats && meals.profile.canReply ? (meals.profile.copies ? "Reply in a copy" : "Reply to this chat")
                          : meals.host.choice.none ? "Tell me what you ate" : "Ask or tell \(meals.host.name)", text: $words)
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
        if current == .goal { useOwnGoal() }
        if current == .chats { meals.profile.close() }
        flow.close()
    }
    private func send() {
        let sentence = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty else { return }
        speech.end()
        if current == .chats && meals.profile.canReply {
            Task { if await meals.profile.reply(sentence), words.trimmingCharacters(in: .whitespacesAndNewlines) == sentence { words = "" } }
        } else if current == .meal {
            Task { if await meal.say(sentence), words.trimmingCharacters(in: .whitespacesAndNewlines) == sentence { words = "" } }
        } else if let draft = GoalDraft(GoalRules.read(sentence, current: todaysGoal, asking: current == .goal), words: sentence) {
            words = ""
            proposeGoal(sentence, own: draft)
            if current != .goal { open(.goal) }
        } else if Spoken.asksForBlock(sentence) && !meals.host.there {
            words = ""
            partsNote = "A sentence needs a host. Pick the parts instead."
            if current != .parts { open(.parts) }
        } else if isForHost(sentence) {
            words = ""
            if current != .answer { open(.answer) }
            if let id = meals.host.answer(sentence) { show(.draft(id)) }
        } else if let id = meals.add(words: sentence) {
            words = ""
            show(.draft(id))
        }
    }

    /// Words that say something was eaten are always food. Otherwise a question, or an answer to the
    /// conversation or card in view, goes to the host.
    private func isForHost(_ sentence: String) -> Bool {
        if Spoken.isMeal(sentence) { return false }
        if current == .answer || current == .chats || Spoken.isQuestion(sentence) { return true }
        return flow.stack.isEmpty && !meals.host.choice.none && meals.host.talk.card != nil
    }

    /// A host proposes the split when there is one; the app's own rules stand in when it cannot.
    private func proposeGoal(_ sentence: String, own: GoalDraft) {
        goalAsking?.cancel()
        goalAsking = nil
        goalNote = nil
        goalAnswers += 1
        guard meals.host.there else {
            goalDraft = own
            return
        }
        ownDraft = own
        goalDraft = GoalDraft()
        goalDraft.words = sentence
        goalAsking = Task {
            let split = await meals.host.proposeGoal(sentence)
            // A stepper press in the meantime counts more than a late answer.
            guard !Task.isCancelled else { return }
            goalAsking = nil
            guard goalDraft.split == nil else { return }
            goalDraft = own
            if let split {
                goalDraft.split = split == todaysGoal ? nil : split
                goalDraft.question = split == todaysGoal ? "That is your goal already." : nil
                goalNote = "\(meals.host.name) proposes this."
            } else {
                goalNote = "\(meals.host.problem ?? "\(meals.host.name) sent no split.") This is the app’s own reading."
            }
            goalAnswers += 1
        }
    }

    private func useOwnGoal() {
        guard goalAsking != nil else { return }
        goalAsking?.cancel()
        goalAsking = nil
        meals.host.stop()
        if goalDraft.split == nil { goalDraft = ownDraft }
    }

    private var todaysGoal: Macros? { meals.store?.snapshot.goal(on: Date()).map { Macros(values: $0.values) } }
    private var eatenToday: Macros { figures.food(on: Date()) ?? Macros() }
    private var figures: Figures { WidgetFeed.figures() }

    private func showNumber(_ metric: Metric, _ face: String, block: Block? = nil, by maker: String? = nil) {
        shownBy = block?.by ?? maker
        shownBlock = block?.id
        shown = metric
        numberFace = face
        open(.number)
    }

    private func editHome(_ edit: (inout [Block]) -> Void) {
        if !meals.save({ $0.update { $0.editHome(edit) } }) { storageError = meals.problem }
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

    /// Opens a meal from beside its total, on the first food that total leaves out.
    private func openLogged(_ id: UUID) {
        show(.logged(id))
        meal.showUncounted()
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
                if card == .profile || card == .chats { profileTabs } else { Text(cardTitle(card)).font(.headline) }
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2) }
                    .accessibilityLabel("Close card")
            }.padding()
            ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    cardBody(card)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.bottom)
            }
            // An opened chat starts at its newest words.
            .defaultScrollAnchor(card == .chats && meals.profile.opened != nil ? .bottom : cardAnchor)
            // A short chat still starts under the tabs.
            .defaultScrollAnchor(.top, for: .alignment)
            // A new answer on the goal card shows from the top; a stepper press must not scroll.
            .id(card == .goal ? goalAnswers : 0)
            .task(id: meal.leads) {
                if card == .meal, meal.leads > 0, let index = meal.selected { scroll.scrollTo("food-\(index)", anchor: .top) }
            }
            }
            Divider()
            if card == .number { FacePicker(face: $numberFace, widget: blocks.contains { $0.id == shownBlock || $0.metric == shown }).padding(.horizontal).padding(.top, 8) }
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
            AnswerCard(meals: meals, accent: accent, figures: figures, openDraft: { show(.draft($0)) }, logAsFood: logAsFood)
        case .number:
            if let shownBy { Text("Added by \(shownBy)").font(.caption).foregroundStyle(.secondary) }
            if numberFace == "widget" {
                if let block = blocks.first(where: { $0.id == shownBlock }) ?? blocks.first(where: { $0.metric == shown }) {
                    WidgetSection(block: block, figures: figures, placed: placed.contains(block.id)) { body in
                        editHome { home in
                            if let index = home.firstIndex(where: { $0.id == block.id }) { body(&home[index]) }
                        }
                    }
                }
            } else {
            NumberCard(metric: shown, face: numberFace, figures: figures,
                       turnOn: { kind in Task { await health.turnOn(kind) } },
                       setGoal: { value, gain in
                           if !meals.save({ $0.setTarget(shown, value, gain: gain, area: Meals.food, maker: Meals.person) }) {
                               storageError = meals.problem
                           }
                       },
                       open: openLogged)
                .id(shown)
            }
        case .blocks:
            EditHomeCard(home: blocks, figures: figures, placed: placed, selected: $selectedBlock, edit: editHome) {
                partsNote = nil
                open(.parts)
            }
            .task { placed = await WidgetFeed.placed() }
        case .parts:
            PartsCard(note: partsNote, figures: figures) { shape in editHome { $0.append(Block(shape: shape)) } }
        case .health:
            HealthCard(health: health, connected: !meals.demo)
        case .chats:
            HostChats(meals: meals, accent: accent, background: background) { open(.answer) }
        case .profile:
            HStack {
                HostFace(choice: meals.host.choice)
                Text(meals.host.choice.none ? "No host" : meals.host.name).font(.system(size: headlineSize, weight: .light))
            }
            if !meals.host.choice.none {
                Text(meals.connected ? "Answers and meal reading come from your Hermes" : meals.demo ? "Made-up host · offline demo" : "Connect your Hermes to ask and to read meals")
                    .foregroundStyle(.secondary)
            }
            HostPick(meals: meals)
            Button("Your Hermes") { open(.hermes) }
            Button("Apple Health") { open(.health) }
            Button("Your store") { open(.store) }
            Button("Credits and privacy") { open(.about) }
            HostProfileSections(meals: meals)
            AgentsSection(meals: meals)
        case .about:
            AboutCard()
        case .hermes:
            HermesSetup(meals: meals, address: $hermesAddress, key: $hermesKey)
        case .store:
            StoreSetup(meals: meals, health: health)
        case .diary:
            DiaryList(meals: meals, open: openLogged)
            DiaryTransfer(meals: meals)
        case .goal:
            if goalAsking != nil {
                ProgressView("Asking \(meals.host.name)…")
                Button("Propose without \(meals.host.name)", action: useOwnGoal).frame(minHeight: 44)
            }
            GoalCard(goal: meals.store?.snapshot.goal(on: Date()), eaten: eatenToday, note: goalNote, draft: $goalDraft,
                     insight: meals.store?.snapshot.agentInsight ?? meals.store?.snapshot.cards.last { $0.by == nil && $0.result != nil },
                     figures: figures, showNumber: { showNumber($0, $1, by: $2) }, undo: undoGoal, logAsFood: logAsFood,
                     showUncounted: openLogged)
            if let block = blocks.first(where: \.isGoal) {
                WidgetSection(block: block, figures: figures, placed: placed.contains(block.id)) { body in
                    editHome { home in
                        if let index = home.firstIndex(where: \.isGoal) { body(&home[index]) }
                    }
                }
                .task { placed = await WidgetFeed.placed() }
            }
        }
    }

    /// Profile and Chats are one card, so switching keeps what was under it.
    private var profileTabs: some View {
        Picker("Show", selection: Binding(
            get: { current ?? .profile },
            set: { tab in
                meals.profile.close()
                flow.close()
                open(tab)
            })) {
            Text("Profile").tag(DemoCard.profile)
            Text("Chats").tag(DemoCard.chats)
        }.pickerStyle(.segmented)
    }

    @ViewBuilder private var cameraCard: some View {
        if let id = logged, let entry = meals.store?.snapshot.entries.first(where: { $0.id == id }) {
            HStack {
                if entry.uncounted > 0 {
                    Button { openLogged(id) } label: {
                        Text(entry.loggedLine).multilineTextAlignment(.leading).underline().padding(.vertical, 8).frame(minHeight: 44)
                    }.buttonStyle(.plain)
                } else {
                    Text(entry.loggedLine)
                }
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
                        VStack(alignment: .leading) {
                            Text(item.plate.title).multilineTextAlignment(.leading)
                            UncountedNote(count: item.plate.uncounted.count)
                        }.padding(.vertical, 8)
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

    private var cardAnchor: UnitPoint {
        #if targetEnvironment(simulator)
        // For pictures of the foot of a card, which checks without touch cannot scroll to.
        if ProcessInfo.processInfo.arguments.contains("-card-bottom") { return .bottom }
        #endif
        return .top
    }

    private func cardTitle(_ card: DemoCard) -> String {
        switch card {
        case .number: return shown.title
        case .blocks: return "Edit Home"
        case .parts: return "Parts"
        case .health: return "Apple Health"
        case .about: return "Credits and privacy"
        case .answer: return "Chat"
        default: return card.rawValue.capitalized
        }
    }

    private func actionTitle(_ card: DemoCard) -> String {
        switch card {
        case .camera: return meals.demo ? "Take sample" : Camera.available ? "Take photo" : "Done"
        case .profile: return "Open chat"
        case .hermes: return meals.connected ? "Done" : "Connect"
        case .goal: return goalDraft.split == nil ? "Done" : "Set this goal"
        default: return "Done"
        }
    }
    private func action(_ card: DemoCard) {
        switch card {
        case .camera: if !meals.demo && !Camera.available { close() } else { grab() }
        case .profile: open(.answer)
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
