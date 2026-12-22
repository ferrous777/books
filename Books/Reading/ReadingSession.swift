import Foundation

/// Measures one stretch of reading in the reader, from the pages the reader turns.
///
/// It has no timer: time is counted between events, when the page is turned, when the
/// reader leaves and when the app goes to the background. A page left open for longer
/// than a page takes to read is taken for a reader who walked away, and only the limit
/// is counted. It is a value with no clock of its own, so every event is given its time.
struct ReadingSession: Equatable {
    /// What one event adds to the day's figures.
    struct Sample: Equatable {
        /// Seconds spent reading.
        var seconds: Double = 0
        /// Pages read to the end and turned.
        var pages: Int = 0
        /// Words (in Japanese, characters) on those pages when they were read by eye at
        /// the reader's own pace, and the seconds they took: what speed is worked out from.
        var timedUnits: Int = 0
        var timedSeconds: Double = 0

        var isEmpty: Bool { self == Sample() }
    }

    /// The longest one page is taken to hold a reader. Past it they are taken to have left.
    static let idleLimit: TimeInterval = 5 * 60
    /// A page turned sooner than this was flicked past, not read.
    static let minimumPageTime: TimeInterval = 3

    /// When the page on screen was shown, while the reader is reading. `nil` while paused.
    private(set) var pageShownAt: Date?
    /// The text on screen when it was last looked at, as a range in the book.
    private(set) var screen: Range<Int>?

    var isRunning: Bool { pageShownAt != nil }

    /// The reader is looking at a page: the reader opened, or came back to it.
    mutating func begin(at date: Date, showing screen: Range<Int>? = nil) {
        if pageShownAt == nil { pageShownAt = date }
        self.screen = screen
    }

    /// The pages on screen changed, to another stretch of the book. Moving on to the pages
    /// that follow the ones that were showing means those were read; going back, jumping
    /// elsewhere and a change of page size mean nothing was.
    /// - Parameters:
    ///   - pagesPerSpread: How many pages show at once.
    ///   - isTimed: False when the pace is not the reader's own, as when reading aloud.
    /// - Returns: What to add to the day's figures, and whether the book's last page was
    ///   reached by reading up to it.
    mutating func showed(
        _ new: Range<Int>?, in text: String, pagesPerSpread: Int, isJapanese: Bool, isTimed: Bool, at date: Date
    ) -> (sample: Sample, finishedBook: Bool) {
        let previous = screen
        screen = new
        guard isRunning else { return (Sample(), false) }
        var pages = 0
        var units = 0
        if let previous, let new, new.lowerBound == previous.upperBound, !previous.isEmpty {
            pages = max(pagesPerSpread, 1)
            units = Self.units(in: text, range: previous, isJapanese: isJapanese)
        }
        let sample = turned(pagesRead: pages, units: units, isTimed: isTimed, at: date)
        let atEnd = new.map { $0.upperBound >= text.utf16.count } ?? false
        return (sample, sample.pages > 0 && atEnd)
    }

    /// The reader stopped looking: the reader closed, another screen covered it, or the app
    /// left the foreground. The time on the page so far is counted.
    mutating func pause(at date: Date) -> Sample {
        guard let shown = pageShownAt else { return Sample() }
        pageShownAt = nil
        return Sample(seconds: Self.counted(from: shown, to: date))
    }

    /// The pages on screen changed.
    /// - Parameters:
    ///   - pagesRead: How many pages were read to the end and turned: the pages of the
    ///     spread before, when the reader moved on to the one that follows it. Zero for
    ///     going back, jumping elsewhere, or a change of layout.
    ///   - units: The words on those pages, or characters in Japanese.
    ///   - isTimed: False when the pace was not the reader's own, as when the page was
    ///     turned by reading aloud. The time and pages count; the speed does not.
    mutating func turned(pagesRead: Int, units: Int, isTimed: Bool, at date: Date) -> Sample {
        guard let shown = pageShownAt else { return Sample() }
        pageShownAt = date
        let elapsed = date.timeIntervalSince(shown)
        var sample = Sample(seconds: Self.counted(from: shown, to: date))
        guard pagesRead > 0, elapsed >= Self.minimumPageTime else { return sample }
        sample.pages = pagesRead
        // A page the reader may have walked away from says nothing of their speed.
        if isTimed, elapsed <= Self.idleLimit, units > 0 {
            sample.timedUnits = units
            sample.timedSeconds = elapsed
        }
        return sample
    }

    private static func counted(from start: Date, to end: Date) -> Double {
        min(max(end.timeIntervalSince(start), 0), idleLimit)
    }

    /// The words in a stretch of a book, or in Japanese its characters, leaving out spaces
    /// and punctuation: what reading speed is counted in.
    static func units(in text: String, range: Range<Int>, isJapanese: Bool) -> Int {
        let string = text as NSString
        guard range.lowerBound >= 0, range.upperBound <= string.length, !range.isEmpty else { return 0 }
        let part = string.substring(with: NSRange(location: range.lowerBound, length: range.count))
        if isJapanese {
            return part.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
        }
        return part.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }.count
    }
}
