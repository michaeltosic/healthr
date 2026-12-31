import BackgroundTasks
import OSLog
import SwiftUI
import UserNotifications

/// Hands the reminders to iOS, which shows them with the app closed and with no network.
@MainActor @Observable
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Reminders()
    static let switchKey = "remindBeforeMeals"
    static let notNowKey = "remindersNotNow"
    /// Also listed in Info.plist, or iOS refuses it.
    static let taskID = "org.healthr.app.reminders"
    private static let category = "meal", grab = "grab", later = "notNow"

    private(set) var denied = false
    private var on: Bool { UserDefaults.standard.bool(forKey: Self.switchKey) }

    static func ids(_ saved: String) -> Set<String> { Set(saved.split(separator: "\n").map(String.init)) }

    /// Must run before the app has finished launching, or an action that launched it is lost.
    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [
            UNNotificationAction(identifier: Self.grab, title: "Grab", options: .foreground),
            UNNotificationAction(identifier: Self.later, title: "Not now"),
        ], intentIdentifiers: [])])
    }

    func notNow(_ id: String) async {
        let saved = (UserDefaults.standard.string(forKey: Self.notNowKey) ?? "").split(separator: "\n").map(String.init)
        // Only today's can still matter, far fewer than these.
        UserDefaults.standard.set((saved + [id]).suffix(12).joined(separator: "\n"), forKey: Self.notNowKey)
        await refresh()
    }

    /// Schedules everything again, because iOS fixes a notification's text when it is scheduled.
    func refresh() async {
        // Meals must not start up while locked: neither the diary nor the Hermes key can be read then.
        if on, !UIApplication.shared.isProtectedDataAvailable { return }
        let center = UNUserNotificationCenter.current()
        if on, await center.notificationSettings().authorizationStatus == .notDetermined {
            do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
            catch { Meals.shared.problem = error.localizedDescription }
        }
        let status = await center.notificationSettings().authorizationStatus
        let delivered = await center.deliveredNotifications().map(\.request.identifier)
        // Nothing below waits, so of two refreshes the later one wins whole.
        denied = on && status == .denied
        guard on else {
            center.removeAllPendingNotificationRequests()
            center.removeAllDeliveredNotifications()
            return
        }
        guard let snapshot = Meals.shared.store?.snapshot else { return }
        let now = Date()
        let reminders = snapshot.reminders(now: now, notNow: Self.ids(UserDefaults.standard.string(forKey: Self.notNowKey) ?? ""))
        center.removeAllPendingNotificationRequests()
        center.removeDeliveredNotifications(withIdentifiers: delivered.filter { id in !reminders.contains { $0.id == id } })
        for reminder in reminders where reminder.fire > now {
            let content = UNMutableNotificationContent()
            content.title = reminder.title(at: reminder.fire)
            // iOS reads "%" in a notification's text as the start of a format, and an agent may write one.
            content.body = reminder.body.replacingOccurrences(of: "%", with: "%%")
            content.sound = .default
            content.categoryIdentifier = Self.category
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            center.add(UNNotificationRequest(identifier: reminder.id, content: content, trigger: trigger)) { error in
                if let error { Logger().error("Reminder not scheduled: \(error)") }
            }
        }
    }

    /// iOS decides when, if at all, this runs.
    func askForBackgroundRefresh() async {
        guard on else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 3600)
        do { try await BGTaskScheduler.shared.submitTaskRequest(request) }
        catch { Logger().error("No background refresh: \(error)") }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        switch response.actionIdentifier {
        case Self.grab: GrabRequest.shared.pending = true
        case Self.later: await notNow(response.notification.request.identifier)
        default: break
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}

private struct ReminderSchedule: ViewModifier {
    let meals: Meals
    @AppStorage(Reminders.switchKey) private var on = false
    @Environment(\.scenePhase) private var phase

    private struct Cause: Equatable {
        var diary: Snapshot?
        var on: Bool
        var phase: ScenePhase
    }

    func body(content: Content) -> some View {
        content.task(id: Cause(diary: meals.store?.snapshot, on: on, phase: phase)) {
            await Reminders.shared.refresh()
            if phase == .background { await Reminders.shared.askForBackgroundRefresh() }
        }
    }
}

extension View {
    func remindsBeforeMeals(_ meals: Meals) -> some View { modifier(ReminderSchedule(meals: meals)) }
}

/// The reminder that is due, on Home above the field.
struct ReminderCard<Other: View>: View {
    let meals: Meals
    let accent: Color
    /// Shown while no reminder is, so that one card shows at a time.
    @ViewBuilder var other: () -> Other
    @AppStorage(Reminders.switchKey) private var on = false
    @AppStorage(Reminders.notNowKey) private var notNow = ""
    @Environment(\.openURL) private var openURL

    var body: some View {
        // The clock alone makes a reminder due, so the card looks again each minute.
        TimelineView(.everyMinute) { context in
            if on, let due = meals.store?.snapshot.reminders(now: context.date, notNow: Reminders.ids(notNow))
                .first(where: { $0.fire <= context.date }) {
                card {
                    Text(due.title(at: context.date)).font(.headline)
                    Text(due.body)
                    HStack {
                        Button { GrabRequest.shared.pending = true } label: {
                            Text("Grab").fontWeight(.semibold).foregroundStyle(.black)
                                .padding(.horizontal, 24).frame(minHeight: 44)
                                .background(accent, in: Capsule())
                        }.buttonStyle(.plain)
                        Button("Not now") { Task { await Reminders.shared.notNow(due.id) } }
                            .padding(.horizontal).frame(minHeight: 44)
                    }
                }
            } else if on && Reminders.shared.denied && meals.store?.snapshot.agentCard == nil {
                // The notice stays for as long as iOS refuses, so it waits for the cards.
                card {
                    Text("Reminders cannot be sent: notifications are off for healthr in iOS Settings.")
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }.frame(minHeight: 44)
                }
            } else {
                other()
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24))
            .padding(.horizontal, 10).padding(.top, 8)
    }
}
