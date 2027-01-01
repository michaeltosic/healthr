import AppIntents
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

let faces = [("today", "Today"), ("trend", "Trend"), ("pareto", "Pareto")]

/// Why a number has nothing to show, or nil when it has.
func missing(_ metric: Metric, _ values: DayValues, _ figures: Figures) -> String? {
    guard values.isEmpty else { return nil }
    if let kind = HealthKind(metric), !figures.demo, !figures.reads.contains(kind) {
        // Food still comes from the diary.
        return kind == .food ? "Nothing logged yet." : "Off. Turn on Apple Health to see it."
    }
    if metric == .meals { return "Nothing logged yet." }
    return "Nothing from Apple Health. Check that healthr may read it in the Health app, or none is recorded yet."
}

/// What today shows: today's value, and for weight the last one weighed.
func current(_ metric: Metric, _ values: DayValues, _ figures: Figures) -> Double? {
    if metric == .weight { return values.max { $0.key < $1.key }?.value }
    return values[dayKey(figures.now, calendar: figures.calendar)]
}

func dayText(_ day: String) -> String {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return day }
    return "\(parts[2]) \(Pareto.months[parts[1] - 1])"
}

func goalLine(_ metric: Metric, _ target: Target?) -> String {
    guard let target else { return "No goal set" }
    switch metric {
    case .asleep: return "by \(metric.text(target.value))"
    case .weight, .kcal: return "goal \(metric.text(target.value))"
    default: return "of \(metric.text(target.value))"
    }
}

func trend(_ metric: Metric, _ values: DayValues, _ days: Int, _ figures: Figures) -> Trend {
    Trend(values, days: days, now: figures.now, calendar: figures.calendar) { figures.target(metric, on: $0) }
}

func pareto(_ metric: Metric, _ values: DayValues, _ days: Int, _ figures: Figures) -> Pareto {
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
func paretoNote(_ metric: Metric, _ found: Pareto, _ days: Int, _ figures: Figures) -> String? {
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

func topShare(_ found: Pareto) -> (percent: Int, names: String) {
    let top = found.bars.prefix(2)
    return (Int(((top.last?.running ?? 0) * 100).rounded()), top.map(\.label).joined(separator: " and "))
}

struct LineChart: View {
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

struct ParetoChart: View {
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
        .chartXAxis(small ? .hidden : .automatic)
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

/// A label under each bar of a small chart, on as many lines as it takes to show every label in full.
/// A chart's own axis cuts them off instead.
struct BarLabels: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let label = largest(subviews), width = proposal.width ?? label.width * CGFloat(subviews.count)
        return CGSize(width: width, height: CGFloat(labelLines(subviews.count, widest: label.width, in: width)) * label.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = largest(subviews), lines = labelLines(subviews.count, widest: size.width, in: bounds.width)
        for (index, label) in subviews.enumerated() {
            label.place(at: CGPoint(x: bounds.minX + bounds.width * (CGFloat(index) + 0.5) / CGFloat(subviews.count),
                                    y: bounds.minY + CGFloat(index % lines) * size.height), anchor: .top, proposal: .unspecified)
        }
    }

    private func largest(_ subviews: Subviews) -> CGSize {
        subviews.map { $0.sizeThatFits(.unspecified) }.reduce(.zero) { CGSize(width: max($0.width, $1.width), height: max($0.height, $1.height)) }
    }
}

/// One block as Home and its widget draw it. The caller puts the background behind it.
struct BlockView: View {
    let block: Block
    let figures: Figures
    /// A widget has a fixed height, so it is drawn closer.
    var compact = false
    @ScaledMetric(relativeTo: .title) private var numberSize = 32.0
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Group {
            if let metric = block.metric {
                face(metric, block.face)
            } else {
                let parts = block.parts.compactMap(Part.init)
                // Side by side in a wide block, unless the words would no longer fit.
                let wide = block.size == 2 && parts.count > 1 && !type.isAccessibilitySize
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                layout {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        view(part).frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func caption(_ text: String, _ font: Font = .caption) -> some View {
        Text(text).font(font).foregroundStyle(.secondary)
    }

    /// A number as today's value, its trend or its Pareto.
    @ViewBuilder private func face(_ metric: Metric, _ face: String) -> some View {
        if compact && face == "pareto" {
            // A widget's height is fixed, so the number gets smaller, and then the text, until every word fits.
            let fits: [(DynamicTypeSize, Double)] = DynamicTypeSize.allCases.filter { $0 <= type }.reversed()
                .flatMap { [($0, 1), ($0, 0.7)] } + [(.xSmall, 0.5)]
            ViewThatFits(in: .vertical) {
                ForEach(Array(fits.enumerated()), id: \.offset) { _, fit in
                    drawn(metric, face, scale: fit.1).dynamicTypeSize(fit.0)
                }
            }
        } else {
            drawn(metric, face)
        }
    }

    private func drawn(_ metric: Metric, _ face: String, scale: Double = 1) -> some View {
        let values = figures.values(metric)
        return VStack(alignment: .leading, spacing: compact ? 2 : 6) {
            caption(face == "today" ? metric.title : "\(metric.title) · \(face == "trend" ? "14 days" : "Pareto")")
            if let note = missing(metric, values, figures) {
                caption(note)
            } else if face == "trend" {
                let found = trend(metric, values, 14, figures)
                if found.measured < enoughDays {
                    Text("\(found.measured) of \(enoughDays) days needed").font(.caption)
                } else {
                    number(found.average.map(metric.text) ?? "–", metric)
                    caption(found.judged == 0 ? "No goal set" : "\(found.onTarget) of \(found.judged) on target")
                    UncountedNote(count: figures.uncounted(on: figures.days(behind: metric, face: face, last: 14)))
                    LineChart(metric: metric, found: found, goal: figures.target(metric, on: figures.now)?.value)
                        .frame(maxHeight: 44).accessibilityHidden(true)
                }
            } else if face == "pareto" {
                let found = pareto(metric, values, 14, figures)
                if let note = paretoNote(metric, found, 14, figures) {
                    Text(note).font(.caption)
                } else {
                    let top = topShare(found)
                    if compact {
                        Text("\(Text("\(top.percent)%").font(.system(size: numberSize * scale, weight: .light)).foregroundStyle(metric.color)) of the gap: \(top.names)")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        number("\(top.percent)%", metric)
                        caption("of the gap: \(top.names)")
                    }
                    ParetoChart(metric: metric, found: found, small: true)
                        .frame(minHeight: 4, idealHeight: compact ? 12 : 48, maxHeight: 48).accessibilityHidden(true)
                    BarLabels {
                        ForEach(Array(found.bars.enumerated()), id: \.offset) { caption($1.label, .caption2) }
                    }.accessibilityHidden(true)
                }
                UncountedNote(count: figures.uncounted(on: figures.days(behind: metric, face: face, last: 14)))
            } else {
                number(current(metric, values, figures).map(metric.text) ?? "–", metric)
                caption(goalLine(metric, figures.target(metric, on: figures.now)))
                missingNote(metric)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func view(_ part: Part) -> some View {
        switch part.kind {
        case .number: if let metric = part.metric { face(metric, "today") }
        case .line: if let metric = part.metric { face(metric, "trend") }
        case .pareto: if let metric = part.metric { face(metric, "pareto") }
        case .gauge: if let metric = part.metric { gauge(metric) }
        case .left: if let metric = part.metric { left(metric) }
        case .photos: photos
        case .goal: GoalBand(goal: figures.snapshot.goal(on: figures.now, calendar: figures.calendar).map { Macros(values: $0.values) },
                             eaten: figures.food(on: figures.now) ?? Macros(), uncounted: figures.noted ? 0 : figures.uncounted(on: figures.now),
                             compact: compact, energyOnly: compact && block.size == 1)
        case .note:
            VStack(alignment: .leading, spacing: 4) {
                if let by = block.by { caption("From \(by)") }
                Text(part.note ?? "").font(compact ? .caption : .body)
            }
        }
    }

    private func gauge(_ metric: Metric) -> some View {
        let value = current(metric, figures.values(metric), figures)
        let target = figures.target(metric, on: figures.now)
        return VStack(alignment: .leading, spacing: 4) {
            caption(metric.title)
            if let target {
                Gauge(value: min(max(value ?? 0, 0), target.value), in: 0...target.value) {
                    Text(metric.title)
                } currentValueLabel: {
                    Text(value.map { "\(Int((100 * $0 / target.value).rounded()))%" } ?? "–")
                }
                .gaugeStyle(.accessoryCircularCapacity).tint(metric.color)
                .accessibilityValue("\(value.map(metric.text) ?? "nothing yet"), \(goalLine(metric, target))")
                caption("\(value.map(metric.text) ?? "–") \(goalLine(metric, target))")
            } else {
                caption("No goal set")
            }
            missingNote(metric)
        }
    }

    private func left(_ metric: Metric) -> some View {
        let value = current(metric, figures.values(metric), figures) ?? 0
        let target = figures.target(metric, on: figures.now)
        return VStack(alignment: .leading, spacing: 2) {
            caption(metric.title)
            if let target {
                // Energy is a ceiling and the rest are floors, so only energy can be over.
                let over = !target.atLeast && value > target.value
                number(metric.text(over ? value - target.value : max(0, target.value - value)), metric)
                caption(over ? "over" : "left")
            } else {
                caption("No goal set")
            }
            missingNote(metric)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func missingNote(_ metric: Metric) -> some View {
        if metric == .protein || metric == .kcal { UncountedNote(count: figures.uncounted(on: figures.now)) }
    }

    @ViewBuilder private var photos: some View {
        VStack(alignment: .leading, spacing: 4) {
            caption("Last meals")
            if figures.photos.isEmpty {
                caption("No meal photos yet.")
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(figures.photos.enumerated()), id: \.offset) { _, data in
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { if let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFill() } }
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }.accessibilityElement().accessibilityLabel("Photos of your last meals")
            }
        }
    }

    private func number(_ text: String, _ metric: Metric) -> some View {
        Text(text).font(.system(size: numberSize, weight: .light))
            .foregroundStyle(metric.color).lineLimit(1).minimumScaleFactor(0.5)
    }
}

private extension Block {
    func showing(_ count: Int) -> Block {
        var block = self
        block.parts = Array(parts.prefix(count))
        return block
    }
}

/// A block as its placed widget draws it, and as the app previews it.
struct WidgetBlockView: View {
    let block: Block
    let figures: Figures
    /// In the preview, Grab is shown but cannot be pressed.
    var preview = false

    var body: some View {
        let shown = block.asWidget
        VStack(alignment: .leading, spacing: 4) {
            // As many parts as the widget's size holds, from the first.
            ViewThatFits(in: .vertical) {
                ForEach(Array(stride(from: max(shown.parts.count, 1), through: 1, by: -1)), id: \.self) { count in
                    BlockView(block: shown.showing(count), figures: figures, compact: true)
                }
            }
            if figures.demo || block.grab == true {
                HStack {
                    if figures.demo { Text("Demo").font(.caption2).foregroundStyle(.secondary) }
                    Spacer()
                    if block.grab == true {
                        Button(intent: GrabIntent()) { Text("Grab").font(.caption.weight(.semibold)).foregroundStyle(.black).fixedSize() }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                            .tint(Color(red: 1, green: 0.66, blue: 0.25))
                            .allowsHitTesting(!preview).accessibilityHidden(preview)
                    }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

extension Macro {
    var color: Color {
        switch self {
        case .kcal: return .primary
        case .protein: return .pink
        case .carbs: return .blue
        case .fat: return .mint
        }
    }
}

private struct Meter: View {
    let part: Macro
    let eaten: Int
    let goal: Int
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 5) {
            Text(part.title).font(.caption).foregroundStyle(.secondary)
            ProgressView(value: Double(min(max(eaten, 0), goal)), total: Double(goal)).tint(part.color)
            if !compact { Text("\(eaten.grouped) of \(part.text(goal))").font(.caption) }
            Text(part.left(goal - eaten)).font(compact ? .caption : .subheadline)
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The warning beside a total that leaves foods out; nothing when it leaves none.
struct UncountedNote: View {
    let count: Int

    var body: some View {
        if count > 0 {
            Label { Text(uncountedNote(count)) } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }.font(.caption).minimumScaleFactor(0.75)
        }
    }
}

/// Eaten and left of the day, for energy and each macro.
struct GoalBand: View {
    let goal: Macros?
    let eaten: Macros
    var uncounted = 0
    /// Without the title and the eaten-of line, to fit a widget.
    var compact = false
    /// A small widget has room for energy alone.
    var energyOnly = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            if !compact { Text("Your goal").font(.subheadline) }
            UncountedNote(count: uncounted)
            if let goal {
                Meter(part: .kcal, eaten: eaten.kcal, goal: goal.kcal, compact: compact)
                // Side by side only while each column fits its words on one line.
                if !energyOnly {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top) { meters(goal) }
                        VStack { meters(goal) }
                    }
                }
            } else {
                Text("Set one in words or with the steppers.").foregroundStyle(.secondary)
                Text("Eaten today: \(Macro.kcal.text(eaten.kcal)), \(eaten.split)").font(.caption)
            }
        }
    }

    private func meters(_ goal: Macros) -> some View {
        ForEach([Macro.protein, .carbs, .fat], id: \.self) { part in
            Meter(part: part, eaten: eaten[part], goal: goal[part], compact: compact)
        }
    }
}

