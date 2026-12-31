import SwiftUI

/// The one card of an agent that waits on Home; the rest follow it.
struct AgentCard: View {
    let meals: Meals
    let accent: Color
    @State private var words = ""

    var body: some View {
        if let card = meals.store?.snapshot.agentCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(card.by ?? "").font(.caption).foregroundStyle(.secondary)
                Text(card.question ?? card.result ?? "").font(.headline).fixedSize(horizontal: false, vertical: true)
                if card.question == nil {
                    button("Got it", card)
                } else if let choices = card.choices {
                    HStack { ForEach(choices, id: \.self) { button($0, card) } }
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

    private func button(_ title: String, _ card: Card) -> some View {
        Button { meals.answer(card: card.id, title) } label: {
            Text(title).fontWeight(.semibold).foregroundStyle(.black)
                .padding(.horizontal, 20).frame(minHeight: 44)
                .background(accent, in: Capsule())
        }.buttonStyle(.plain)
    }

    private func send(_ card: Card) {
        let answer = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return }
        meals.answer(card: card.id, answer)
        words = ""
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
                                 ("add_blocks", "Add blocks"), ("health", "Get Apple Health numbers")]

    var body: some View {
        Divider()
        Text("Agents").font(.title2)
        if meals.link == nil {
            Text("Agents come in through your store. Connect one under Your store.").foregroundStyle(.secondary)
        } else {
            ForEach(agents.agents) { agent in
                VStack(alignment: .leading) {
                    Text(agent.name).font(.headline)
                    ForEach(Self.rights, id: \.0) { right, title in
                        Toggle(title, isOn: Binding(
                            get: { agent.rights.contains(right) },
                            set: { on in
                                let next = on ? agent.rights + [right] : agent.rights.filter { $0 != right }
                                run { try await meals.setRights(next, agent: agent.id) }
                            }))
                    }
                    // The store holds no photo, so there is nothing this could open.
                    Toggle("See photos", isOn: .constant(false)).disabled(true)
                    Text("Photos stay on this phone.").font(.caption).foregroundStyle(.secondary)
                    Button("Switch off \(agent.name)", role: .destructive) {
                        run { try await meals.switchOff(agent: agent.id) }
                    }.frame(minHeight: 44)
                }
            }
            if let added {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Copy this now. It is shown only once.").font(.headline)
                    secret("Key", added.key)
                    if let value = added.wake_secret { secret("Wake secret", value) }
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

    private func secret(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.monospaced()).textSelection(.enabled)
            Button("Copy \(title.lowercased())") { UIPasteboard.general.string = value }.frame(minHeight: 44)
        }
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
