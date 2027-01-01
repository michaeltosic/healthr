import AppIntents
import SwiftUI
import WidgetKit

@main
struct HealthrWidgets: WidgetBundle {
    var body: some Widget { BlockWidget() }
}

struct BlockWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "block", intent: BlockWidgetIntent.self, provider: Provider()) { entry in
            BlockWidgetView(entry: entry).containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Block")
        .description("Any block of your Home.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct BlockEntry: TimelineEntry {
    var date: Date
    /// Nil until the app has written something.
    var data: WidgetData?
    var picked: UUID?
}

struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> BlockEntry { BlockEntry(date: Date()) }

    func snapshot(for configuration: BlockWidgetIntent, in context: Context) async -> BlockEntry {
        BlockEntry(date: Date(), data: WidgetData.load(), picked: configuration.block?.id)
    }

    /// The app reloads after each change. The entry at midnight starts the new day without it.
    func timeline(for configuration: BlockWidgetIntent, in context: Context) async -> Timeline<BlockEntry> {
        let entry = await snapshot(for: configuration, in: context)
        guard let midnight = Calendar.current.nextDate(after: entry.date, matching: DateComponents(hour: 0, minute: 0),
                                                        matchingPolicy: .nextTime) else {
            return Timeline(entries: [entry], policy: .never)
        }
        var next = entry
        next.date = midnight
        return Timeline(entries: [entry, next], policy: .atEnd)
    }
}

struct BlockWidgetView: View {
    let entry: BlockEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let data = entry.data {
            if let block = entry.picked.map({ id in data.snapshot.snapshot.home.first { $0.id == id } }) ?? data.first {
                drawn(block, data.figures(now: entry.date))
            } else {
                Text("This block was removed from Home.").font(.caption)
                    .widgetURL(URL(string: "healthr://home"))
            }
        } else {
            Text("Open healthr once to fill this widget.").font(.caption)
        }
    }

    private func drawn(_ block: Block, _ figures: Figures) -> some View {
        var shown = block
        // The widget's own size decides the layout.
        shown.size = family == .systemSmall ? 1 : 2
        return WidgetBlockView(block: shown, figures: figures)
            .widgetURL(URL(string: "healthr://block/\(block.id.uuidString)"))
    }
}
