import SwiftUI

private let hues: [(name: String, color: Color)] = [
    ("Mint", .mint), ("Blue", .cyan), ("Green", .green), ("Yellow", .yellow), ("Pink", .pink),
]

/// The host's face in the color the person gave it; without a host it is a grey dot with closed eyes.
struct HostFace: View {
    let choice: HostChoice
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var blink = false

    var body: some View {
        ZStack {
            Circle().fill(choice.none ? Color.gray.opacity(0.5) : hues[abs(choice.hue) % hues.count].color)
                .frame(width: 36, height: 36)
            HStack(spacing: 7) {
                Capsule().frame(width: 3, height: choice.none || blink ? 1 : 7)
                Capsule().frame(width: 3, height: choice.none || blink ? 1 : 7)
            }.foregroundStyle(.black)
        }.accessibilityHidden(true)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 2).repeatForever(autoreverses: true)) { blink = true }
            }
    }
}

private struct Pill: View {
    let title: String
    var filled: Color?
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            Text(title).fontWeight(.semibold).foregroundStyle(filled == nil ? Color.primary : .black)
                .padding(.horizontal, 20).frame(minHeight: 44)
                .background(filled ?? Color.primary.opacity(0.08), in: Capsule())
        }.buttonStyle(.plain)
    }
}

/// What a card would do, and the two presses that answer it.
private struct Offer: View {
    let meals: Meals
    let card: HostCard
    let accent: Color
    let openDraft: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(card.title).font(.headline)
            if !card.why.isEmpty { Text(card.why).font(.callout) }
            let lines = changes
            if !lines.isEmpty {
                // A correction can list many foods; the dock must leave Home in view.
                Text((lines.prefix(4) + (lines.count > 4 ? ["and \(lines.count - 4) more"] : [])).joined(separator: "\n"))
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var changes: [String] {
        if let before = card.before, let after = card.after { return Plate.changes(from: before, to: after) }
        return card.foods.map { "\($0.name), \($0.grams) g" }
    }

    private var titles: (yes: String, no: String) {
        switch card.kind {
        case .correct: return ("Change it", "Leave it")
        case .meal: return ("Add it", "Not today")
        case .suggest: return (card.foods.isEmpty ? "Got it" : "Grab it", "Not today")
        case .block: return ("Add the block", "No thanks")
        }
    }

    @ViewBuilder private var buttons: some View {
        Pill(title: titles.yes, filled: accent) { if let id = meals.host.accept() { openDraft(id) } }
        Pill(title: titles.no) { meals.host.decline() }
    }
}

/// What a yes did, with its way back.
private struct Done: View {
    let meals: Meals
    let done: HostUndo

    var body: some View {
        HStack {
            Text(done.said)
            Spacer()
            if done.entry != nil || done.block != nil { Pill(title: "Undo") { meals.host.undo() } }
            Pill(title: "OK") { meals.host.dismiss() }
        }
    }
}

/// The host's one card above the field. While Home is scrolled it is a line; a tap raises it again.
/// `other` shows when the host has nothing.
struct HostDock<Other: View>: View {
    let meals: Meals
    let accent: Color
    @Binding var folded: Bool
    let openDraft: (UUID) -> Void
    @ViewBuilder let other: () -> Other

    var body: some View {
        let host = meals.host!
        let card = host.talk.card
        let done = host.talk.done
        if !host.choice.none && (card != nil || done != nil) {
            Group {
                if folded {
                    Button { folded = false } label: {
                        HStack {
                            HostFace(choice: host.choice)
                            Text(card?.title ?? done?.said ?? "").lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.up")
                        }.frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the whole card")
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            HostFace(choice: host.choice)
                            Text(host.name).font(.caption).foregroundStyle(.secondary)
                        }
                        if let card {
                            Offer(meals: meals, card: card, accent: accent, openDraft: openDraft)
                        } else if let done {
                            Done(meals: meals, done: done)
                        }
                    }
                }
            }
            .padding(folded ? 8 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
            .padding(.horizontal, 10).padding(.top, 8)
        } else {
            other()
        }
    }
}

/// The conversation: the person's words, the newest answer as a headline, what it offers and what to ask next.
struct AnswerCard: View {
    let meals: Meals
    let accent: Color
    let figures: Figures
    let openDraft: (UUID) -> Void
    let logAsFood: (String) -> Void
    @ScaledMetric(relativeTo: .title2) private var headlineSize = 24.0

    var body: some View {
        let host = meals.host!
        let turns = host.talk.turns
        let last = turns.last
        HStack {
            HostFace(choice: host.choice)
            VStack(alignment: .leading) {
                Text(host.choice.none ? "No host" : host.name).font(.headline)
                if !host.choice.none { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
        }.accessibilityElement(children: .combine)
        if turns.isEmpty {
            Text(host.there ? "Ask about your day, or ask for a block on Home." : HostChat.needsHost).foregroundStyle(.secondary)
        }
        ForEach(turns) { turn in
            if turn.you {
                Text(turn.text).padding(12).foregroundStyle(.black).background(accent, in: RoundedRectangle(cornerRadius: 18))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else if turn.id == last?.id && host.writing == nil {
                headline(turn.text)
            } else {
                Text(turn.text)
            }
        }
        if let writing = host.writing {
            if !writing.isEmpty { headline(writing) }
            ProgressView("\(host.name) is answering…")
        }
        if let problem = host.problem {
            Text(problem)
            if host.there && host.writing == nil { Pill(title: "Try again") { host.askAgain() } }
        }
        if !host.choice.none, let card = host.talk.card {
            if let offered = card.block, let metric = Metric(rawValue: offered.number) {
                BlockView(block: Block(id: UUID(), number: offered.number, face: offered.face, size: offered.size, parts: [],
                                       homePosition: nil, widget: false, by: host.name), metric: metric, figures: figures)
                    .fixedSize(horizontal: false, vertical: true)
                    // The block's own fill is the card's, so only an edge shows where it ends.
                    .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Color.primary.opacity(0.12)))
            }
            Offer(meals: meals, card: card, accent: accent, openDraft: openDraft)
                .padding().background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 24))
        } else if let done = host.talk.done {
            Done(meals: meals, done: done)
        }
        if host.writing == nil, let followups = last?.followups, !followups.isEmpty {
            ForEach(followups, id: \.self) { words in Pill(title: words) { host.ask(words) } }
        }
        if let words = turns.last(where: \.you)?.text, !Spoken.isQuestion(words), Spoken.yes(words) == nil {
            Button("Log these words as food instead") { logAsFood(words) }.frame(minHeight: 44)
        }
    }

    private var subtitle: String {
        return meals.connected ? "Your Hermes" : meals.demo ? "Made-up host · offline demo" : "Not connected"
    }

    /// The first sentence is the answer; the rest follows under it.
    @ViewBuilder private func headline(_ text: String) -> some View {
        let end = text.range(of: #"[.?!](\s|$)|\n"#, options: .regularExpression)?.upperBound ?? text.endIndex
        Text(text[..<end].trimmingCharacters(in: .whitespacesAndNewlines)).font(.system(size: headlineSize, weight: .light))
        let rest = text[end...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { Text(rest) }
    }
}

/// The host's name and color, or no host.
struct HostPick: View {
    let meals: Meals

    var body: some View {
        let host = meals.host!
        if !host.choice.none {
            TextField("Host name", text: Binding(
                get: { host.choice.name },
                set: { name in change { $0.name = String(name.prefix(12)) } }))
                .textFieldStyle(.roundedBorder)
            HStack {
                ForEach(Array(hues.enumerated()), id: \.offset) { index, hue in
                    Button { change { $0.hue = index } } label: {
                        Circle().fill(hue.color).frame(width: 30, height: 30)
                            .overlay { if host.choice.hue == index { Circle().strokeBorder(Color.primary, lineWidth: 3) } }
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(hue.name)
                    .accessibilityAddTraits(host.choice.hue == index ? .isSelected : [])
                }
            }
        }
        Toggle("No host", isOn: Binding(get: { host.choice.none }, set: { none in change { $0.none = none } }))
        if host.choice.none {
            Text("The app logs, counts and draws. It does not talk, and nothing is sent to Hermes.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func change(_ edit: (inout HostChoice) -> Void) {
        var next = meals.host.choice
        edit(&next)
        meals.host.choose(next)
    }
}
