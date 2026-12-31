import SwiftUI

private let accent = Color(red: 1, green: 0.66, blue: 0.25)

/// The meal the card shows: a draft that waits to be logged, or a logged one.
@MainActor @Observable
final class MealSession {
    enum Target: Equatable { case draft(UUID), logged(UUID) }

    let meals = Meals.shared
    private(set) var target: Target?
    /// Changes to a logged meal, kept as one version when the card is left.
    private var edited: Plate?
    var selected: Int?
    var note: String?
    private(set) var working = false
    /// The entry "Log this again" just made, which can still be taken back.
    private(set) var again: UUID?
    private(set) var history = AdviceHistory()

    var reading: Reading? {
        guard case .draft(let id) = target else { return nil }
        return meals.queue?.readings.first { $0.id == id }
    }

    var entry: Entry? {
        guard case .logged(let id) = target else { return nil }
        return meals.store?.snapshot.entries.first { $0.id == id }
    }

    var plate: Plate? {
        switch target {
        case .draft: return reading.flatMap(meals.plate)
        case .logged: return edited ?? entry?.meal?.last?.plate
        case nil: return nil
        }
    }

    var changed: Bool { edited != nil }

    /// Only a draft about to be eaten has advice, and only once there is a goal.
    var advice: Advice? {
        guard let reading, reading.isBeforeEating(now: Date()), let plate, let snapshot = meals.store?.snapshot,
              let goal = snapshot.goal(on: reading.eaten) else { return nil }
        return Advice(plate: plate, goal: Macros(values: goal.values), eaten: snapshot.eaten(on: reading.eaten),
                      meals: snapshot.mealsToCome(at: reading.eaten), memory: snapshot.foodMemory ?? FoodMemory(),
                      food: meals.food(id:))
    }

    func take(_ suggestion: Suggestion) {
        guard let plate else { return }
        set(history.press(suggestion, on: plate))
        selected = nil
        note = nil
        AccessibilityNotification.Announcement(suggestion.done).post()
    }

    func undoAdvice() {
        guard let plate else { return }
        set(history.undo(plate))
        selected = nil
        AccessibilityNotification.Announcement("Undone.").post()
    }

    /// Counts the taps on a note about foods not counted, each of which brings the first such row into view.
    private(set) var leads = 0

    func showUncounted() {
        selected = plate?.uncounted.first
        leads += 1
    }

    func open(_ next: Target) {
        save()
        target = next
        selected = nil
        note = nil
        again = nil
        history = AdviceHistory()
    }

    func logAgain() {
        save()
        guard let plate, let id = meals.logAgain(plate) else { return }
        open(.logged(id))
        again = id
        say(note: "Logged again, just now.")
    }

    func undoLogAgain() -> Bool {
        guard let again, meals.save({ $0.remove(entry: again) }) else { return false }
        self.again = nil
        return true
    }

    func set(_ plate: Plate) {
        switch target {
        case .draft(let id): meals.change { try $0.keep(plate, for: id) }
        case .logged: edited = plate == entry?.meal?.last?.plate ? nil : plate
        case nil: break
        }
    }

    /// A logged meal's edits are kept however the card is left.
    func save() {
        guard case .logged(let id) = target, let edited else { return }
        if meals.save({ $0.change(id, to: edited, makerID: Meals.person) }) { self.edited = nil }
    }

    func undo() {
        guard case .logged(let id) = target else { return }
        if edited != nil { edited = nil }
        else { meals.save { $0.undoMealChange(id) } }
        selected = nil
    }

    func log() -> Bool {
        switch target {
        case .draft:
            guard let reading, let plate else { return false }
            return meals.log(reading, plate)
        case .logged:
            save()
            return edited == nil
        case nil: return false
        }
    }

    func step(_ index: Int, _ direction: Int) {
        guard var plate, plate.items.indices.contains(index) else { return }
        let grams = Plate.step(plate.items[index].grams, direction)
        if grams == 0 { takeOut(index) } else {
            plate.items[index].grams = grams
            plate.items[index].usual = false
            set(plate)
        }
    }

    func takeOut(_ index: Int) {
        guard var plate, plate.items.indices.contains(index) else { return }
        let name = plate.items.remove(at: index).name
        set(plate)
        selected = nil
        say(note: "Took out \(name).")
    }

    func add(_ item: MealItem) {
        guard var plate else { return }
        plate.items.append(item)
        set(plate)
    }

    /// Counts the row as another food, and remembers that for the next time.
    func count(_ index: Int, as food: FoodFacts, name: String? = nil) {
        guard var plate, plate.items.indices.contains(index) else { return }
        let words = plate.items[index].name
        plate.items[index].food = food
        plate.items[index].name = name ?? food.name
        set(plate)
        selected = nil
        meals.save { store in
            store.update { snapshot in
                var memory = snapshot.foodMemory ?? FoodMemory()
                memory.remember(words, means: food.id)
                snapshot.foodMemory = memory
            }
        }
    }

    /// Words about the open meal. False leaves them in the field, so that nothing is lost.
    func say(_ words: String) async -> Bool {
        guard !working else { return false }
        if let index = selected, var plate, plate.items.indices.contains(index) {
            if case .found(let food, _) = meals.match(words) {
                count(index, as: food, name: words)
            } else {
                plate.items[index].name = words
                plate.items[index].food = nil
                set(plate)
                selected = nil
            }
            return true
        }
        // Hermes has not listed the photo yet: the words wait with it.
        if case .draft(let id) = target, plate == nil {
            return meals.change { try $0.note(words, for: id) }
        }
        let (share, rest) = Said.share(words)
        var said: [MealItem] = []
        if Said.marks(rest, names: []).contains(where: { $0.mark == .missed }) {
            working = true
            defer { working = false }
            let asked = target
            guard let foods = await meals.read(words: rest) else { return false }
            // The person may have left this meal while Hermes was reading.
            guard asked == target else { return false }
            said = foods.map(meals.item)
        }
        guard var plate else { return false }
        plate.leaveOut(Said.leftOut(words))
        plate.merge(said)
        if let share { plate.share = share }
        switch target {
        case .draft(let id): meals.change { try $0.note(words, for: id) }
        case .logged(let id):
            meals.save { store in
                store.update { snapshot in
                    guard let index = snapshot.entries.firstIndex(where: { $0.id == id }) else { return }
                    let earlier = snapshot.entries[index].words
                    snapshot.entries[index].words = earlier.isEmpty ? words : earlier + ". " + words
                }
            }
        case nil: break
        }
        set(plate)
        return true
    }

    private func say(note: String) {
        self.note = note
        AccessibilityNotification.Announcement(note).post()
    }
}

private struct Counting: View, Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }
    var body: some View { Text(value.rounded(), format: .number.precision(.fractionLength(0))).monospacedDigit() }
}

/// The scrolling part of the meal card.
struct MealCard: View {
    let session: MealSession
    let opened: (MealSession.Target) -> Void
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize = 54.0
    @State private var shown: [String: Double] = [:]

    private var meals: Meals { session.meals }

    var body: some View {
        let plate = session.plate
        header(plate)
        if let entry = session.entry {
            Text(entry.time, format: .dateTime.weekday().day().month().hour().minute())
                .font(.caption).foregroundStyle(.secondary)
            if let by = entry.meal?.first?.by { Text("Added by \(by)").font(.caption).foregroundStyle(.secondary) }
            ForEach(meals.store?.snapshot.comments(on: entry.id) ?? []) { comment in
                VStack(alignment: .leading) {
                    Text(comment.by ?? "An agent").font(.caption).foregroundStyle(.secondary)
                    Text(comment.words ?? "")
                }.accessibilityElement(children: .combine)
            }
            if session.again != nil {
                Button("Undo logging it again") { if session.undoLogAgain() { done() } }.frame(minHeight: 44)
            }
        } else if let reading = session.reading {
            Text(reading.eaten, format: .dateTime.weekday().hour().minute())
                .font(.caption).foregroundStyle(.secondary)
            Text(meals.demo ? "Made-up host · not counted until you log it" : "Not counted until you log it")
                .font(.caption).foregroundStyle(.secondary)
        }
        sentence(plate)
        if let plate {
            if plate.items.isEmpty { Text("No food found. Say what you ate in the field below.") }
            rows(plate)
            if let note = session.note { Text(note).font(.callout).foregroundStyle(.secondary) }
            if session.working { ProgressView("Reading your words…") }
            hidden(plate)
            advice(plate)
            against(plate)
        } else if let reading = session.reading {
            if reading.failed {
                Text(reading.problem ?? "")
                Button("Try again") { meals.change { try $0.retry(reading) } }
            } else if meals.reading {
                ProgressView("Reading…")
            } else {
                Text("Waiting. " + (reading.problem ?? "") + " It is read later.")
            }
        }
        if let problem = meals.problem { Text(problem) }
        history
        actions(plate)
        if let plate, plate.items.contains(where: { $0.food != nil }) {
            Text(FoodCredit.table).font(.caption2).foregroundStyle(.secondary)
            if plate.items.contains(where: { $0.food?.id.allSatisfy(\.isNumber) == true }) {
                Text(FoodCredit.barcodes).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func header(_ plate: Plate?) -> some View {
        let values = plate?.values ?? [:]
        let calories = HStack(alignment: .firstTextBaseline, spacing: 4) {
            Counting(value: shown["kcal"] ?? 0).font(.system(size: min(numberSize, 80), weight: .light))
            Text("kcal").font(.caption)
        }.dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(Int(values["kcal"] ?? 0)) kilocalories"
                + (plate?.uncounted.isEmpty == false ? ", \(uncountedNote(plate?.uncounted.count ?? 0))" : ""))
        Group {
            if let url = photo {
                Color.clear
                    .frame(maxWidth: .infinity).frame(height: typeSize.isAccessibilitySize ? 140 : 190)
                    .overlay { StoredPhoto(url: url, side: 1200) }
                    // The part that was not eaten is dimmed.
                    .overlay(alignment: .trailing) {
                        GeometryReader { area in
                            Color.black.opacity(0.6)
                                .frame(width: area.size.width * max(0, 1 - (plate?.share ?? 1)))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if plate != nil {
                            calories.padding(.horizontal, 12).padding(.vertical, 4)
                                .foregroundStyle(.white).background(.black.opacity(0.8), in: Capsule())
                                .padding(10)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Meal photo")
            } else if plate != nil {
                calories
            }
        }
        .onChange(of: values, initial: true) { _, next in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.8)) { shown = next }
        }
        // Between the number and the macros, so that it stands beside both.
        if let missing = plate?.uncounted.count, missing > 0 {
            Button(action: session.showUncounted) {
                UncountedNote(count: missing).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("Shows the first of them")
        }
        if plate != nil {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 20))
            layout {
                macro("Protein", "protein", .pink)
                macro("Carbs", "carbs", .blue)
                macro("Fat", "fat", .mint)
            }
        }
    }

    private func macro(_ title: String, _ key: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            // The number counts up after the calories.
            Counting(value: shown[key] ?? 0).font(.title2.weight(.light)).foregroundStyle(color)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.8).delay(0.5), value: shown[key])
            Text("g \(title.lowercased())").font(.caption).foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }

    private var photo: URL? {
        if let reading = session.reading { return reading.isPhoto ? meals.queue?.photo(reading) : nil }
        return session.entry.flatMap(meals.storedPhoto)
    }

    @ViewBuilder private func sentence(_ plate: Plate?) -> some View {
        let said = session.reading?.said.joined(separator: ". ") ?? session.entry?.words ?? ""
        if !said.isEmpty {
            if let plate {
                var text = AttributedString()
                let _ = Said.marks(said, names: plate.items.map(\.name)).forEach { run in
                    var part = AttributedString(run.text)
                    if run.mark == .caught { part.underlineStyle = .single }
                    if run.mark == .missed { part.strikethroughStyle = .single }
                    text += part
                }
                let missed = Said.marks(said, names: plate.items.map(\.name)).filter { $0.mark == .missed }.map(\.text)
                Text(text).padding(10).foregroundStyle(.black).background(accent, in: RoundedRectangle(cornerRadius: 18))
                    .accessibilityLabel(missed.isEmpty ? said : "\(said). Not caught: \(missed.joined(separator: ", "))")
            } else {
                Text(said).padding(10).foregroundStyle(.black).background(accent, in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    @ViewBuilder private func against(_ plate: Plate) -> some View {
        let numbers = Macros(values: plate.values)
        let entry = session.entry
        if let snapshot = meals.store?.snapshot, let time = entry?.time ?? session.reading?.eaten {
            let id = entry?.id ?? session.reading?.replaces
            let day = snapshot.plateDay(numbers, at: time, replacing: id, logged: entry != nil)
            let others = snapshot.meals(beside: id, at: time)
            PlateLines(plate: numbers, goal: day.goal, eaten: day.eaten, logged: day.logged,
                       uncounted: plate.uncounted.count + others.uncounted) {
                // This plate's rows first; else the meal of that day which has them.
                if plate.uncounted.isEmpty, let other = others.first(where: { $0.uncounted > 0 }) {
                    session.open(.logged(other.id))
                }
                session.showUncounted()
            }
        }
    }

    private func rows(_ plate: Plate) -> some View {
        let largest = max(1, plate.items.compactMap(Plate.calories).max() ?? 1)
        return ForEach(plate.items.indices, id: \.self) { index in
            let item = plate.items[index]
            let calories = Plate.calories(item)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 4))
            VStack(alignment: .leading, spacing: 6) {
                layout {
                    Button { session.selected = session.selected == index ? nil : index } label: {
                        VStack(alignment: .leading) {
                            Text(item.name).multilineTextAlignment(.leading)
                            Text((calories.map { "\($0) kcal" } ?? "Not counted") + (item.usual ? " · your usual amount" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityHint("Shows its numbers and other foods")
                    HStack(spacing: 4) {
                        step("minus", index, -1, "Less \(item.name)")
                        Text("\(item.grams) g").monospacedDigit().frame(minWidth: 56)
                        step("plus", index, 1, "More \(item.name)")
                    }
                }
                GeometryReader { area in
                    let width = area.size.width * Double(calories ?? 0) / Double(largest)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.15)).frame(width: width)
                        Capsule().fill(Color.primary.opacity(0.6)).frame(width: width * min(1, plate.share))
                    }
                }.frame(height: 3).accessibilityHidden(true)
                if session.selected == index { details(index, item) }
            }.id("food-\(index)")
        }
    }

    private func step(_ icon: String, _ index: Int, _ direction: Int, _ label: String) -> some View {
        Button { session.step(index, direction) } label: {
            Image(systemName: icon).dynamicTypeSize(...DynamicTypeSize.accessibility1).frame(width: 44, height: 44).background(Color.primary.opacity(0.08), in: Circle())
        }.buttonStyle(.plain).buttonRepeatBehavior(.enabled).accessibilityLabel(label)
    }

    @ViewBuilder private func details(_ index: Int, _ item: MealItem) -> some View {
        if let portion = item.food?.per100g.portion(grams: Double(item.grams)) {
            Text("Protein \(grams(portion.protein)) · carbs \(grams(portion.carbs)) · fat \(grams(portion.fat))")
                .font(.caption)
            if let food = item.food { Text("Counted as \(food.name)").font(.caption).foregroundStyle(.secondary) }
        }
        ForEach(meals.close(to: item)) { food in
            Button(food.name) { session.count(index, as: food) }.frame(minHeight: 44)
        }
        Button("Take it out", role: .destructive) { session.takeOut(index) }.frame(minHeight: 44)
        Text("Or say what it is instead in the field below.").font(.caption).foregroundStyle(.secondary)
    }

    private func grams(_ value: Double?) -> String { value.map { "\(Int($0.rounded())) g" } ?? "unknown" }

    @ViewBuilder private func hidden(_ plate: Plate) -> some View {
        let own = meals.store?.snapshot.maybeHidden(in: plate) ?? []
        let draft = session.reading?.id
        // The host's guesses follow the app's own, without a food the plate or the list already has.
        var names = Set((plate.items + own).map { $0.name.lowercased() })
        let maybe = own + (draft.flatMap { meals.host.hidden[$0] } ?? []).filter { names.insert($0.name.lowercased()).inserted }
        if let draft, session.reading?.isPhoto == true {
            Color.clear.frame(height: 0).task(id: draft) { await meals.host.findHidden(in: plate, for: draft) }
        }
        if !maybe.isEmpty {
            Text("Anything hiding under there? Meals like this also had:")
            ForEach(maybe, id: \.name) { item in
                Button { session.add(item) } label: {
                    Text("\(item.name) · \(item.grams) g").padding(.horizontal, 14).frame(minHeight: 44)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("Add \(item.name), \(item.grams) grams")
            }
        }
    }

    @ViewBuilder private func advice(_ plate: Plate) -> some View {
        let advice = session.advice
        let done = session.history.done(plate)
        // An agent's advice is for the meal about to be eaten, so only a draft read before eating shows it.
        if session.reading?.isBeforeEating(now: Date()) == true,
           let agent = meals.store?.snapshot.advice(at: Date()) {
            AgentAdvice(card: agent)
        }
        if advice != nil || done != nil {
            if let advice { Text(advice.line) }
            if let done {
                HStack {
                    Text(done).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") { session.undoAdvice() }.frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Undo: \(done)")
                }
            }
            ForEach(advice?.suggestions ?? [], id: \.title) { suggestion in
                Button { session.take(suggestion) } label: {
                    VStack(alignment: .leading) {
                        Text(suggestion.title)
                        Text(suggestion.changes).font(.caption).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 4)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var history: some View {
        if let versions = session.entry?.meal, versions.count > 1 || session.changed {
            Divider()
            Text("Changes").font(.subheadline)
            ForEach(Array(zip(versions, versions.dropFirst()).enumerated()), id: \.offset) { _, pair in
                VStack(alignment: .leading) {
                    Text("\(pair.1.makerID == Meals.person ? "You" : pair.1.by ?? "An agent") · \(pair.1.time.formatted(.dateTime.day().month().hour().minute()))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(Plate.changes(from: pair.0.plate, to: pair.1.plate).joined(separator: "\n")).font(.callout)
                }
            }
            if session.changed, let saved = versions.last?.plate, let plate = session.plate {
                Text("Not saved yet").font(.caption).foregroundStyle(.secondary)
                Text(Plate.changes(from: saved, to: plate).joined(separator: "\n")).font(.callout)
            }
            Button("Undo last change") { session.undo() }.frame(minHeight: 44)
        }
    }

    @ViewBuilder private func actions(_ plate: Plate?) -> some View {
        if let entry = session.entry, let plate, !plate.items.isEmpty {
            Button("Log this again") { session.logAgain() }.frame(minHeight: 44)
            if meals.storedPhoto(entry) != nil {
                Button("Read the photo again") {
                    session.save()
                    if let id = meals.readAgain(entry) { opened(.draft(id)) }
                }.frame(minHeight: 44)
            }
        }
        if let reading = session.reading {
            Button("Remove this draft", role: .destructive) {
                if meals.change({ try $0.remove(reading) }) { done() }
            }.frame(minHeight: 44)
        }
    }
}

/// The dial and Log, fixed at the foot of the meal card.
struct MealFoot: View {
    let session: MealSession
    let done: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let plate = session.plate
        let share = Binding(get: { session.plate?.share ?? 1 }, set: { value in
            guard var plate = session.plate else { return }
            plate.share = value
            session.set(plate)
        })
        let layout = typeSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
        layout {
            if plate != nil { Dial(share: share) }
            Button { if session.log() { done() } } label: {
                Text(title).frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(.black).background(accent, in: Capsule())
            }.disabled(plate?.items.isEmpty ?? true).opacity(plate?.items.isEmpty ?? true ? 0.4 : 1)
        }
        // Larger than this, the foot would leave the food list no room.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal).padding(.vertical, 8)
    }

    private var title: String {
        if session.entry != nil { return session.changed ? "Save" : "Done" }
        return session.reading?.replaces == nil ? "Log" : "Replace"
    }
}

/// How much was eaten, turned like a camera's aperture ring.
private struct Dial: View {
    @Binding var share: Double
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var position: Double?
    @State private var turning = false
    private let tick = 28.0

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                HStack(spacing: 4) {
                    Button { turn(-1) } label: { Image(systemName: "minus").frame(width: 44, height: 44) }
                    Text(Plate.shareText(share)).monospacedDigit().lineLimit(1).fixedSize()
                    Button { turn(1) } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                }
            } else {
                VStack(spacing: 2) {
                    Text("You ate \(Plate.shareText(share))").font(.subheadline).monospacedDigit()
                    GeometryReader { area in
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                ForEach(Plate.shares, id: \.self) { value in
                                    let marked = value == 1 || value == value.rounded() || value == 0.5
                                    VStack(spacing: 2) {
                                        Capsule().frame(width: 2, height: marked ? 18 : 10).frame(height: 18, alignment: .bottom)
                                        Text(marked ? Plate.shareText(value) : " ").font(.system(size: 10)).fixedSize()
                                    }.frame(width: tick).foregroundStyle(.secondary).contentShape(Rectangle())
                                        .onTapGesture { share = value }
                                }
                            }.scrollTargetLayout()
                        }
                        .scrollIndicators(.hidden)
                        .contentMargins(.horizontal, max(0, (area.size.width - tick) / 2), for: .scrollContent)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollPosition(id: $position, anchor: .center)
                        .onScrollPhaseChange { _, phase in turning = phase != .idle }
                        .overlay(alignment: .top) { Capsule().fill(.primary).frame(width: 3, height: 22).allowsHitTesting(false) }
                    }.frame(height: 36)
                }
            }
        }
        // Only a finger moves the share; laying the ring out must not.
        .onChange(of: position) { _, value in if turning, let value { share = value } }
        .onChange(of: share) { _, value in if !turning { position = value } }
        .onAppear { position = share }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("How much did you eat?")
        .accessibilityValue(Plate.shareText(share))
        .accessibilityAdjustableAction { turn($0 == .increment ? 1 : -1) }
    }

    private func turn(_ direction: Int) {
        let index = Plate.shares.firstIndex(of: share) ?? 9
        share = Plate.shares[min(max(index + direction, 0), Plate.shares.count - 1)]
    }
}

/// Meals that wait on Home. None of them is counted.
struct DraftList: View {
    let meals: Meals
    let open: (UUID) -> Void

    var body: some View {
        if let queue = meals.queue, !queue.readings.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Waiting for you · not counted").font(.subheadline)
                ForEach(queue.readings.reversed()) { reading in
                    Button { open(reading.id) } label: {
                        HStack {
                            if reading.isPhoto { Thumbnail(url: queue.photo(reading)) }
                            VStack(alignment: .leading) {
                                Text(meals.plate(reading)?.title ?? reading.words ?? "Meal photo").lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(reading.eaten.formatted(.dateTime.weekday().hour().minute())
                                     + (reading.failed ? " · could not be read" : reading.waiting ? " · not read yet" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding().frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
        }
    }
}

private struct StoredPhoto: View {
    let url: URL
    let side: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Color.gray.opacity(0.2)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipped()
            .task(id: url) {
                image = await UIImage(contentsOfFile: url.path)?.byPreparingThumbnail(ofSize: CGSize(width: side, height: side))
            }
    }
}

private struct Thumbnail: View {
    let url: URL
    var body: some View {
        StoredPhoto(url: url, side: 132).frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
    }
}

struct DiaryList: View {
    let meals: Meals
    let open: (UUID) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let entries = (meals.store?.snapshot.entries ?? []).filter { $0.kind == "meal" }.sorted { $0.time > $1.time }
        let days = Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.time) }
        if meals.demo { Text("This diary contains invented data.").font(.caption).foregroundStyle(.secondary) }
        if entries.isEmpty { Text("No meals yet.").foregroundStyle(.secondary) }
        ForEach(days.keys.sorted(by: >), id: \.self) { day in
            let meals = days[day] ?? []
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(day, format: .dateTime.weekday(.wide).day().month()).font(.headline)
                    Text("\(total("kcal", meals)) kcal · \(total("protein", meals)) g protein · \(total("carbs", meals)) g carbs · \(total("fat", meals)) g fat")
                        .font(.caption).foregroundStyle(.secondary)
                }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                if let first = meals.first(where: { $0.uncounted > 0 }) {
                    Button { open(first.id) } label: {
                        UncountedNote(count: meals.uncounted).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            ForEach(meals) { entry in row(entry) }
        }
        if !entries.isEmpty { Text(FoodCredit.table).font(.caption2).foregroundStyle(.secondary) }
    }

    private func total(_ key: String, _ entries: [Entry]) -> Int {
        Int(entries.reduce(0) { $0 + ($1.values[key] ?? 0) })
    }

    private func row(_ entry: Entry) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return Button { open(entry.id) } label: {
            layout {
                if let photo = meals.storedPhoto(entry) { Thumbnail(url: photo) }
                VStack(alignment: .leading) {
                    Text(entry.meal?.last?.plate.title ?? entry.words).lineLimit(2).multilineTextAlignment(.leading)
                    Text(entry.time, format: .dateTime.hour().minute()).font(.caption).foregroundStyle(.secondary)
                    UncountedNote(count: entry.uncounted)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Text("\(Int(entry.values["kcal"] ?? 0)) kcal").font(.callout).monospacedDigit()
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// Moves the diary between copies of the app as one file.
struct DiaryTransfer: View {
    let meals: Meals
    @State private var exported: URL?
    @State private var exporting = false
    @State private var picking = false
    @State private var picked: URL?
    @State private var confirming = false
    @State private var done: String?

    var body: some View {
        Divider()
        Text("Move your diary").font(.headline).accessibilityAddTraits(.isHeader)
        Text("One file with your meals, goals, Home and meal photos. It is not encrypted, so keep it somewhere only you can reach.")
            .font(.caption).foregroundStyle(.secondary)
        Button("Export diary") {
            done = nil
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("healthr-diary.healthrdiary")
            if meals.exportDiary(to: file) {
                exported = file
                exporting = true
            }
        }
        .frame(minHeight: 44)
        .fileMover(isPresented: $exporting, file: exported) { result in
            switch result {
            case .success: done = "Diary exported."
            case .failure(let error): meals.problem = error.localizedDescription
            }
        } onCancellation: {
            // The unsaved copy holds the whole diary, so it does not stay behind.
            guard let exported else { return }
            do { try FileManager.default.removeItem(at: exported) } catch { meals.problem = error.localizedDescription }
        }
        Button("Import diary") { done = nil; picking = true }
            .frame(minHeight: 44)
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
                switch result {
                case .success(let file):
                    picked = file
                    if meals.store?.snapshot.entries.isEmpty == false { confirming = true } else { bringIn() }
                case .failure(let error): meals.problem = error.localizedDescription
                }
            }
            .confirmationDialog("Replace the diary here?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Replace with the file", role: .destructive, action: bringIn)
            } message: {
                Text("The meals and goals here are replaced by the file’s. You can undo it for 30 days, until you make another change.")
            }
        if meals.canUndoImport {
            Button("Undo import") { meals.undoImport(); done = nil }.frame(minHeight: 44)
        }
        if let done { Text(done) }
        if let problem = meals.problem { Text(problem) }
    }

    private func bringIn() {
        guard let picked else { return }
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        if meals.importDiary(from: picked) { done = "Diary imported." }
    }
}

/// Who the food numbers, the sample photo and borrowed code come from, and what leaves the device.
struct AboutCard: View {
    var body: some View {
        Text("Food numbers").font(.headline).accessibilityAddTraits(.isHeader)
        Text(FoodCredit.table)
        Text("Foods are matched by their English names. Changed: only the code, English name, energy, protein, carbs, fat, sugar and fiber are kept, rounded to three decimals, with traces written as 0. License terms: creativecommons.org/licenses/by/4.0")
            .font(.caption).foregroundStyle(.secondary)
        Text(FoodCredit.barcodes)
        Text("openfoodfacts.org. License terms: opendatacommons.org/licenses/odbl/1-0")
            .font(.caption).foregroundStyle(.secondary)
        Text("Sample photo").font(.headline).accessibilityAddTraits(.isHeader)
        Text("From Nutrition5k (Thames and others, Google, CVPR 2021), cropped, CC BY 4.0.")
        Text("Borrowed code").font(.headline).accessibilityAddTraits(.isHeader)
        notice("Apple Health syncing from macros (MIT)", files: ["macros-MIT"])
        notice("Saving meals from Health Nutrition (Apache 2.0)",
               files: ["Health-Nutrition-NOTICE", "Health-Nutrition-Apache-2.0"])
        Text("Privacy").font(.headline).accessibilityAddTraits(.isHeader)
        Text(bundled("PRIVACY", "md"))
    }

    private func notice(_ title: String, files: [String]) -> some View {
        DisclosureGroup {
            Text(files.map { bundled($0, "txt") }.joined(separator: "\n\n"))
                .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            // A label that wraps would otherwise be centred.
            Text(title).multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    private func bundled(_ name: String, _ type: String) -> String {
        guard let url = Bundle.main.url(forResource: name, withExtension: type),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "This text is missing from the app." }
        return text
    }
}
