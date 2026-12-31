import AppIntents

/// Listed in Shortcuts, so the person can put Grab on the Action button.
struct HealthrShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GrabIntent(), phrases: ["Grab with \(.applicationName)"],
                    shortTitle: "Grab", systemImageName: "camera")
    }
}
