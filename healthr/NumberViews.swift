import SwiftUI
import Charts

/// Home's blocks, two small ones to a row and a wide one alone.
struct HomeBlocks: View {
    let blocks: [Block]
    let figures: Figures
    var selected: UUID?
    let tap: (Block) -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(spacing: 10) {
            ForEach(rows, id: \.first?.id) { row in
                HStack(spacing: 10) {
                    ForEach(row) { block in
                        Button { tap(block) } label: {
                            BlockView(block: block, figures: figures).padding()
                                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
                        }
                        .buttonStyle(.plain)
                        .overlay {
                            if selected == block.id { RoundedRectangle(cornerRadius: 24).strokeBorder(Color.primary, lineWidth: 2) }
                        }
                        .accessibilityAddTraits(selected == block.id ? .isSelected : [])
                    }
                    // A small block keeps its half when nothing stands beside it.
                    if row.count == 1 && row[0].size == 1 && !type.isAccessibilitySize { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var rows: [[Block]] {
        var rows: [[Block]] = []
        for block in blocks {
            // At the largest text sizes every block takes a row of its own.
            if block.size == 1, !type.isAccessibilitySize, let last = rows.last, last.count == 1, last[0].size == 1 {
                rows[rows.count - 1].append(block)
            } else {
                rows.append([block])
            }
        }
        return rows
    }
}

/// The body of one number's card. The card's foot holds `FacePicker`.
struct NumberCard: View {
    let metric: Metric
    let face: String
    let figures: Figures
    let turnOn: (HealthKind) -> Void
    let setGoal: (Double, Bool) -> Void
    let open: (UUID) -> Void
    @State private var days = 14
    @State private var read: String?
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize = 54.0

    var body: some View {
        let values = figures.values(metric)
        if let note = missing(metric, values, figures) {
            Text(note)
        } else if face == "today" {
            today(values)
            uncountedButton([figures.now])
        } else {
            if !(face == "pareto" && metric == .weight) {
                Picker("Days", selection: $days) {
                    Text("14 days").tag(14)
                    Text("28 days").tag(28)
                }.pickerStyle(.segmented)
            }
            if face == "trend" { trendFace(values) } else { paretoFace(values) }
        }
        if let kind = HealthKind(metric), !figures.demo, !figures.reads.contains(kind) {
            Button("Turn on Apple Health for this") { turnOn(kind) }.frame(minHeight: 44)
        }
        if face == "today" {
            goalControls(values)
            behind
        }
    }

    /// Today's meals behind a food number.
    @ViewBuilder private var behind: some View {
        let meals = figures.snapshot.meals(on: figures.now, calendar: figures.calendar)
        if metric == .protein || metric == .kcal || metric == .meals {
            let anothers = metric != .meals && figures.foodIsAnothers(on: figures.now)
            if anothers {
                Text("Today’s total is another app’s, from Apple Health.\(meals.isEmpty ? "" : " healthr’s meals are not added to it.")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !meals.isEmpty {
                Divider()
                Text(anothers ? "Meals in healthr" : "Meals behind it").font(.subheadline)
                ForEach(meals) { entry in
                    Button { open(entry.id) } label: { MealRow(meal: entry) }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private func today(_ values: DayValues) -> some View {
        let value = current(metric, values, figures)
        let target = figures.target(metric, on: figures.now)
        big(value.map(metric.text) ?? "–")
        Text(goalLine(metric, target)).foregroundStyle(.secondary)
        if let value, let target {
            Text(target.met(by: value) ? "On target." : distance(target.gap(value))).font(.title3)
        } else if value == nil {
            Text(metric.nights ? "Nothing for last night yet." : "Nothing for today yet.").foregroundStyle(.secondary)
        }
    }

    /// The note beside a food number of these days, which opens the first meal it speaks of.
    @ViewBuilder private func uncountedButton(_ dates: [Date]) -> some View {
        let missing = figures.uncounted(on: dates)
        if metric == .protein || metric == .kcal, missing > 0,
           let meal = dates.flatMap({ figures.snapshot.meals(on: $0, calendar: figures.calendar) }).first(where: { $0.uncounted > 0 }) {
            Button { open(meal.id) } label: { UncountedNote(count: missing).frame(minHeight: 44) }.buttonStyle(.plain)
        }
    }

    private func distance(_ gap: Double) -> String {
        switch metric {
        case .sleep: return "\(Int((gap * 60).rounded())) min short."
        case .asleep: return "\(Int((gap * 60).rounded())) min late."
        case .kcal: return "\(metric.text(gap)) over."
        case .weight: return "\(metric.text(gap)) to your goal."
        default: return "\(metric.text(gap)) to go."
        }
    }

    @ViewBuilder private func trendFace(_ values: DayValues) -> some View {
        let found = trend(metric, values, days, figures)
        if found.measured < enoughDays {
            Text("Only \(found.measured) of the last \(days) days have a number. A trend needs \(enoughDays).")
        } else {
            let point = found.points.first { $0.day == read }
            big(point.map { $0.value.map(metric.text) ?? "–" } ?? found.average.map(metric.text) ?? "–")
            Text(point.map { dayText($0.day) } ?? "on average").foregroundStyle(.secondary)
            // The day read, or each day the average is taken from.
            uncountedButton(figures.days(behind: metric, face: "trend", last: days)
                .filter { point == nil || dayKey($0, calendar: figures.calendar) == point?.day })
            if found.judged > 0 {
                Text("On target on \(found.onTarget) of \(found.judged) \(metric.nights ? "nights" : "days").")
            }
            LineChart(metric: metric, found: found, goal: figures.target(metric, on: figures.now)?.value, selection: $read)
                .frame(height: 180)
                .accessibilityLabel("\(metric.title), last \(days) full days")
            Text("Slide along the line to read one.").font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func paretoFace(_ values: DayValues) -> some View {
        let found = pareto(metric, values, days, figures)
        let judged = figures.days(behind: metric, face: "pareto", last: days)
        if let note = paretoNote(metric, found, days, figures) {
            Text(note)
            uncountedButton(judged)
        } else {
            let top = topShare(found)
            big("\(top.percent)%")
            Text(metric == .weight ? "of the change away from your goal came in \(top.names)." : "of the gap falls on \(top.names).")
            uncountedButton(judged)
            ParetoChart(metric: metric, found: found).frame(height: 220)
            Text("Bars: each one’s gap. Line: the share together.").font(.caption).foregroundStyle(.secondary)
            if metric != .weight {
                Text("\(found.missed) of \(found.counted) full days missed the goal.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func goalControls(_ values: DayValues) -> some View {
        if let steps = metric.goalSteps {
            let target = figures.target(metric, on: figures.now)
            let latest = current(metric, values, figures)
            Divider()
            Stepper {
                Text(target.map { "Goal: \(metric.text($0.value))" } ?? "No goal yet").monospacedDigit()
            } onIncrement: {
                step(steps.step, from: target, latest, steps)
            } onDecrement: {
                step(-steps.step, from: target, latest, steps)
            }
        } else {
            Text("Set this goal in words, such as “more protein” or “1,900 kcal”.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func step(_ by: Double, from target: Target?, _ latest: Double?,
                      _ steps: (start: Double, step: Double, range: ClosedRange<Double>)) {
        // The first press sets the starting value: today's weight, or a common goal.
        let start = metric == .weight ? latest.map { ($0 / steps.step).rounded() * steps.step } ?? steps.start : steps.start
        let value = min(max(target.map { $0.value + by } ?? start, steps.range.lowerBound), steps.range.upperBound)
        setGoal(value, metric == .weight && value > (latest ?? value))
    }

    private func big(_ text: String) -> some View {
        Text(text).font(.system(size: numberSize, weight: .light)).monospacedDigit().foregroundStyle(metric.color)
    }
}

struct FacePicker: View {
    @Binding var face: String
    /// The fourth face needs a block to make a widget of.
    var widget = true

    var body: some View {
        Picker("What to show", selection: $face) {
            ForEach(faces + (widget ? [("widget", "Widget")] : []), id: \.0) { Text($0.1).tag($0.0) }
        }.pickerStyle(.segmented)
    }
}

/// The small card that moves, resizes, removes and adds Home's blocks.
struct EditHomeCard: View {
    let home: [Block]
    let figures: Figures
    /// Blocks a widget on this device shows.
    let placed: Set<UUID>
    @Binding var selected: UUID?
    let edit: ((inout [Block]) -> Void) -> Void
    let parts: () -> Void
    /// Home as it was before a removal or a start over, while that can be taken back.
    @State private var before: (title: String, home: [Block])?
    /// The widgets a change would empty, and the change, while the person is asked.
    @State private var asking: (names: String, change: () -> Void)?
    @State private var metric = Metric.protein
    @State private var face = "trend"

    var body: some View {
        if let index = home.firstIndex(where: { $0.id == selected }) {
            let block = home[index]
            Text(block.title).font(.headline)
            if block.number != nil {
                Picker("What it shows", selection: Binding(get: { block.face }, set: { face in change { $0[index].face = face } })) {
                    ForEach(faces, id: \.0) { Text($0.1).tag($0.0) }
                }.pickerStyle(.segmented)
            }
            ViewThatFits(in: .horizontal) {
                HStack { tools(index) }
                VStack(alignment: .leading) { tools(index) }
            }.buttonStyle(.bordered)
            WidgetSection(block: block, figures: figures, placed: placed.contains(block.id)) { body in
                change { home in
                    if let index = home.firstIndex(where: { $0.id == block.id }) { body(&home[index]) }
                }
            }
        } else {
            Text("Tap a block on Home. Then move it, change it or make it a widget.").foregroundStyle(.secondary)
        }
        if let before {
            Button(before.title) {
                edit { $0 = before.home }
                self.before = nil
            }.frame(minHeight: 44)
        }
        Divider()
        HStack {
            Picker("Number", selection: $metric) {
                ForEach(Metric.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Face", selection: $face) {
                ForEach(faces, id: \.0) { Text($0.1).tag($0.0) }
            }
        }
        if home.contains(where: { $0.number == metric.rawValue && $0.face == face }) {
            Text("That block is already on Home.").font(.caption).foregroundStyle(.secondary)
        } else {
            Button("Add this block") {
                let block = Block(shape: BlockShape(number: metric, face: face, size: face == "today" ? 1 : 2))
                change { $0.append(block) }
                selected = block.id
            }.buttonStyle(.bordered)
        }
        if !home.contains(where: \.isGoal) {
            Button("Add the goal band") {
                change { $0.insert(Block.goal, at: 0) }
                selected = Block.goalID
            }.buttonStyle(.bordered)
        }
        Button("Build from parts", action: parts).buttonStyle(.bordered)
        Divider()
        Button("Start over with the first blocks") {
            let lost = home.filter { block in isWidget(block) && !Snapshot.firstHome.contains { $0.id == block.id } }
            confirm(lost) {
                let old = home
                change { $0 = Snapshot.firstHome }
                before = ("Undo start over", old)
                selected = nil
            }
        }
        .frame(minHeight: 44)
        .confirmationDialog("Remove a widget’s block?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
                            titleVisibility: .visible, presenting: asking) { asking in
            Button("Remove", role: .destructive, action: asking.change)
        } message: { asking in
            Text("\(asking.names) is a widget. Its widget will be empty until you pick another block or undo.")
        }
    }

    private func isWidget(_ block: Block) -> Bool { block.widget || placed.contains(block.id) }

    private func confirm(_ lost: [Block], _ change: @escaping () -> Void) {
        if lost.isEmpty { change() } else { asking = (lost.map(\.title).joined(separator: ", "), change) }
    }

    private func change(_ body: (inout [Block]) -> Void) {
        // Any other change makes the undo stale.
        before = nil
        edit(body)
    }

    @ViewBuilder private func tools(_ index: Int) -> some View {
        Button(home[index].size == 2 ? "Small" : "Wide") { change { $0[index].size = $0[index].size == 2 ? 1 : 2 } }
            // Three parts and the goal's four meters need the width.
            .disabled(home[index].size == 2 && (home[index].parts.count == 3 || home[index].isGoal))
        Button("Earlier") { change { $0.swapAt(index, index - 1) } }.disabled(index == 0)
        Button("Later") { change { $0.swapAt(index, index + 1) } }.disabled(index == home.count - 1)
        Button("Remove", role: .destructive) {
            let block = home[index]
            confirm(isWidget(block) ? [block] : []) {
                let old = home
                change { $0.removeAll { $0.id == block.id } }
                before = ("Undo remove", old)
                selected = nil
            }
        }
    }
}

/// Makes a block a widget, with a face of its own if wanted, and says how to place it: iOS lets no app do that.
struct WidgetSection: View {
    let block: Block
    let figures: Figures
    let placed: Bool
    let change: ((inout Block) -> Void) -> Void

    var body: some View {
        Divider()
        Toggle("Widget", isOn: Binding(get: { block.widget }, set: { on in change { $0.widget = on } }))
        if placed { Text("A widget on this device shows it.").font(.caption).foregroundStyle(.secondary) }
        if block.widget || placed {
            if block.number != nil {
                Picker("The widget shows", selection: Binding(
                    get: { block.widgetFace ?? "" },
                    set: { face in change { $0.widgetFace = face.isEmpty ? nil : face } })) {
                    Text("Same as Home").tag("")
                    ForEach(faces, id: \.0) { Text($0.1).tag($0.0) }
                }
            }
            Toggle("Button that opens Grab", isOn: Binding(get: { block.grab == true }, set: { on in change { $0.grab = on ? true : nil } }))
            BlockView(block: block.asWidget, figures: figures, compact: true)
                .padding()
                .frame(width: block.size == 2 ? 338 : 158, height: 158)
                .overlay(alignment: .bottomTrailing) {
                    if block.grab == true {
                        Text("Grab").font(.caption.weight(.semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(Color(red: 1, green: 0.66, blue: 0.25), in: Capsule()).padding(14)
                            .accessibilityHidden(true)
                    }
                }
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 26))
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("The widget, \(block.asWidget.title)")
            Text("To place it: touch and hold the Home Screen, tap Edit, then Add Widget, and choose healthr in the size you want. Then touch and hold the widget, tap Edit Widget and pick “\(block.title)”.")
                .font(.callout)
        }
    }
}

/// The list of parts: what a sentence could not do, or has no host to do.
struct PartsCard: View {
    let note: String?
    let figures: Figures
    let add: (BlockShape) -> Void
    @State private var metric = Metric.protein
    @State private var chosen: [Part.Kind] = []
    @State private var wide = false
    @State private var added: String?

    private var shape: BlockShape {
        BlockShape(parts: chosen.map { Part($0, $0.needsNumber ? metric : nil) }, size: wide || chosen.count == 3 || chosen == [.goal] ? 2 : 1)
    }

    var body: some View {
        if let note { Text(note).font(.headline) }
        Text("A block holds one to three of these.").foregroundStyle(.secondary)
        Picker("Number", selection: Binding(get: { metric }, set: { next in
            metric = next
            chosen.removeAll { !$0.shows(next) }
        })) {
            ForEach(Metric.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        // A note is the host's to write.
        ForEach(Part.Kind.allCases.filter { $0 != .note }, id: \.self) { kind in
            Toggle(kind.title, isOn: Binding(get: { chosen.contains(kind) }, set: { on in
                added = nil
                if !on { chosen.removeAll { $0 == kind } }
                // The goal band stands alone.
                else if kind == .goal { chosen = [.goal] }
                else { chosen = Array((chosen.filter { $0 != .goal } + [kind]).suffix(3)) }
            })).disabled(!kind.shows(metric))
        }
        if !chosen.isEmpty {
            Toggle("Wide", isOn: $wide).disabled(shape.size == 2 && !wide)
            BlockView(block: Block(shape: shape), figures: figures)
                .padding()
                .fixedSize(horizontal: false, vertical: true)
                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 24))
            if shape.isValid {
                Button("Add this block") {
                    add(shape)
                    added = shape.title
                    chosen = []
                }.buttonStyle(.borderedProminent).foregroundStyle(Color(uiColor: .systemBackground))
            }
        }
        if let added { Text("\(added) is on your Home.") }
    }
}

/// Which kinds Apple Health is read for, and which numbers may go to the home store. All start off.
struct HealthCard: View {
    let health: Health
    /// Whether the diary is the person's own.
    let connected: Bool

    var body: some View {
        Text("Read from Apple Health").font(.headline)
        ForEach(HealthKind.allCases, id: \.self) { kind in
            Toggle(kind.title, isOn: Binding(get: { health.reads.contains(kind) }, set: { on in
                if on { Task { await health.turnOn(kind) } } else { health.turnOff(kind) }
            }))
        }
        if health.reads.contains(.workouts) {
            let count = health.days.workouts.count
            Text(count == 0 ? "No workouts from Apple Health in the last 29 days, or healthr may not read them."
                 : "\(count) workout\(count == 1 ? "" : "s") in the last 29 days.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Text("\(connected ? "" : "Once one is on, Home shows your numbers instead of invented ones. ")healthr never asks for blood pressure or other vitals.")
            .font(.caption).foregroundStyle(.secondary)
        Divider()
        Text("Write to Apple Health").font(.headline)
        Toggle("This app counts my food", isOn: Binding(get: { health.counts }, set: { on in Task { await health.setCounting(on) } }))
            .disabled(!connected && !health.counts)
        Text(countingNote).font(.caption).foregroundStyle(.secondary)
        Divider()
        Text("Send to your home store").font(.headline)
        Text(health.store == nil ? "No home store is connected, so nothing leaves this device. Your choices are kept."
             : "Only what is on here is sent.").font(.caption).foregroundStyle(.secondary)
        ForEach(Metric.allCases, id: \.self) { metric in send(metric.rawValue, metric.title) }
        send(HealthKind.workouts.rawValue, "Workouts")
    }

    private var countingNote: String {
        if !connected { return "Connect your Hermes or your store first. Demo meals are never written." }
        if !health.counts { return "Saves the meals you log from then on. Stop logging food in other apps when you turn it on." }
        guard let from = health.countsFrom else {
            return "Another app has food for today. Saving starts with the first day that has none."
        }
        return "Meals you log from \(dayText(from)) are saved, and follow your corrections."
    }

    private func send(_ name: String, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { health.sends.contains(name) }, set: { health.setSend(name, $0) }))
    }
}
