import UIKit
import WidgetKit

/// Keeps the widgets' copy of what Home draws, and redraws them when it changes.
@MainActor
enum WidgetFeed {
    static func figures() -> Figures {
        let meals = Meals.shared, health = Health.shared
        return Figures(health: health.days, reads: health.reads, snapshot: meals.store?.snapshot ?? Snapshot(),
                       complete: health.readAll, real: !meals.demo, countsFrom: meals.demo ? nil : health.countsFrom,
                       photos: meals.recentPhotos)
    }

    static func publish() {
        // Locked, the diary cannot be read, and the widgets keep what they last had.
        guard let file = WidgetData.file, UIApplication.shared.isProtectedDataAvailable, Meals.shared.store != nil else { return }
        let previous = WidgetData.load()
        let next = WidgetData(figures(), previous: previous)
        guard next != previous else { return }
        do {
            // Readable while locked, once the device was unlocked after starting.
            try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // It holds meal photos, which stay out of iCloud backup.
            var url = file
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            Meals.shared.problem = "The widgets could not be updated: \(error.localizedDescription)"
        }
    }

    /// The blocks that widgets on this device show.
    static func placed() async -> Set<UUID> {
        let fallback = WidgetData.load()?.first?.id
        return await withCheckedContinuation { done in
            WidgetCenter.shared.getCurrentConfigurations { result in
                let widgets = (try? result.get()) ?? []
                done.resume(returning: Set(widgets.compactMap {
                    $0.widgetConfigurationIntent(of: BlockWidgetIntent.self)?.block?.id ?? fallback
                }))
            }
        }
    }
}
