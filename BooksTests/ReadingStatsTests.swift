import Foundation
import Testing
@testable import Books

private func at(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: 1_800_000_000 + seconds)
}

struct ReadingSessionTests {
    typealias Sample = ReadingSession.Sample

    @Test func timeIsCountedBetweenEventsAndOnlyWhileReading() {
        var session = ReadingSession()
        #expect(session.pause(at: at(10)).isEmpty, "nothing was being read")
        #expect(session.moved(to: 3, at: at(10)).isEmpty)
        #expect(session.turnedPage(to: 4, pagesRead: 1, units: 200, isLastSpread: true, isReadAloud: false, at: at(10)).sample.isEmpty)

        session.begin(at: at(0), spread: 4)
        #expect(session.isRunning)
        session.begin(at: at(20), spread: 4)
        #expect(session.pause(at: at(45)) == Sample(seconds: 45), "beginning twice does not start again")
        #expect(!session.isRunning)
        #expect(session.pause(at: at(90)).isEmpty, "paused time is not counted")
        session.begin(at: at(100), spread: 4)
        #expect(session.pause(at: at(130)).seconds == 30)
    }

    @Test func aPageReadAtTheReadersPaceCountsTowardsSpeed() {
        var session = ReadingSession()
        session.begin(at: at(0), spread: 0)
        var result = session.turnedPage(to: 1, pagesRead: 1, units: 250, isLastSpread: false, isReadAloud: false, at: at(60))
        #expect(result.sample == Sample(seconds: 60, pages: 1, timedUnits: 250, timedSeconds: 60))
        #expect(!result.finishedBook)
        #expect(session.spread == 1)
        // The next page is timed from this turn; a spread of two pages counts two.
        result = session.turnedPage(to: 2, pagesRead: 2, units: 500, isLastSpread: true, isReadAloud: false, at: at(150))
        #expect(result.sample == Sample(seconds: 90, pages: 2, timedUnits: 500, timedSeconds: 90))
        #expect(result.finishedBook, "the last pages were reached by reading up to them")
    }

    @Test func aPageFlickedPastIsNotAPageReadNorAFinish() {
        var session = ReadingSession()
        session.begin(at: at(0), spread: 0)
        let result = session.turnedPage(to: 1, pagesRead: 1, units: 250, isLastSpread: true, isReadAloud: false, at: at(1))
        #expect(result.sample == Sample(seconds: 1))
        #expect(!result.finishedBook)
    }

    @Test func aPageLeftOpenCountsOnlyUpToTheLimitAndNotTowardsSpeed() {
        var session = ReadingSession()
        session.begin(at: at(0), spread: 0)
        let sample = session.turnedPage(to: 1, pagesRead: 1, units: 250, isLastSpread: false, isReadAloud: false, at: at(3_600)).sample
        #expect(sample == Sample(seconds: ReadingSession.idleLimit, pages: 1))
        _ = session.pause(at: at(3_610))
        session.begin(at: at(4_000), spread: 1)
        #expect(session.pause(at: at(40_000)).seconds == ReadingSession.idleLimit)
    }

    /// The phone is locked part-way down a page. The page is timed over both sittings,
    /// and each second is counted towards the day once.
    @Test func aPageReadInTwoSittingsIsTimedOverBoth() {
        var session = ReadingSession()
        session.begin(at: at(0), spread: 7)
        #expect(session.pause(at: at(55)) == Sample(seconds: 55))
        session.begin(at: at(500), spread: 7)
        let late = session.turnedPage(to: 8, pagesRead: 1, units: 250, isLastSpread: false, isReadAloud: false, at: at(505)).sample
        #expect(late == Sample(seconds: 5, pages: 1, timedUnits: 250, timedSeconds: 60), "five new seconds; sixty on the page")

        // Turned two seconds after coming back: still a page read, over all its time.
        _ = session.pause(at: at(640))
        session.begin(at: at(700), spread: 8)
        let quick = session.turnedPage(to: 9, pagesRead: 1, units: 300, isLastSpread: false, isReadAloud: false, at: at(702)).sample
        #expect(quick == Sample(seconds: 2, pages: 1, timedUnits: 300, timedSeconds: 137))

        // Coming back to some other page starts that page afresh.
        _ = session.pause(at: at(760))
        session.begin(at: at(800), spread: 20)
        #expect(session.earlierOnPage == 0)
    }

    @Test func readingAloudCountsTimeAndPagesButNotSpeed() {
        var session = ReadingSession()
        session.begin(at: at(0), spread: 0, isReadAloud: true)
        var sample = session.turnedPage(to: 1, pagesRead: 1, units: 250, isLastSpread: false, isReadAloud: true, at: at(80)).sample
        #expect(sample == Sample(seconds: 80, pages: 1))

        // Stopped just before the reader turns the page by hand: the voice read most of it.
        sample = session.turnedPage(to: 2, pagesRead: 1, units: 250, isLastSpread: false, isReadAloud: false, at: at(160)).sample
        #expect(sample == Sample(seconds: 80, pages: 1), "the page began under the voice")

        // Started part-way down a page read by eye, and stopped again before the turn.
        session.readAloudStarted()
        sample = session.turnedPage(to: 3, pagesRead: 1, units: 250, isLastSpread: false, isReadAloud: false, at: at(240)).sample
        #expect(sample == Sample(seconds: 80, pages: 1))

        // The page after is the reader's own again.
        sample = session.turnedPage(to: 4, pagesRead: 1, units: 250, isLastSpread: false, isReadAloud: false, at: at(300)).sample
        #expect(sample == Sample(seconds: 60, pages: 1, timedUnits: 250, timedSeconds: 60))
    }

    /// A bookmark on the very next spread, even the book's last, is a jump: nothing was read.
    @Test func goingBackOrJumpingCountsTimeOnly() {
        var session = ReadingSession()
        session.begin(at: at(0), spread: 5)
        #expect(session.moved(to: 6, at: at(30)) == Sample(seconds: 30))
        #expect(session.spread == 6)
        #expect(session.moved(to: 2, at: at(40)) == Sample(seconds: 10))
        // The page jumped to is timed from the jump.
        let sample = session.turnedPage(to: 3, pagesRead: 1, units: 100, isLastSpread: false, isReadAloud: false, at: at(70)).sample
        #expect(sample == Sample(seconds: 30, pages: 1, timedUnits: 100, timedSeconds: 30))
        // Pages laid out again mid-page: the page's time starts again.
        #expect(session.moved(to: nil, at: at(80)) == Sample(seconds: 10))
        #expect(session.earlierOnPage == 0)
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
}

/// Page turns in the real reader. They are told by the spread's number, not by where its
/// text starts: a page that begins a paragraph skips the blank line before it, so one
/// page need not end where the next begins.
@MainActor
struct ReadingTurnTests {
    @Test func aTurnIntoTheLastPageIsReadAndFinishesTheBookAndAJumpThereIsNot() async throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let library = LibraryStore(
            catalog: StubCatalog(), sync: LocalKeyValueSync(), defaults: defaults,
            directory: URL.temporaryDirectory.appending(path: name))
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 340, height: 620), pagesPerSpread: 1)
        await model.load()
        try #require(model.pages.count > 3)

        // To the page before the last, by a jump; then on to the last by turning.
        let last = model.spreadCount - 1
        var session = ReadingSession()
        session.begin(at: at(0), spread: 0)
        model.spread = last - 1
        #expect(session.moved(to: model.spread, at: at(5)) == ReadingSession.Sample(seconds: 5))
        let read = try #require(model.rangeOnScreen)
        model.turn(by: 1)
        #expect(model.spread == last)
        let result = session.turnedPage(
            to: model.spread, pagesRead: 1, units: ReadingSession.units(in: model.text, range: read, isJapanese: false),
            isLastSpread: model.spread == model.spreadCount - 1, isReadAloud: false, at: at(65))
        #expect(result.sample.pages == 1)
        #expect(result.sample.timedUnits > 20)
        #expect(result.sample.timedSeconds == 60)
        #expect(result.finishedBook)

        // A bookmark jump to that same last page reads nothing and finishes nothing.
        var jumping = ReadingSession()
        jumping.begin(at: at(0), spread: last - 1)
        #expect(jumping.moved(to: last, at: at(60)) == ReadingSession.Sample(seconds: 60))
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

    /// One page read from 23:58 to 00:01: two minutes belong to the day it began on.
    @Test func readingAcrossMidnightCountsForBothDays() {
        let shared = makeDefaults("-shared")
        let stats = ReadingStatsStore(defaults: makeDefaults(), shared: shared, calendar: calendar)
        let turn = calendar.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 0, minute: 1))!
        stats.record(.init(seconds: 180, pages: 1, timedUnits: 300, timedSeconds: 180), at: turn)
        #expect(stats.day(noon(3)) == .init(seconds: 120))
        #expect(stats.day(noon(4)) == .init(seconds: 60, pages: 1, words: 300, wordSeconds: 180), "the page is credited once, when it was turned")
        #expect(stats.totalSeconds == 180)
        #expect(stats.streak(today: noon(4)) == 2)
        let snapshot = ReadingSnapshot.saved(in: shared)
        #expect(snapshot.days.map(\.day) == ["2027-01-03", "2027-01-04"])
        #expect(snapshot.days.map(\.seconds) == [120, 60])

        // Ending exactly at midnight is all the day before; a long stretch can span three days.
        let midnight = calendar.startOfDay(for: noon(8))
        stats.record(.init(seconds: 90), at: midnight)
        #expect(stats.day(noon(7)).seconds == 90)
        #expect(stats.day(noon(8)).seconds == 0)
        #expect(stats.days["2027-01-08"] == nil, "no empty day is made")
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
        #expect(stats.snapshot.wordsPerMinute == 240)
        #expect(stats.snapshot.charactersPerMinute == 450)
        #expect(stats.snapshot.speeds == ["240 words a minute", "450 characters a minute"])
    }

    @Test func aJapaneseReadersSpeedReachesTheWidget() throws {
        let shared = makeDefaults("-shared")
        let stats = ReadingStatsStore(defaults: makeDefaults(), shared: shared, calendar: calendar)
        stats.record(.init(seconds: 120, pages: 2, timedUnits: 900, timedSeconds: 120), isJapanese: true, at: noon(1))
        let snapshot = ReadingSnapshot.saved(in: shared)
        #expect(snapshot.wordsPerMinute == nil)
        #expect(snapshot.charactersPerMinute == 450)
        #expect(snapshot.speeds == ["450 characters a minute"])
        #expect(try JSONDecoder().decode(ReadingSnapshot.self, from: try #require(snapshot.encoded())) == snapshot)
        #expect(ReadingSnapshot().speeds.isEmpty)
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
