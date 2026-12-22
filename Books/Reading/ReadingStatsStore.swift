import Foundation
import Observation

/// The reader's reading statistics: time read and pages turned each day, books finished,
/// and reading speed. Kept on the device. A copy of the figures goes to the defaults the
/// Home Screen widget reads.
@MainActor
@Observable
final class ReadingStatsStore {
    /// One day's reading.
    struct Day: Codable, Equatable {
        var seconds: Double = 0
        var pages: Int = 0
        /// Words read at the reader's own pace, and the seconds they took.
        var words: Int = 0
        var wordSeconds: Double = 0
        /// The same for Japanese, which is counted in characters.
        var characters: Int = 0
        var characterSeconds: Double = 0
    }

    /// Each day's reading, by the day's name (`yyyy-MM-dd` in the reader's calendar).
    private(set) var days: [String: Day] = [:]
    /// When each book was finished, by its id. A book counts once however often it is reread.
    private(set) var finished: [String: Date] = [:]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let shared: UserDefaults?
    @ObservationIgnored private let calendar: Calendar
    /// Told when the figures the widget shows have been saved, so it can be redrawn.
    @ObservationIgnored private let onSnapshot: @MainActor () -> Void

    private static let daysKey = "reading.days"
    private static let finishedKey = "reading.finished"
    /// Speed is not shown until this much reading has been timed.
    static let minimumTimedSeconds: Double = 60

    /// - Parameters:
    ///   - shared: The defaults shared with the widget. `nil` keeps the figures to the app.
    init(
        defaults: UserDefaults = .standard, shared: UserDefaults? = nil, calendar: Calendar = .current,
        onSnapshot: @escaping @MainActor () -> Void = {}
    ) {
        self.defaults = defaults
        self.shared = shared
        self.calendar = calendar
        self.onSnapshot = onSnapshot
        if let data = defaults.data(forKey: Self.daysKey),
           let saved = try? JSONDecoder().decode([String: Day].self, from: data) {
            days = saved
        }
        if let data = defaults.data(forKey: Self.finishedKey),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            finished = saved
        }
    }

    // MARK: - Recording

    /// Adds a stretch of reading that ended at a time. Its seconds are the ones just before
    /// then, and go to the day each fell on, so reading across midnight counts for both
    /// days. Its pages, and what speed is worked out from, go to the day it ended on.
    func record(_ sample: ReadingSession.Sample, isJapanese: Bool = false, at date: Date = .now) {
        guard !sample.isEmpty else { return }
        var end = date
        var remaining = max(sample.seconds, 0)
        while remaining > 0.0005 {
            // The start of the day `end` is in, or of the day before when `end` is midnight itself.
            let dayStart = calendar.startOfDay(for: end.addingTimeInterval(-0.001))
            let part = min(remaining, max(end.timeIntervalSince(dayStart), 0.001))
            days[ReadingSnapshot.name(of: dayStart, calendar: calendar), default: Day()].seconds += part
            remaining -= part
            end = dayStart
        }
        let name = ReadingSnapshot.name(of: date, calendar: calendar)
        var day = days[name] ?? Day()
        day.pages += sample.pages
        if isJapanese {
            day.characters += sample.timedUnits
            day.characterSeconds += sample.timedSeconds
        } else {
            day.words += sample.timedUnits
            day.wordSeconds += sample.timedSeconds
        }
        if day != Day() { days[name] = day }
        save()
    }

    /// Notes that a book was read to its last page. Only the first time counts.
    func markFinished(_ bookID: String, at date: Date = .now) {
        guard finished[bookID] == nil else { return }
        finished[bookID] = date
        save()
    }

    // MARK: - Figures

    func day(_ date: Date = .now) -> Day {
        days[ReadingSnapshot.name(of: date, calendar: calendar)] ?? Day()
    }

    /// The seven days ending on a day, oldest first, each with its date.
    func week(endingOn date: Date = .now) -> [(date: Date, day: Day)] {
        (0..<7).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: date)).map { ($0, day($0)) }
        }
    }

    var totalSeconds: Double { days.values.reduce(0) { $0 + $1.seconds } }
    var totalPages: Int { days.values.reduce(0) { $0 + $1.pages } }
    var booksFinished: Int { finished.count }
    var hasAny: Bool { !days.isEmpty || !finished.isEmpty }

    /// Words a minute over all reading timed at the reader's own pace. `nil` until a
    /// minute of it has been timed.
    var wordsPerMinute: Int? {
        Self.speed(units: days.values.reduce(0) { $0 + $1.words }, seconds: days.values.reduce(0) { $0 + $1.wordSeconds })
    }

    /// Characters a minute, for Japanese.
    var charactersPerMinute: Int? {
        Self.speed(units: days.values.reduce(0) { $0 + $1.characters }, seconds: days.values.reduce(0) { $0 + $1.characterSeconds })
    }

    static func speed(units: Int, seconds: Double) -> Int? {
        guard seconds >= minimumTimedSeconds, units > 0 else { return nil }
        return Int((Double(units) / seconds * 60).rounded())
    }

    /// How many days running had some reading, counting back from a day. A day not yet
    /// read on does not break a run that reached the day before.
    func streak(today: Date = .now) -> Int {
        var day = calendar.startOfDay(for: today)
        if self.day(day).seconds <= 0, let yesterday = calendar.date(byAdding: .day, value: -1, to: day) {
            day = yesterday
        }
        var count = 0
        while self.day(day).seconds > 0, let previous = calendar.date(byAdding: .day, value: -1, to: day) {
            count += 1
            day = previous
        }
        return count
    }

    /// The figures the widget shows: the latest week of days that had reading, and the totals.
    var snapshot: ReadingSnapshot {
        let recent = days.sorted { $0.key < $1.key }.suffix(7)
        return ReadingSnapshot(
            days: recent.map { ReadingSnapshot.Day(day: $0.key, seconds: $0.value.seconds, pages: $0.value.pages) },
            booksFinished: booksFinished, wordsPerMinute: wordsPerMinute, charactersPerMinute: charactersPerMinute)
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(days), forKey: Self.daysKey)
        defaults.set(try? JSONEncoder().encode(finished), forKey: Self.finishedKey)
        guard let shared, let data = snapshot.encoded(), shared.data(forKey: ReadingSnapshot.defaultsKey) != data else { return }
        shared.set(data, forKey: ReadingSnapshot.defaultsKey)
        widgetIsStale = true
    }

    /// True when the widget's figures have changed since it was last told to redraw.
    @ObservationIgnored private var widgetIsStale = false

    /// Has the widget redrawn if its figures have changed. Called when a stretch of reading
    /// ends, not at every page, so the widget is not redrawn dozens of times an hour.
    func refreshWidget() {
        guard widgetIsStale else { return }
        widgetIsStale = false
        onSnapshot()
    }
}
