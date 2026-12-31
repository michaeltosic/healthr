import SwiftUI

private extension Macro {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(part.title).font(.caption).foregroundStyle(.secondary)
            ProgressView(value: Double(min(max(eaten, 0), goal)), total: Double(goal)).tint(part.color)
            Text("\(eaten.grouped) of \(part.text(goal))").font(.caption)
            Text(part.left(goal - eaten)).font(.subheadline)
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Eaten and left of the day, for energy and each macro.
struct GoalBand: View {
    let goal: Macros?
    let eaten: Macros

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your goal").font(.subheadline)
            if let goal {
                Meter(part: .kcal, eaten: eaten.kcal, goal: goal.kcal)
                // Side by side only while each column fits its words on one line.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top) { meters(goal) }
                    VStack { meters(goal) }
                }
            } else {
                Text("Set one in words or with the steppers.").foregroundStyle(.secondary)
                Text("Eaten today: \(Macro.kcal.text(eaten.kcal)), \(eaten.split)").font(.caption)
            }
        }
    }

    private func meters(_ goal: Macros) -> some View {
        ForEach([Macro.protein, .carbs, .fat], id: \.self) { part in
            Meter(part: part, eaten: eaten[part], goal: goal[part])
        }
    }
}

/// One logged meal, with the same numbers wherever it is listed.
struct MealRow: View {
    let meal: Entry

    var body: some View {
        let numbers = Macros(values: meal.values)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(meal.meal?.last?.plate.title ?? meal.words)
                    .multilineTextAlignment(.leading)
                Spacer()
                Text(Macro.kcal.text(numbers.kcal)).monospacedDigit()
            }
            Text("\(meal.time.formatted(date: .omitted, time: .shortened)) · \(numbers.split)")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Each number of one plate against what is left of its day.
/// `eaten` is the day without the plate before logging, and with it afterwards.
struct PlateLines: View {
    let plate: Macros
    let goal: Macros?
    let eaten: Macros
    let logged: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(logged ? "This meal and its day" : "This plate and today").font(.subheadline)
            ForEach(Macro.allCases, id: \.self) { part in
                let name = Text("\(part.title) \(part.text(plate[part]))")
                let day = Text(remaining(part)).foregroundStyle(.secondary)
                ViewThatFits(in: .horizontal) {
                    HStack { name; Spacer(); day }
                    VStack(alignment: .leading) { name; day }
                }
                .font(.subheadline).monospacedDigit()
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func remaining(_ part: Macro) -> String {
        guard let goal else { return "no goal" }
        let left = goal[part] - eaten[part]
        return logged ? "\(part.left(left)) that day" : "\(part.left(left)), \(part.left(left - plate[part])) after"
    }
}

struct GoalCard: View {
    let goal: Goal?
    let eaten: Macros
    /// Where a proposal comes from, when a host was asked.
    var note: String?
    @Binding var draft: GoalDraft
    let insight: Card?
    let figures: Figures
    let showNumber: (Metric, String, String?) -> Void
    let undo: () -> Void
    let logAsFood: (String) -> Void
    @AppStorage(Reminders.switchKey) private var remind = false

    private var current: Macros? { goal.map { Macros(values: $0.values) } }

    var body: some View {
        if let words = draft.words {
            Text(words).padding(12).background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18))
            if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
        }
        if let question = draft.question { Text(question).font(.title3) }
        if let split = draft.split {
            Text("Proposed · not set yet").font(.caption).foregroundStyle(.secondary)
            numbers(split, against: current)
        } else if let current, let goal {
            if draft.setID != nil {
                Text("Set. Home and your meal cards use it now.")
                Button("Undo this goal", action: undo).frame(minHeight: 44)
            }
            numbers(current, against: nil)
            Text("\(goal.by.map { "Proposed by \($0), set" } ?? "Set") by you on \(goal.from.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Macro.allCases, id: \.self) { part in
                HStack {
                    Text("\(part.title) today")
                    Spacer()
                    Text(part.left(current[part] - eaten[part])).monospacedDigit()
                }.accessibilityElement(children: .combine)
            }
        } else {
            Text("No goal yet. Say one, such as “1,900 kcal”, or start with the steppers.")
        }
        if let words = draft.words {
            Button("Log these words as food instead") { logAsFood(words) }.frame(minHeight: 44)
        }
        Divider()
        Text("Change it without words").font(.subheadline)
        let shown = draft.split ?? current ?? GoalRules.starting
        ForEach(Macro.allCases, id: \.self) { part in
            let up = GoalRules.step(shown, part, up: true)
            let down = GoalRules.step(shown, part, up: false)
            Stepper {
                Text("\(part.title) \(part.text(shown[part]))").monospacedDigit()
            } onIncrement: {
                if let up { propose(up) }
            } onDecrement: {
                if let down { propose(down) }
            }
        }
        Divider()
        Toggle("Remind me before meals", isOn: $remind)
        Text("\(Reminder.leadMinutes) minutes before your usual meal times.").font(.caption).foregroundStyle(.secondary)
        if let insight, let sentence = insight.result {
            Divider()
            Text(insight.by.map { "Newest insight · \($0)" } ?? "Newest insight").font(.caption).foregroundStyle(.secondary)
            Text(sentence)
            if let offered = insight.block, let metric = Metric(rawValue: offered.number) {
                Button { showNumber(metric, offered.face, insight.by) } label: {
                    BlockView(block: Block(id: insight.id, number: offered.number, face: offered.face, size: offered.size,
                                           parts: [], homePosition: nil, widget: false),
                              metric: metric, figures: figures)
                        // The block has the card's own color, so an outline says where it starts.
                        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.primary.opacity(0.12)))
                }.buttonStyle(.plain)
            }
        }
    }

    private func propose(_ split: Macros) {
        draft = GoalDraft()
        draft.split = split == current ? nil : split
    }

    private func numbers(_ split: Macros, against old: Macros?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(Macro.kcal.text(split.kcal)) a day").font(.largeTitle).fontWeight(.light)
            ForEach([Macro.protein, .carbs, .fat], id: \.self) { part in
                HStack {
                    Text("\(part.title) \(part.text(split[part]))")
                    Spacer()
                    if let old, old[part] != split[part] {
                        Text("was \(part.text(old[part]))").font(.caption).foregroundStyle(.secondary)
                    }
                }.accessibilityElement(children: .combine)
            }
            if let old, old.kcal != split.kcal {
                Text("Energy was \(Macro.kcal.text(old.kcal))").font(.caption).foregroundStyle(.secondary)
            }
        }.monospacedDigit()
    }
}
