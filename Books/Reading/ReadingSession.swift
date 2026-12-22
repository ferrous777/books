import Foundation

/// Measures one stretch of reading in the reader, from the pages the reader turns.
///
/// It has no timer: time is counted between events, when the page is turned, when the
/// reader leaves and when the app goes to the background. A page left open for longer
/// than a page takes to read is taken for a reader who walked away, and only the limit
/// is counted. It is a value with no clock of its own, so every event is given its time.
struct ReadingSession: Equatable {
    /// What one event adds to the reading figures. The seconds are the ones just before
    /// the event, which is how the store knows which day, or days, they fall on.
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

    /// When the reader last began looking at the page on screen. `nil` while paused.
    private(set) var lookingSince: Date?
    /// The spread on screen, by its index in the book as it is laid out now.
    private(set) var spread: Int?
    /// Seconds spent on the spread on screen before the reader last looked away from it:
    /// a page read in two sittings is timed over both.
    private(set) var earlierOnPage: Double = 0
    /// False once the time on this page can say nothing of the reader's speed: it was read
    /// aloud for a while, or left open past the idle limit.
    private(set) var pageIsTimed = true

    var isRunning: Bool { lookingSince != nil }

    /// The reader is looking at the pages: the reader opened, or came back to it.
    /// - Parameters:
    ///   - spread: The spread on screen. Coming back to the spread that was showing carries
    ///     on timing its page; any other starts a new page.
    ///   - isReadAloud: True while the book is being read aloud, whose pace is not the reader's.
    mutating func begin(at date: Date, spread: Int? = nil, isReadAloud: Bool = false) {
        guard lookingSince == nil else { return }
        lookingSince = date
        if spread != self.spread {
            startPage(spread)
        }
        if isReadAloud { pageIsTimed = false }
    }

    /// The reader stopped looking: the reader closed, another screen covered it, or the app
    /// left the foreground. The time since they last began is counted, and kept towards
    /// the page's own time in case they come back to it.
    mutating func pause(at date: Date) -> Sample {
        Sample(seconds: endLook(at: date))
    }

    /// Reading aloud started on the page on screen, so its time says nothing of the
    /// reader's speed, even if the voice is stopped before the page is turned.
    mutating func readAloudStarted() {
        pageIsTimed = false
    }

    /// The reader turned to the spread that follows, by hand or carried there by reading
    /// aloud: the pages that were showing have been read.
    /// - Parameters:
    ///   - spread: The spread now on screen.
    ///   - pagesRead: How many pages the spread before held.
    ///   - units: The words on those pages, or characters in Japanese.
    ///   - isLastSpread: True when the spread now on screen is the book's last.
    ///   - isReadAloud: True while the book is being read aloud.
    /// - Returns: What to add to the figures, and whether the book's last pages were
    ///   reached by reading up to them.
    mutating func turnedPage(
        to spread: Int, pagesRead: Int, units: Int, isLastSpread: Bool, isReadAloud: Bool, at date: Date
    ) -> (sample: Sample, finishedBook: Bool) {
        guard isRunning else {
            startPage(spread)
            return (Sample(), false)
        }
        var sample = Sample(seconds: endLook(at: date))
        let onPage = earlierOnPage
        let wasTimed = pageIsTimed && !isReadAloud
        lookingSince = date
        startPage(spread)
        if isReadAloud { pageIsTimed = false }
        guard pagesRead > 0, onPage >= Self.minimumPageTime else { return (sample, false) }
        sample.pages = pagesRead
        if wasTimed, units > 0 {
            sample.timedUnits = units
            sample.timedSeconds = onPage
        }
        return (sample, isLastSpread)
    }

    /// The pages on screen changed some other way: the reader went back, jumped to a
    /// bookmark or a word, or the pages were laid out again. The time counts; no page was read.
    mutating func moved(to spread: Int?, isReadAloud: Bool = false, at date: Date) -> Sample {
        guard isRunning else {
            startPage(spread)
            return Sample()
        }
        let sample = Sample(seconds: endLook(at: date))
        lookingSince = date
        startPage(spread)
        if isReadAloud { pageIsTimed = false }
        return sample
    }

    private mutating func startPage(_ spread: Int?) {
        self.spread = spread
        earlierOnPage = 0
        pageIsTimed = true
    }

    /// Ends the look that began at `lookingSince`, adds it to the page's time and returns
    /// the seconds to count. A look past the idle limit counts the limit, and leaves the
    /// page untimed.
    private mutating func endLook(at date: Date) -> Double {
        guard let since = lookingSince else { return 0 }
        lookingSince = nil
        let elapsed = max(date.timeIntervalSince(since), 0)
        if elapsed > Self.idleLimit { pageIsTimed = false }
        let counted = min(elapsed, Self.idleLimit)
        earlierOnPage += counted
        return counted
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
