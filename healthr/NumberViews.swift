import SwiftUI
import Charts

extension Metric {
    var color: Color {
        switch self {
        case .protein: return .pink
        case .kcal: return .primary
        case .sleep: return .indigo
        case .asleep: return .purple
        case .steps: return .green
        case .weight: return .teal
        case .meals: return .brown
        }
    }
}

private let faces = [("today", "Today"), ("trend", "Trend"), ("pareto", "Pareto")]

/// Why a number has nothing to show, or nil when it has.
private func missing(_ metric: Metric, _ values: DayValues, _ figures: Figures) -> String? {
    guard values.isEmpty else { return nil }
    if let kind = HealthKind(metric), !figures.demo, !figures.reads.contains(kind) {
        // Food still comes from the diary.
        return kind == .food ? "Nothing logged yet." : "Off. Turn on Apple Health to see it."
    }
    if metric == .meals { return "Nothing logged yet." }
    return "Nothing from Apple Health. Check that healthr may read it in the Health app, or none is recorded yet."
}

/// What today shows: today's value, and for weight the last one weighed.
private func current(_ metric: Metric, _ values: DayValues, _ figures: Figures) -> Double? {
    if metric == .weight { return values.max { $0.key < $1.key }?.value }
    return values[dayKey(figures.now, calendar: figures.calendar)]
}

private func dayText(_ day: String) -> String {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return day }
    return "\(parts[2]) \(Pareto.months[parts[1] - 1])"
}

private func goalLine(_ metric: Metric, _ target: Target?) -> String {
    guard let target else { return "No goal set" }
    switch metric {
    case .asleep: return "by \(metric.text(target.value))"
    case .weight, .kcal: return "goal \(metric.text(target.value))"
    default: return "of \(metric.text(target.value))"
    }
}

private func trend(_ metric: Metric, _ values: DayValues, _ days: Int, _ figures: Figures) -> Trend {
    Trend(values, days: days, now: figures.now, calendar: figures.calendar) { figures.target(metric, on: $0) }
}

private func pareto(_ metric: Metric, _ values: DayValues, _ days: Int, _ figures: Figures) -> Pareto {
    if metric == .weight {
        // Without a goal the unwanted direction is up.
        let gaining = figures.target(.weight, on: figures.now)?.atLeast != true
        return Pareto.byMonth(values, now: figures.now, gaining: gaining, calendar: figures.calendar)
    }
    return Pareto.byWeekday(values, days: days, now: figures.now, calendar: figures.calendar) {
        figures.target(metric, on: $0)
    }
}

/// Why a Pareto cannot be drawn, or nil when it can.
private func paretoNote(_ metric: Metric, _ found: Pareto, _ days: Int, _ figures: Figures) -> String? {
    if metric == .weight {
        if found.counted < 2 { return "Too few months so far. Weight by month needs 2 with a weighing." }
        return found.bars.isEmpty ? "No month moved away from your goal." : nil
    }
    if figures.target(metric, on: figures.now) == nil { return "Set a goal to see what causes the gap." }
    if found.counted < enoughDays {
        return "Only \(found.counted) of the last \(days) days \(found.counted == 1 ? "has" : "have") a number and a goal. A Pareto needs \(enoughDays)."
    }
    return found.bars.isEmpty ? "No day missed the goal." : nil
}

private func topShare(_ found: Pareto) -> (percent: Int, names: String) {
    let top = found.bars.prefix(2)
    return (Int(((top.last?.running ?? 0) * 100).rounded()), top.map(\.label).joined(separator: " and "))
}

private struct LineChart: View {
    let metric: Metric
    let found: Trend
    let goal: Double?
    var selection: Binding<String?>?

    var body: some View {
        let chart = Chart {
            if let goal {
                RuleMark(y: .value("Goal", goal)).lineStyle(.init(dash: [3, 4])).foregroundStyle(.secondary)
            }
            ForEach(found.points, id: \.day) { point in
                if let value = point.value {
                    LineMark(x: .value("Day", point.day), y: .value(metric.title, value)).foregroundStyle(metric.color)
                    // Dots keep a day between two gaps visible.
                    PointMark(x: .value("Day", point.day), y: .value(metric.title, value)).foregroundStyle(metric.color).symbolSize(14)
                }
            }
            if let day = selection?.wrappedValue { RuleMark(x: .value("Day", day)).foregroundStyle(.secondary) }
        }
        .chartXScale(domain: found.points.map(\.day))
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis(.hidden)
        if let selection {
            chart.chartXSelection(value: selection)
        } else {
            chart.chartYAxis(.hidden).allowsHitTesting(false)
        }
    }
}

private struct ParetoChart: View {
    let metric: Metric
    let found: Pareto
    var small = false

    var body: some View {
        Chart {
            ForEach(Array(found.bars.enumerated()), id: \.offset) { index, bar in
                BarMark(x: .value("When", bar.label), y: .value("Share", bar.share * 100))
                    .foregroundStyle(metric.color.opacity(index < 2 ? 1 : 0.4))
                    // The line starts on the first bar's top, so that bar holds its amount inside.
                    .annotation(position: index == 0 ? .overlay : .top, alignment: index == 0 ? .top : .center) {
                        if !small {
                            Text(amount(bar.value)).font(.caption2).padding(.top, index == 0 ? 8 : 0)
                                .foregroundStyle(index == 0 ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                        }
                    }
                    .accessibilityLabel(bar.label)
                    .accessibilityValue("\(amount(bar.value)), \(Int((bar.running * 100).rounded()))% together")
                if !small {
                    LineMark(x: .value("When", bar.label), y: .value("Together", bar.running * 100)).foregroundStyle(.primary)
                    PointMark(x: .value("When", bar.label), y: .value("Together", bar.running * 100)).foregroundStyle(.primary)
                }
            }
            if !small {
                RuleMark(y: .value("80%", 80)).lineStyle(.init(dash: [3, 4])).foregroundStyle(.secondary)
                    .annotation(position: .top, alignment: .leading) { Text("80%").font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .chartYScale(domain: 0...(small ? (found.bars.first?.share ?? 1) * 100 : 112))
        .chartYAxis(.hidden)
    }

    private func amount(_ value: Double) -> String {
        switch metric {
        case .sleep: return String(format: "%.1f h", value)
        case .asleep: return "\(Int((value * 60).rounded())) min"
        case .weight: return String(format: "%.1f kg", value)
        default: return metric.text(value)
        }
    }
}

private struct BlockView: View {
    let block: Block
    let metric: Metric
    let figures: Figures
    @ScaledMetric(relativeTo: .title) private var numberSize = 32.0

    var body: some View {
        let values = figures.values(metric)
        VStack(alignment: .leading, spacing: 6) {
            Text(block.face == "today" ? metric.title : "\(metric.title) · \(block.face == "trend" ? "14 days" : "Pareto")")
                .font(.caption).foregroundStyle(.secondary)
            if let note = missing(metric, values, figures) {
                Text(note).font(.caption).foregroundStyle(.secondary)
            } else if block.face == "trend" {
                let found = trend(metric, values, 14, figures)
                if found.measured < enoughDays {
                    Text("\(found.measured) of \(enoughDays) days needed").font(.caption)
                } else {
                    number(found.average.map(metric.text) ?? "–")
                    Text(found.judged == 0 ? "No goal set" : "\(found.onTarget) of \(found.judged) on target").font(.caption).foregroundStyle(.secondary)
                    LineChart(metric: metric, found: found, goal: figures.target(metric, on: figures.now)?.value)
                        .frame(height: 44).accessibilityHidden(true)
                }
            } else if block.face == "pareto" {
                let found = pareto(metric, values, 14, figures)
                if let note = paretoNote(metric, found, 14, figures) {
                    Text(note).font(.caption)
                } else {
                    number("\(topShare(found).percent)%")
                    Text("of the gap: \(topShare(found).names)").font(.caption).foregroundStyle(.secondary)
                    ParetoChart(metric: metric, found: found, small: true).frame(height: 64).accessibilityHidden(true)
                }
            } else {
                number(current(metric, values, figures).map(metric.text) ?? "–")
                Text(goalLine(metric, figures.target(metric, on: figures.now))).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
    }

    private func number(_ text: String) -> some View {
        Text(text).font(.system(size: numberSize, weight: .light))
            .foregroundStyle(metric.color).lineLimit(1).minimumScaleFactor(0.6)
    }
}

/// Home's blocks, two small ones to a row and a wide one alone.
struct NumberBlocks: View {
    let figures: Figures
    var selected: UUID?
    let tap: (Block) -> Void
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(spacing: 10) {
            ForEach(rows, id: \.first?.id) { row in
                HStack(spacing: 10) {
                    ForEach(row) { block in
                        if let metric = block.number.flatMap(Metric.init(rawValue:)) {
                            Button { tap(block) } label: { BlockView(block: block, metric: metric, figures: figures) }
                                .buttonStyle(.plain)
                                .overlay {
                                    if selected == block.id { RoundedRectangle(cornerRadius: 24).strokeBorder(Color.primary, lineWidth: 2) }
                                }
                                .accessibilityAddTraits(selected == block.id ? .isSelected : [])
                        }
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
        for block in figures.snapshot.home {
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
        if let note = paretoNote(metric, found, days, figures) {
            Text(note)
        } else {
            let top = topShare(found)
            big("\(top.percent)%")
            Text(metric == .weight ? "of the change away from your goal came in \(top.names)." : "of the gap falls on \(top.names).")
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

    var body: some View {
        Picker("What to show", selection: $face) {
            ForEach(faces, id: \.0) { Text($0.1).tag($0.0) }
        }.pickerStyle(.segmented)
    }
}

/// The small card that moves, resizes, removes and adds Home's blocks.
struct EditHomeCard: View {
    let home: [Block]
    @Binding var selected: UUID?
    let edit: ((inout [Block]) -> Void) -> Void
    @State private var before: [Block]?
    @State private var metric = Metric.protein
    @State private var face = "trend"

    var body: some View {
        if let index = home.firstIndex(where: { $0.id == selected }), let metric = home[index].number.flatMap(Metric.init(rawValue:)) {
            Text("\(metric.title), \(faces.first { $0.0 == home[index].face }?.1.lowercased() ?? "")").font(.headline)
            Picker("What it shows", selection: Binding(get: { home[index].face }, set: { face in change { $0[index].face = face } })) {
                ForEach(faces, id: \.0) { Text($0.1).tag($0.0) }
            }.pickerStyle(.segmented)
            ViewThatFits(in: .horizontal) {
                HStack { tools(index) }
                VStack(alignment: .leading) { tools(index) }
            }.buttonStyle(.bordered)
        } else {
            Text("Tap a block on Home. Then move it or change it.").foregroundStyle(.secondary)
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
                let block = Block(id: UUID(), number: metric.rawValue, face: face, size: face == "today" ? 1 : 2,
                                  parts: [], homePosition: nil, widget: false)
                change { $0.append(block) }
                selected = block.id
            }.buttonStyle(.bordered)
        }
        Divider()
        Button("Start over with the first blocks") {
            let old = home
            change { $0 = Snapshot.firstHome }
            before = old
            selected = nil
        }.frame(minHeight: 44)
        if let before {
            Button("Undo start over") {
                edit { $0 = before }
                self.before = nil
            }.frame(minHeight: 44)
        }
    }

    private func change(_ body: (inout [Block]) -> Void) {
        // Any other change makes the undo of start over stale.
        before = nil
        edit(body)
    }

    @ViewBuilder private func tools(_ index: Int) -> some View {
        Button(home[index].size == 2 ? "Small" : "Wide") { change { $0[index].size = $0[index].size == 2 ? 1 : 2 } }
        Button("Earlier") { change { $0.swapAt(index, index - 1) } }.disabled(index == 0)
        Button("Later") { change { $0.swapAt(index, index + 1) } }.disabled(index == home.count - 1)
        Button("Remove", role: .destructive) {
            change { $0.remove(at: index) }
            selected = nil
        }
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
