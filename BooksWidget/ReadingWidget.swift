import SwiftUI
import WidgetKit

/// The Home Screen widget: today's reading, the week's, and the books finished. It reads
/// the figures the app last saved to the defaults they share, and nothing else.
@main
struct ReadingWidgetBundle: WidgetBundle {
    var body: some Widget {
        ReadingWidget()
    }
}

struct ReadingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: ReadingSnapshot.widgetKind, provider: ReadingProvider()) { entry in
            ReadingWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Reading")
        .description("Time read today and this week, pages, and books finished.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ReadingEntry: TimelineEntry {
    let date: Date
    let snapshot: ReadingSnapshot
}

struct ReadingProvider: TimelineProvider {
    private var saved: ReadingSnapshot {
        ReadingSnapshot.saved(in: UserDefaults(suiteName: ReadingSnapshot.appGroup))
    }

    func placeholder(in context: Context) -> ReadingEntry {
        ReadingEntry(date: .now, snapshot: ReadingSnapshot())
    }

    func getSnapshot(in context: Context, completion: @escaping (ReadingEntry) -> Void) {
        completion(ReadingEntry(date: .now, snapshot: saved))
    }

    /// One entry now, and another at midnight, when "today" starts again from nothing.
    /// The app asks for a fresh timeline whenever a stretch of reading ends.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ReadingEntry>) -> Void) {
        let now = Date.now
        let snapshot = saved
        var entries = [ReadingEntry(date: now, snapshot: snapshot)]
        if let midnight = Calendar.current.nextDate(
            after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime) {
            entries.append(ReadingEntry(date: midnight, snapshot: snapshot))
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct ReadingWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: ReadingEntry

    var body: some View {
        let today = entry.snapshot.day(entry.date)
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Today", systemImage: "book")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(ReadingSnapshot.duration(today.seconds))
                    .font(.title2.weight(.semibold))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text(today.pages == 1 ? "1 page" : "\(today.pages) pages")
                    .font(.caption)
                Spacer(minLength: 0)
                Text("\(ReadingSnapshot.duration(entry.snapshot.secondsInWeek(endingOn: entry.date))) this week")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if family == .systemMedium {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Finished", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(entry.snapshot.booksFinished == 1 ? "1 book" : "\(entry.snapshot.booksFinished) books")
                        .font(.title2.weight(.semibold))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    ForEach(entry.snapshot.speeds, id: \.self) { speed in
                        Text(speed)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
