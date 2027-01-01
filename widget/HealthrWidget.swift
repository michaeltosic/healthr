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

private extension Block {
    func showing(_ count: Int) -> Block {
        var block = self
        block.parts = Array(parts.prefix(count))
        return block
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
        var shown = block.asWidget
        // The widget's own size decides the layout.
        shown.size = family == .systemSmall ? 1 : 2
        let footer = figures.demo || block.grab == true
        return VStack(alignment: .leading, spacing: 4) {
            // As many parts as the widget's size holds, from the first.
            ViewThatFits(in: .vertical) {
                ForEach(Array(stride(from: max(shown.parts.count, 1), through: 1, by: -1)), id: \.self) { count in
                    BlockView(block: shown.showing(count), figures: figures, compact: true)
                }
            }
            if footer {
                HStack {
                    if figures.demo { Text("Demo").font(.caption2).foregroundStyle(.secondary) }
                    Spacer()
                    if block.grab == true {
                        Button(intent: GrabIntent()) { Text("Grab").font(.caption.weight(.semibold)).foregroundStyle(.black).fixedSize() }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                            .tint(Color(red: 1, green: 0.66, blue: 0.25))
                    }
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .widgetURL(URL(string: "healthr://block/\(block.id.uuidString)"))
    }
}
