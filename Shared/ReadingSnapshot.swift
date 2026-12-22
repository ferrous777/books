import Foundation

/// What the Home Screen widget shows: the last week of reading, day by day, and the
/// totals. The app writes it to the defaults it shares with the widget whenever the
/// figures change, and the widget only reads it. It carries figures, never titles or text.
struct ReadingSnapshot: Codable, Equatable, Sendable {
    /// One day's reading.
    struct Day: Codable, Equatable, Sendable {
        /// The day in the reader's own calendar, as `yyyy-MM-dd`.
        var day: String
        var seconds: Double
        var pages: Int
    }

    /// The most recent days that had any reading, oldest first. At most a week of them.
    var days: [Day] = []
    var booksFinished = 0
    /// Words a minute, over all the reading that was timed. `nil` until there is enough.
    var wordsPerMinute: Int?
    /// Characters a minute, for reading in Japanese, which is counted so.
    var charactersPerMinute: Int?

    /// The reader's speed in words, in characters, or both, each with its unit. Empty until
    /// there is enough reading to tell.
    var speeds: [String] {
        [wordsPerMinute.map { "\($0) words a minute" }, charactersPerMinute.map { "\($0) characters a minute" }].compactMap { $0 }
    }

    /// The app group the app and its widget share.
    static let appGroup = "group.com.psion.books"
    static let defaultsKey = "reading.snapshot"
    static let widgetKind = "ReadingStatistics"

    /// How a date is named in `Day.day`.
    static func name(of date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The reading done on a day; nothing if there was none.
    func day(_ date: Date, calendar: Calendar = .current) -> Day {
        let name = Self.name(of: date, calendar: calendar)
        return days.first { $0.day == name } ?? Day(day: name, seconds: 0, pages: 0)
    }

    /// Seconds read in the seven days ending on a day.
    func secondsInWeek(endingOn date: Date, calendar: Calendar = .current) -> Double {
        (0..<7).reduce(0) { total, back in
            guard let day = calendar.date(byAdding: .day, value: -back, to: date) else { return total }
            return total + self.day(day, calendar: calendar).seconds
        }
    }

    /// A length of time for the reader: "0 min", "45 min", "1 h 05 min".
    static func duration(_ seconds: Double) -> String {
        let minutes = Int((max(seconds, 0) / 60).rounded())
        guard minutes >= 60 else { return "\(minutes) min" }
        return "\(minutes / 60) h \(String(format: "%02d", minutes % 60)) min"
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// The snapshot the app last saved, or an empty one before it has saved any.
    static func saved(in defaults: UserDefaults?) -> ReadingSnapshot {
        guard let data = defaults?.data(forKey: defaultsKey),
              let snapshot = try? JSONDecoder().decode(ReadingSnapshot.self, from: data) else { return ReadingSnapshot() }
        return snapshot
    }
}
