import Foundation
import Observation

/// The five exercises, each built on one standard speed-reading technique.
enum Exercise: String, Codable, CaseIterable, Identifiable, Sendable {
    case pacer
    case chunking
    case noRegression
    case peripheral
    case timedDrill

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pacer: "Follow the pacer"
        case .chunking: "Read in groups"
        case .noRegression: "No going back"
        case .peripheral: "Widen your span"
        case .timedDrill: "Timed reading"
        }
    }

    var summary: String {
        switch self {
        case .pacer: "A guide moves through the text at a set speed. Keep your eyes on it."
        case .chunking: "The guide moves three or four words at a time, to take in more at each stop."
        case .noRegression: "Words disappear once the guide has passed, so there is no rereading."
        case .peripheral: "Two words flash either side of a dot. Catch both without moving your eyes."
        case .timedDrill: "Read at your own pace, then answer questions on what you read."
        }
    }

    var symbol: String {
        switch self {
        case .pacer: "arrow.right.to.line"
        case .chunking: "rectangle.split.3x1"
        case .noRegression: "eye.slash"
        case .peripheral: "arrow.left.and.right"
        case .timedDrill: "stopwatch"
        }
    }
}

/// One finished exercise.
struct TrainingRecord: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    let date: Date
    let exercise: Exercise
    /// Reading speed, for every exercise but the span drill.
    var wordsPerMinute: Int?
    /// Share of answers right, from 0 to 1, for the timed reading and the span drill.
    var score: Double?
    /// The widest gap caught, in characters either side of centre, for the span drill.
    var span: Int?
}

/// The history of finished exercises, and the figures drawn from it.
@MainActor
@Observable
final class TrainingStore {
    private(set) var records: [TrainingRecord] = []

    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "training.records"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([TrainingRecord].self, from: data) {
            records = saved
        }
    }

    func add(_ record: TrainingRecord) {
        records.append(record)
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.key)
    }

    func records(for exercise: Exercise) -> [TrainingRecord] {
        records.filter { $0.exercise == exercise }
    }

    /// Timed readings measure real speed; the guided exercises only practise a set one.
    var timedReadings: [TrainingRecord] {
        records(for: .timedDrill).filter { $0.wordsPerMinute != nil }
    }

    /// Reading speed from the most recent timed reading.
    var currentSpeed: Int? {
        timedReadings.last?.wordsPerMinute
    }

    var bestSpeed: Int? {
        timedReadings.compactMap(\.wordsPerMinute).max()
    }

    /// Speed that counts only what was understood: words a minute times the share of
    /// questions answered correctly, averaged over the last five timed readings.
    var effectiveSpeed: Int? {
        let recent = timedReadings.suffix(5)
        guard !recent.isEmpty else { return nil }
        let total = recent.reduce(0.0) { $0 + Double($1.wordsPerMinute ?? 0) * ($1.score ?? 1) }
        return Int((total / Double(recent.count)).rounded())
    }

    /// The speed to suggest for a guided exercise: a little above the reader's measured
    /// speed, so the guide pulls them along. 250 until there is a timed reading.
    var suggestedSpeed: Int {
        guard let currentSpeed else { return 250 }
        let stretched = Int((Double(currentSpeed) * 1.15 / 25).rounded()) * 25
        return min(max(stretched, FocusModel.speeds.lowerBound), FocusModel.speeds.upperBound)
    }

    var bestSpan: Int? {
        records(for: .peripheral).compactMap(\.span).max()
    }

    /// How many different days had at least one exercise, counting back from today without a gap.
    func streak(today: Date = .now, calendar: Calendar = .current) -> Int {
        let days = Set(records.map { calendar.startOfDay(for: $0.date) })
        var day = calendar.startOfDay(for: today)
        // Today not done yet does not break a streak that ran through yesterday.
        if !days.contains(day), let yesterday = calendar.date(byAdding: .day, value: -1, to: day) {
            day = yesterday
        }
        var count = 0
        while days.contains(day), let previous = calendar.date(byAdding: .day, value: -1, to: day) {
            count += 1
            day = previous
        }
        return count
    }
}
