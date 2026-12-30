import AppIntents
import Observation

@MainActor @Observable
final class GrabRequest {
    static let shared = GrabRequest()
    var pending = false
}

/// Listed in Shortcuts, so the person can put it on the Action button.
struct GrabIntent: AppIntent {
    static let title: LocalizedStringResource = "Grab"
    static let description = IntentDescription("Open the camera to log a meal.")
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        GrabRequest.shared.pending = true
        return .result()
    }
}

struct HealthrShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GrabIntent(), phrases: ["Grab with \(.applicationName)"],
                    shortTitle: "Grab", systemImageName: "camera")
    }
}
