import Foundation
import Testing
@testable import Books

private func at(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: 1_800_000_000 + seconds)
}

struct ReadingSessionTests {
    static let text = (1...30).map { "Paragraph \($0) has exactly eight words in it." }.joined(separator: "\n\n")

    @Test func timeIsCountedBetweenEventsAndOnlyWhileReading() {
        var session = ReadingSession()
        #expect(session.pause(at: at(10)).isEmpty, "nothing was being read")
        #expect(session.turned(pagesRead: 1, units: 200, isTimed: true, at: at(10)).isEmpty)

        session.begin(at: at(0))
        #expect(session.isRunning)
        session.begin(at: at(20))
        #expect(session.pause(at: at(45)) == ReadingSession.Sample(seconds: 45), "beginning twice does not start again")
        #expect(!session.isRunning)
        #expect(session.pause(at: at(90)).isEmpty, "paused time is not counted")
        session.begin(at: at(100))
        #expect(session.pause(at: at(130)).seconds == 30)
    }

    @Test func aPageReadAtTheReadersPaceCountsTowardsSpeed() {
        var session = ReadingSession()
        session.begin(at: at(0))
        let sample = session.turned(pagesRead: 1, units: 250, isTimed: true, at: at(60))
        #expect(sample == ReadingSession.Sample(seconds: 60, pages: 1, timedUnits: 250, timedSeconds: 60))
        // The next page is timed from this turn.
        #expect(session.turned(pagesRead: 2, units: 500, isTimed: true, at: at(150)).timedSeconds == 90)
    }

    @Test func aPageFlickedPastIsNotAPageRead() {
        var session = ReadingSession()
        session.begin(at: at(0))
        let sample = session.turned(pagesRead: 1, units: 250, isTimed: true, at: at(1))
        #expect(sample == ReadingSession.Sample(seconds: 1))
    }

    @Test func aPageLeftOpenCountsOnlyUpToTheLimitAndNotTowardsSpeed() {
        var session = ReadingSession()
        session.begin(at: at(0))
        let sample = session.turned(pagesRead: 1, units: 250, isTimed: true, at: at(3_600))
        #expect(sample == ReadingSession.Sample(seconds: ReadingSession.idleLimit, pages: 1))
        session.begin(at: at(4_000))
        #expect(session.pause(at: at(40_000)).seconds == ReadingSession.idleLimit)
    }

    @Test func readingAloudCountsTimeAndPagesButNotSpeed() {
        var session = ReadingSession()
        session.begin(at: at(0))
        let sample = session.turned(pagesRead: 1, units: 250, isTimed: false, at: at(80))
        #expect(sample == ReadingSession.Sample(seconds: 80, pages: 1))
    }

    @Test func goingBackOrJumpingCountsTimeOnly() {
        var session = ReadingSession()
        session.begin(at: at(0))
        #expect(session.turned(pagesRead: 0, units: 0, isTimed: true, at: at(30)) == ReadingSession.Sample(seconds: 30))
    }

    @Test func wordsAndJapaneseCharactersAreCounted() {
        let text = "It was — truly! — the best of times.\n\n* * *"
        #expect(ReadingSession.units(in: text, range: 0..<text.utf16.count, isJapanese: false) == 7)
        #expect(ReadingSession.units(in: text, range: 0..<6, isJapanese: false) == 2)
        let japanese = "吾輩は猫である。名前は、まだ無い。"
        #expect(ReadingSession.units(in: japanese, range: 0..<japanese.utf16.count, isJapanese: true) == 14)
        #expect(ReadingSession.units(in: text, range: 0..<0, isJapanese: false) == 0)
        #expect(ReadingSession.units(in: text, range: 0..<9_999, isJapanese: false) == 0, "a range past the text counts nothing")
    }

    @Test func movingOnToTheNextPagesMeansTheLastWereRead() {
        let length = Self.text.utf16.count
        var session = ReadingSession()
        session.begin(at: at(0), showing: 0..<400)
        let words = ReadingSession.units(in: Self.text, range: 0..<400, isJapanese: false)
        #expect(words > 50)

        var result = session.showed(400..<800, in: Self.text, pagesPerSpread: 1, isJapanese: false, isTimed: true, at: at(40))
        #expect(result.sample == ReadingSession.Sample(seconds: 40, pages: 1, timedUnits: words, timedSeconds: 40))
        #expect(!result.finishedBook)

        // Back a page: time, no page.
        result = session.showed(0..<400, in: Self.text, pagesPerSpread: 1, isJapanese: false, isTimed: true, at: at(50))
        #expect(result.sample == ReadingSession.Sample(seconds: 10))
        // A jump ahead: the pages between were not read.
        result = session.showed(800..<1_200, in: Self.text, pagesPerSpread: 1, isJapanese: false, isTimed: true, at: at(70))
        #expect(result.sample.pages == 0)
        // A change of page size shows the same place in other pages.
        result = session.showed(780..<1_000, in: Self.text, pagesPerSpread: 2, isJapanese: false, isTimed: true, at: at(90))
        #expect(result.sample.pages == 0)
        // Two pages at a time.
        result = session.showed(1_000..<length, in: Self.text, pagesPerSpread: 2, isJapanese: false, isTimed: true, at: at(120))
        #expect(result.sample.pages == 2)
        #expect(result.finishedBook, "the last pages were reached by reading up to them")
    }

    @Test func jumpingToTheLastPageDoesNotFinishTheBook() {
        let length = Self.text.utf16.count
        var session = ReadingSession()
        session.begin(at: at(0), showing: 0..<400)
        let result = session.showed((length - 300)..<length, in: Self.text, pagesPerSpread: 1, isJapanese: false, isTimed: true, at: at(60))
        #expect(!result.finishedBook)
        // Nor does a page reached while paused count.
        _ = session.pause(at: at(70))
        #expect(session.showed(nil, in: Self.text, pagesPerSpread: 1, isJapanese: false, isTimed: true, at: at(80)).sample.isEmpty)
    }
}

@MainActor
struct ReadingStatsStoreTests {
    let name = "BooksTests-\(UUID().uuidString)"
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    /// Noon on a day, counted from the first.
    func noon(_ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: 12))!
    }

    func makeDefaults(_ suffix: String = "") -> UserDefaults {
        let defaults = UserDefaults(suiteName: name + suffix)!
        defaults.removePersistentDomain(forName: name + suffix)
        return defaults
    }

    @Test func readingIsAddedToItsDay() {
        let stats = ReadingStatsStore(defaults: makeDefaults(), calendar: calendar)
        #expect(!stats.hasAny)
        stats.record(.init(seconds: 600, pages: 5, timedUnits: 1_500, timedSeconds: 500), at: noon(3))
        stats.record(.init(seconds: 300, pages: 2, timedUnits: 500, timedSeconds: 250), at: noon(3).addingTimeInterval(3_600))
        stats.record(.init(seconds: 120, pages: 1), at: noon(4))
        stats.record(.init(), at: noon(9))

        #expect(stats.hasAny)
        #expect(stats.day(noon(3)) == .init(seconds: 900, pages: 7, words: 2_000, wordSeconds: 750))
        #expect(stats.day(noon(4)).pages == 1)
        #expect(stats.day(noon(9)) == .init(), "nothing read, nothing recorded")
        #expect(stats.days.count == 2)
        #expect(stats.totalSeconds == 1_020)
        #expect(stats.totalPages == 8)
        #expect(stats.wordsPerMinute == 160)
    }

    @Test func aDayEndsAtMidnightInTheReadersCalendar() {
        let stats = ReadingStatsStore(defaults: makeDefaults(), calendar: calendar)
        let lateEvening = calendar.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 23, minute: 59))!
        stats.record(.init(seconds: 60), at: lateEvening)
        stats.record(.init(seconds: 60), at: lateEvening.addingTimeInterval(120))
        #expect(stats.day(noon(3)).seconds == 60)
        #expect(stats.day(noon(4)).seconds == 60)
        #expect(ReadingSnapshot.name(of: lateEvening, calendar: calendar) == "2027-01-03")
    }

    @Test func speedWaitsForAMinuteOfTimedReadingAndKeepsJapaneseApart() {
        let stats = ReadingStatsStore(defaults: makeDefaults(), calendar: calendar)
        stats.record(.init(seconds: 30, pages: 1, timedUnits: 100, timedSeconds: 30), at: noon(1))
        #expect(stats.wordsPerMinute == nil)
        stats.record(.init(seconds: 30, pages: 1, timedUnits: 140, timedSeconds: 30), at: noon(1))
        #expect(stats.wordsPerMinute == 240)

        stats.record(.init(seconds: 120, pages: 2, timedUnits: 900, timedSeconds: 120), isJapanese: true, at: noon(1))
        #expect(stats.wordsPerMinute == 240, "characters are not words")
        #expect(stats.charactersPerMinute == 450)
        #expect(stats.day(noon(1)).pages == 4)
        #expect(ReadingStatsStore.speed(units: 0, seconds: 600) == nil)
    }

    @Test func aBookIsFinishedOnce() {
        let stats = ReadingStatsStore(defaults: makeDefaults(), calendar: calendar)
        stats.markFinished("OL1W", at: noon(2))
        stats.markFinished("OL1W", at: noon(5))
        stats.markFinished("OL2W", at: noon(5))
        #expect(stats.booksFinished == 2)
        #expect(stats.finished["OL1W"] == noon(2))
    }

    @Test func theWeekAndTheStreakCountBackFromToday() {
        let stats = ReadingStatsStore(defaults: makeDefaults(), calendar: calendar)
        for day in [1, 5, 6, 7] {
            stats.record(.init(seconds: Double(day) * 60), at: noon(day))
        }
        let week = stats.week(endingOn: noon(7))
        #expect(week.count == 7)
        #expect(week.map { Int($0.day.seconds / 60) } == [1, 0, 0, 0, 5, 6, 7])
        #expect(week.first?.date == calendar.startOfDay(for: noon(1)))
        #expect(stats.streak(today: noon(7)) == 3)
        #expect(stats.streak(today: noon(8)) == 3, "today not read yet does not break the run")
        #expect(stats.streak(today: noon(9)) == 0)
        #expect(stats.streak(today: noon(1)) == 1)
    }

    @Test func statisticsSurviveARelaunch() {
        let defaults = makeDefaults()
        let stats = ReadingStatsStore(defaults: defaults, calendar: calendar)
        stats.record(.init(seconds: 600, pages: 5, timedUnits: 1_500, timedSeconds: 500), at: noon(3))
        stats.markFinished("OL1W", at: noon(3))
        let relaunched = ReadingStatsStore(defaults: defaults, calendar: calendar)
        #expect(relaunched.days == stats.days)
        #expect(relaunched.finished == stats.finished)
        #expect(relaunched.wordsPerMinute == 180)
    }

    @Test func theWidgetIsGivenFiguresAndToldOnceAStretchOfReadingEnds() {
        let shared = makeDefaults("-shared")
        var redraws = 0
        let stats = ReadingStatsStore(defaults: makeDefaults(), shared: shared, calendar: calendar) { redraws += 1 }
        #expect(ReadingSnapshot.saved(in: shared) == ReadingSnapshot())
        stats.refreshWidget()
        #expect(redraws == 0, "nothing has changed")

        for day in 1...9 {
            stats.record(.init(seconds: 600, pages: day, timedUnits: 2_000, timedSeconds: 600), at: noon(day))
        }
        stats.markFinished("OL1W", at: noon(9))
        #expect(redraws == 0, "not at every page")
        stats.refreshWidget()
        stats.refreshWidget()
        #expect(redraws == 1)

        let snapshot = ReadingSnapshot.saved(in: shared)
        #expect(snapshot == stats.snapshot)
        #expect(snapshot.days.count == 7)
        #expect(snapshot.days.first?.day == "2027-01-03")
        #expect(snapshot.booksFinished == 1)
        #expect(snapshot.wordsPerMinute == 200)
        // Figures only: no titles, no ids, no text.
        let stored = String(decoding: shared.data(forKey: ReadingSnapshot.defaultsKey) ?? Data(), as: UTF8.self)
        #expect(!stored.contains("OL1W"))
    }

    @Test func withNoSharedDefaultsTheFiguresStayInTheApp() {
        var redraws = 0
        let stats = ReadingStatsStore(defaults: makeDefaults(), shared: nil, calendar: calendar) { redraws += 1 }
        stats.record(.init(seconds: 600, pages: 5), at: noon(3))
        stats.refreshWidget()
        #expect(redraws == 0)
        #expect(ReadingSnapshot.saved(in: nil) == ReadingSnapshot())
    }
}

struct ReadingSnapshotTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test func theWidgetReadsTodayAndTheWeekFromTheSavedDays() {
        let snapshot = ReadingSnapshot(
            days: [
                .init(day: "2027-01-01", seconds: 6_000, pages: 40),
                .init(day: "2027-01-06", seconds: 1_200, pages: 9),
                .init(day: "2027-01-08", seconds: 1_500, pages: 12),
            ], booksFinished: 3, wordsPerMinute: 210)
        let eighth = calendar.date(from: DateComponents(year: 2027, month: 1, day: 8, hour: 9))!
        #expect(snapshot.day(eighth, calendar: calendar).pages == 12)
        #expect(snapshot.secondsInWeek(endingOn: eighth, calendar: calendar) == 2_700, "the first is more than a week back")

        // At midnight the widget's next entry shows a new day with nothing read yet.
        let ninth = calendar.date(byAdding: .day, value: 1, to: eighth)!
        #expect(snapshot.day(ninth, calendar: calendar) == .init(day: "2027-01-09", seconds: 0, pages: 0))
        #expect(snapshot.secondsInWeek(endingOn: ninth, calendar: calendar) == 2_700)
    }

    @Test func timeIsWrittenInMinutesAndHours() {
        #expect(ReadingSnapshot.duration(0) == "0 min")
        #expect(ReadingSnapshot.duration(29) == "0 min")
        #expect(ReadingSnapshot.duration(1_500) == "25 min")
        #expect(ReadingSnapshot.duration(3_900) == "1 h 05 min")
        #expect(ReadingSnapshot.duration(-5) == "0 min")
    }

    @Test func aSnapshotSurvivesSavingAndAMissingOneIsEmpty() throws {
        let snapshot = ReadingSnapshot(days: [.init(day: "2027-01-08", seconds: 90, pages: 1)], booksFinished: 1, wordsPerMinute: nil)
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ReadingSnapshot.saved(in: defaults) == ReadingSnapshot())
        defaults.set(snapshot.encoded(), forKey: ReadingSnapshot.defaultsKey)
        #expect(ReadingSnapshot.saved(in: defaults) == snapshot)
        defaults.set(Data("not a snapshot".utf8), forKey: ReadingSnapshot.defaultsKey)
        #expect(ReadingSnapshot.saved(in: defaults) == ReadingSnapshot())
    }
}
