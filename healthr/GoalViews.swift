import SwiftUI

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
            UncountedNote(count: meal.uncounted)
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
    /// Foods the plate and its day leave out, and the way to them.
    let uncounted: Int
    let showUncounted: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(logged ? "This meal and its day" : "This plate and today").font(.subheadline)
            if uncounted > 0 {
                Button(action: showUncounted) { UncountedNote(count: uncounted).frame(minHeight: 44) }.buttonStyle(.plain)
            }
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
    let showUncounted: (UUID) -> Void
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
            if let meal = figures.snapshot.meals(on: figures.now, calendar: figures.calendar).first(where: { $0.uncounted > 0 }),
               figures.uncounted(on: figures.now) > 0 {
                Button { showUncounted(meal.id) } label: {
                    UncountedNote(count: figures.uncounted(on: figures.now)).frame(minHeight: 44)
                }.buttonStyle(.plain)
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
            if let offered = insight.block, let metric = offered.number.flatMap(Metric.init(rawValue:)) {
                Button { showNumber(metric, offered.face, insight.by) } label: {
                    BlockView(block: Block(id: insight.id, shape: offered), figures: figures)
                        .padding()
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
