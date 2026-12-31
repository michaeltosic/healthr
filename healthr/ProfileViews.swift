import SwiftUI

private let connectFirst = "Connect your Hermes to see its chats, routines and skills."

private func when(_ date: Date) -> String { date.formatted(.dateTime.day().month().hour().minute()) }

/// The model, routines, skills and tools of a connected Hermes. Each shows only when the host serves it.
struct HostProfileSections: View {
    let meals: Meals
    @State private var running: Routine?

    var body: some View {
        let profile = meals.profile!
        Group {
            if meals.demo || !meals.connected {
                Text(connectFirst).foregroundStyle(.secondary)
            } else if !meals.host.choice.none {
                if let models = profile.models { model(models) }
                if let routines = profile.routines { list(routines) }
                if let skills = profile.skills { list(skills) }
                if let toolsets = profile.toolsets { list(toolsets) }
                if profile.loading { ProgressView("Asking \(meals.host.name)…") }
                if profile.knowsProfile && profile.models == nil && profile.routines == nil && profile.skills == nil {
                    Text("This host offers no model list, routines or skills.").foregroundStyle(.secondary)
                }
                if let problem = profile.problem { Text(problem) }
                Text("Memory, the character file, keys, new routines and skill installs stay in Hermes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            // A task or dialog on a Group or ForEach is attached to each view in it, so both sit on one view.
            Color.clear.frame(height: 0).task(id: meals.address) { await profile.loadProfile() }
        }
    }

    @ViewBuilder private func model(_ providers: [ModelProvider]) -> some View {
        Text("Model for this app’s answers").font(.headline)
        Picker("Model", selection: Binding(
            get: { meals.host.choice.picked },
            set: { picked in
                var next = meals.host.choice
                next.picked = picked
                meals.host.choose(next)
            })) {
            Text("The profile’s default").tag(ModelChoice?.none)
            ForEach(providers, id: \.models) { provider in
                Section(provider.name) {
                    ForEach(provider.models, id: \.self) { Text($0.model).tag(ModelChoice?.some($0)) }
                }
            }
        }
        .pickerStyle(.menu).frame(minHeight: 44)
        Text("Meals are still read with the default, and the profile is not changed.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func list(_ routines: [Routine]) -> some View {
        Text("Routines").font(.headline)
            .confirmationDialog("Run “\(running?.name ?? "")” now?", isPresented: Binding(
                get: { running != nil }, set: { if !$0 { running = nil } }), titleVisibility: .visible, presenting: running) { routine in
                Button("Run now") { Task { await meals.profile.act(.run, on: routine) } }
            } message: { routine in
                Text("It runs in Hermes with its own tools and may send messages."
                     + (routine.paused ? " Running it also resumes it." : ""))
            }
        if routines.isEmpty { Text("None.").foregroundStyle(.secondary) }
        ForEach(routines) { routine in
            VStack(alignment: .leading, spacing: 4) {
                Text(routine.name)
                Group {
                    Text(routine.schedule)
                    if routine.finished { Text("Finished") } else if routine.paused { Text("Paused") }
                    else if let next = routine.next { Text("Next run \(when(next))") }
                    if let last = routine.last {
                        Text("Last run \(when(last))" + (routine.trouble.map { ": \($0)" } ?? ""))
                    }
                }.font(.caption).foregroundStyle(.secondary)
                if !routine.finished {
                    HStack {
                        Button(routine.paused ? "Resume" : "Pause") {
                            Task { await meals.profile.act(routine.paused ? .resume : .pause, on: routine) }
                        }
                        .accessibilityLabel("\(routine.paused ? "Resume" : "Pause") \(routine.name)")
                        Button("Run now") { running = routine }.accessibilityLabel("Run \(routine.name) now")
                    }
                    .buttonStyle(.bordered).frame(minHeight: 44).disabled(meals.profile.loading)
                }
            }
        }
    }

    private func list(_ skills: [Skill]) -> some View {
        DisclosureGroup("Installed skills (\(skills.count))") {
            ForEach(skills, id: \.name) { skill in
                VStack(alignment: .leading) {
                    Text(skill.name)
                    Text(skill.about).font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(minHeight: 44)
    }

    private func list(_ toolsets: [Toolset]) -> some View {
        let on = toolsets.filter(\.on)
        return DisclosureGroup("Tools this app’s chats may use (\(on.count))") {
            ForEach(on, id: \.name) { set in
                VStack(alignment: .leading) {
                    Text(set.label)
                    Text(set.tools.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(on.isEmpty ? "No tools are on." : "\(toolsets.count - on.count) more are off.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minHeight: 44)
    }
}

/// The person's chats on the host, and the one they opened. The field below replies to it.
struct HostChats: View {
    let meals: Meals
    let accent: Color
    let background: Color
    let openTalk: () -> Void
    @State private var telegram = ""
    @State private var asksTelegram = false

    var body: some View {
        let profile = meals.profile!
        Group {
            if meals.host.choice.none {
                Text("No host is picked.").foregroundStyle(.secondary)
            } else if meals.demo || !meals.connected {
                Text(connectFirst).foregroundStyle(.secondary)
            } else if let chat = profile.opened {
                open(chat)
            } else {
                list
            }
            // On the Group it would run for each row, and the button that shows while typing would reset the field.
            Color.clear.frame(height: 0).task(id: [meals.address, meals.host.choice.telegram ?? ""]) {
                telegram = meals.host.choice.telegram ?? ""
                if profile.opened == nil { await profile.loadChats() }
            }
        }
    }

    @ViewBuilder private var list: some View {
        let profile = meals.profile!
        if let chats = profile.chats {
            if chats.isEmpty { Text("No chats of yours yet.").foregroundStyle(.secondary) }
            ForEach(chats) { chat in
                Button { if profile.isCurrent(chat) { openTalk() } else { Task { await profile.open(chat) } } } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(chat.name).lineLimit(2).multilineTextAlignment(.leading)
                        HStack {
                            Text(chat.sourceName)
                            Spacer()
                            if let date = chat.lastActive { Text(when(date)) }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(background, in: RoundedRectangle(cornerRadius: 18))
                }.buttonStyle(.plain)
            }
            if profile.problem == nil { telegramChats }
        } else if profile.knowsChats {
            Text("This host lists no chats.").foregroundStyle(.secondary)
        } else if profile.problem == nil {
            ProgressView("Asking \(meals.host.name)…")
        }
        if let problem = profile.problem {
            Text(problem)
            Button("Try again") { Task { await profile.loadChats() } }.frame(minHeight: 44)
        }
    }

    private var telegramChats: some View {
        DisclosureGroup("Your Telegram chats", isExpanded: $asksTelegram) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Your Telegram user ID")
                TextField("Such as 123456789", text: $telegram)
                    .keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                if telegram != meals.host.choice.telegram ?? "" {
                    Button(telegram.isEmpty ? "Hide my Telegram chats" : "Show my Telegram chats") {
                        var next = meals.host.choice
                        next.telegram = telegram.isEmpty ? nil : telegram
                        meals.host.choose(next)
                        asksTelegram = false
                    }.frame(minHeight: 44)
                }
                Text("Hermes does not say which chats are yours. Shown are this app’s, those typed on the Hermes computer, and Telegram’s under this ID. None is kept on this phone.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(.top, 8)
        }.frame(minHeight: 44)
    }

    @ViewBuilder private func open(_ chat: HermesChat) -> some View {
        let profile = meals.profile!
        Button { profile.close(); Task { await profile.loadChats() } } label: {
            Label("All chats", systemImage: "chevron.left")
        }.frame(minHeight: 44)
        Text(chat.title.isEmpty ? chat.sourceName : chat.title).font(.headline)
        ForEach(Array(profile.lines.enumerated()), id: \.offset) { _, line in
            if line.you {
                let parts = ChatCopy.split(line.text)
                if let earlier = parts.earlier {
                    Text("Copied from an earlier chat:\n\(earlier)").font(.caption).foregroundStyle(.secondary)
                }
                Text(parts.words).padding(12).foregroundStyle(.black)
                    .background(accent, in: RoundedRectangle(cornerRadius: 18))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                Text(line.text).textSelection(.enabled)
            }
        }
        if let writing = profile.writing {
            if !writing.isEmpty { Text(writing) }
            ProgressView("\(meals.host.name) is answering…")
        }
        if profile.reading { ProgressView() }
        if let note = profile.note { Text(note).font(.caption).foregroundStyle(.secondary) }
        if let problem = profile.problem { Text(problem) }
    }
}
