import SwiftUI

/// The one card of an agent that waits on Home; the rest follow it.
struct AgentCard: View {
    let meals: Meals
    let accent: Color
    @State private var words = ""
    @State private var textHeight: CGFloat = 0
    private static let textLimit: CGFloat = 240

    var body: some View {
        if let card = meals.store?.snapshot.agentCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(card.by ?? "").font(.caption).foregroundStyle(.secondary)
                // The dock does not scroll, so a long text does, and the buttons below it stay in view.
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(card.question ?? card.result ?? "").font(.headline)
                        if let detail = card.detail { Text(detail).font(.callout) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicatorsFlash(onAppear: true)
                .frame(height: min(textHeight, Self.textLimit))
                .id(card.id)
                // A cut can fall between two lines and look like the end, so the person is told.
                if textHeight > Self.textLimit {
                    Text("Scroll to read it all").font(.caption).foregroundStyle(.secondary)
                }
                if card.question == nil {
                    button("Got it", card, filled: true)
                } else if let choices = card.choices {
                    // In a row where they fit, else one under another, as long choices and large text need.
                    ViewThatFits(in: .horizontal) {
                        HStack { buttons(choices, card) }
                        VStack(alignment: .leading) { buttons(choices, card) }
                    }
                } else {
                    HStack {
                        TextField("Your answer", text: $words).textFieldStyle(.roundedBorder)
                            .submitLabel(.send).onSubmit { send(card) }
                        Button("Send") { send(card) }.frame(minWidth: 44, minHeight: 44)
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
            .padding(.horizontal, 10).padding(.top, 8)
        }
    }

    private func buttons(_ choices: [String], _ card: Card) -> some View {
        ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in button(choice, card, filled: index == 0) }
    }

    private func button(_ title: String, _ card: Card, filled: Bool) -> some View {
        Button { meals.answer(card: card.id, title) } label: {
            Text(title).fontWeight(.semibold).foregroundStyle(filled ? Color.black : .primary)
                .padding(.horizontal, 20).frame(minHeight: 44)
                .background(filled ? accent : Color.primary.opacity(0.08), in: Capsule())
        }.buttonStyle(.plain)
    }

    private func send(_ card: Card) {
        let answer = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return }
        meals.answer(card: card.id, answer)
        words = ""
    }
}

/// What an agent says the next meal should be, under its name. `Text` of a string shows it as written.
struct AgentAdvice: View {
    let card: Card

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(card.by ?? "") · for your next meal").font(.caption).foregroundStyle(.secondary)
            Text(card.result ?? "")
        }.accessibilityElement(children: .combine)
    }
}

/// Who the store lets in, what each may do, and what they did.
struct AgentsSection: View {
    let meals: Meals
    @State private var agents = Agents()
    @State private var problem: String?
    @State private var name = ""
    @State private var wake = ""
    @State private var added: NewAgent?

    private static let rights = [("read", "Read"), ("comment", "Comment"), ("correct", "Correct"),
                                 ("add_blocks", "Add blocks"), ("health", "Get Apple Health numbers"),
                                 ("goals", "Propose goals"), ("advice", "Write advice"), ("insights", "Write insights")]

    var body: some View {
        Divider()
        Text("Agents").font(.title2)
        if meals.link == nil {
            Text("Agents come in through your store. Connect one under Your store.").foregroundStyle(.secondary)
        } else {
            ForEach(agents.agents) { agent in
                VStack(alignment: .leading) {
                    Text(agent.name).font(.headline)
                    Toggle("Connected", isOn: Binding(
                        get: { agent.on },
                        set: { on in run { try await meals.set("connected", on: on, agent: agent.id) } }))
                    ForEach(Self.rights, id: \.0) { right, title in
                        Toggle(title, isOn: Binding(
                            get: { agent.rights.contains(right) },
                            set: { on in run { try await meals.set(right, on: on, agent: agent.id) } }))
                    }
                    // The store holds no photo, so there is nothing this could open.
                    Toggle("See photos", isOn: .constant(false)).disabled(true)
                    Text("Photos stay on this phone.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let added, let address = meals.link?.address {
                let text = added.instructions(for: address)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Give this to the agent now. The key is shown only once.").font(.headline)
                    Text(text).font(.callout.monospaced()).textSelection(.enabled)
                    Button("Copy") { UIPasteboard.general.string = text }.frame(minHeight: 44)
                    Button("Done") { self.added = nil }.frame(minHeight: 44)
                }
            }
            Text("Add an agent").font(.headline)
            TextField("Its name", text: $name).textFieldStyle(.roundedBorder)
            TextField("Wake address, if it has one", text: $wake).textFieldStyle(.roundedBorder)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Add an agent") {
                run {
                    added = try await meals.addAgent(name: name.trimmingCharacters(in: .whitespaces),
                                                     wake: wake.trimmingCharacters(in: .whitespaces))
                    (name, wake) = ("", "")
                }
            }.frame(minHeight: 44).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            if let problem { Text(problem) }
            if !agents.did.isEmpty {
                Text("What agents did").font(.headline)
                ForEach(agents.did) { deed in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(deed.agent) · \(Date(timeIntervalSince1970: deed.at).formatted(.dateTime.day().month().hour().minute()))")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(deed.what)
                        if deed.undone { Text("Undone").font(.caption).foregroundStyle(.secondary) }
                        if deed.undoable {
                            Button("Undo") { run { try await meals.undo(change: deed.change) } }
                                .frame(minWidth: 44, minHeight: 44).accessibilityLabel("Undo: \(deed.what)")
                        }
                    }
                }
            }
        }
        Color.clear.frame(height: 0).task(id: meals.link) { await load() }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                problem = nil
            } catch StoreError.refused(422) {
                problem = "A wake address must start with https."
            } catch {
                problem = error.localizedDescription
            }
            await load()
        }
    }

    private func load() async {
        do { agents = try await meals.agents() } catch { problem = error.localizedDescription }
    }
}
