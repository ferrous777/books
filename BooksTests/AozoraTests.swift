import Foundation
import Testing
@testable import Books

/// Files saved from Aozora Bunko, as it serves them: each work's zipped Shift_JIS text,
/// and some rows of its catalogue.
enum Fixture {
    private final class Anchor {}

    static func data(_ name: String, _ type: String) throws -> Data {
        let url = try #require(Bundle(for: Anchor.self).url(forResource: name, withExtension: type), "no fixture \(name).\(type)")
        return try Data(contentsOf: url)
    }

    /// 芥川龍之介「蜘蛛の糸」
    static let spiderThread = "92_ruby_164"
    /// 芥川龍之介「羅生門」
    static let rashomon = "127_ruby_150"
    /// 宮沢賢治「注文の多い料理店」
    static let restaurant = "43754_ruby_17594"
    /// 夏目漱石「夢十夜」
    static let tenNights = "799_ruby_6024"
    /// 梶井基次郎「檸檬」
    static let lemon = "424_ruby_19825"
    static let works = [spiderThread, rashomon, restaurant, tenNights, lemon]

    /// The text file inside a work's zip, decoded.
    static func raw(_ work: String) throws -> String {
        let file = try #require(try ZipReader.entries(in: data(work, "zip")).first)
        return try #require(AozoraText.decode(file.data))
    }

    static func content(_ work: String) throws -> BookContent {
        AozoraText.parse(try raw(work))
    }

    /// A zip archive holding one file, stored as it is.
    static func zip(named name: String, holding data: Data) -> Data {
        func u16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)] }
        func u32(_ value: Int) -> [UInt8] { u16(value & 0xFFFF) + u16(value >> 16 & 0xFFFF) }
        let name = Array(name.utf8)
        let sizes = u32(0) + u32(data.count) + u32(data.count) + u16(name.count) + u16(0)
        let local = [0x50, 0x4B, 0x03, 0x04] + u16(20) + u16(0x800) + u16(0) + u32(0) + sizes + name
        let directory = [0x50, 0x4B, 0x01, 0x02] + u16(20) + u16(20) + u16(0x800) + u16(0) + u32(0) + sizes
            + u16(0) + u16(0) + u16(0) + u32(0) + u32(0) + name
        let end = [0x50, 0x4B, 0x05, 0x06] + u16(0) + u16(0) + u16(1) + u16(1)
            + u32(directory.count) + u32(local.count + data.count) + u16(0)
        return Data(local) + data + Data(directory) + Data(end)
    }
}

private func substring(_ text: String, _ span: RubySpan) -> String {
    (text as NSString).substring(with: NSRange(location: span.location, length: span.length))
}

struct ZipReaderTests {
    @Test func unpacksADeflatedFileFromARealArchive() throws {
        let entries = try ZipReader.entries(in: Fixture.data(Fixture.spiderThread, "zip"))
        #expect(entries.map(\.name) == ["kumono_ito.txt"])
        #expect(entries[0].data.count == 8250, "the size the archive gives")
        let text = try #require(AozoraText.decode(entries[0].data))
        #expect(text.hasPrefix("蜘蛛の糸\r\n芥川龍之介"))
    }

    @Test func unpacksAStoredFile() throws {
        let data = Data("作品ID,作品名".utf8)
        let entries = try ZipReader.entries(in: Fixture.zip(named: "list.csv", holding: data))
        #expect(entries == [ZipReader.Entry(name: "list.csv", data: data)])
    }

    @Test func refusesWhatIsNotAnArchive() throws {
        #expect(throws: ZipReader.ZipError.notAnArchive) { try ZipReader.entries(in: Data("<html>Not found</html>".utf8)) }
        #expect(throws: ZipReader.ZipError.notAnArchive) { try ZipReader.entries(in: Data()) }
        let cut = try Fixture.data(Fixture.spiderThread, "zip").prefix(2000)
        #expect(throws: ZipReader.ZipError.notAnArchive) { try ZipReader.entries(in: Data(cut)) }
    }
}

/// The parser, on works as Aozora Bunko serves them.
struct AozoraTextTests {
    @Test func leavesOnlyTheWork() throws {
        let content = try Fixture.content(Fixture.spiderThread)
        // The title, author and key to the markup are gone from the top; the first thing
        // left is the first section's heading, indented eight characters as marked.
        #expect(content.text.hasPrefix("　　　　　　　　一\n\n\n\n　ある日の事でございます。御釈迦様は極楽の蓮池のふちを、"))
        // The edition notes are gone from the end.
        #expect(content.text.hasSuffix("極楽ももう午に近くなったのでございましょう。\n\n（大正七年四月十六日）"))
        for gone in ["底本", "青空文庫", "テキスト中に現れる記号", "-----", "入力：", "芥川龍之介"] {
            #expect(!content.text.contains(gone), "\(gone) is not part of the work")
        }
    }

    @Test func noMarkupIsLeftInAnyWork() throws {
        for work in Fixture.works {
            let content = try Fixture.content(work)
            #expect(content.text.utf16.count > 2000, "\(work) has its text")
            for mark in ["《", "》", "｜", "［＃", "］", "※", "〓", "\r"] {
                #expect(!content.text.contains(mark), "\(work) still has \(mark)")
            }
            #expect(!content.text.contains("\n\n\n\n\n"), "\(work): at most one empty line between paragraphs")
            #expect(!content.text.hasPrefix("\n") && !content.text.hasSuffix("\n"))
            #expect(AozoraCatalog.isReadable(content.text))
        }
    }

    @Test func readingsAreKeptApartFromTheText() throws {
        for work in Fixture.works {
            let content = try Fixture.content(work)
            let length = content.text.utf16.count
            #expect(content.ruby.count > 50, "\(work) has furigana")
            var end = 0
            for span in content.ruby {
                #expect(span.location >= end, "\(work): in order and never overlapping, at \(span.location)")
                #expect(span.length > 0 && span.location + span.length <= length)
                #expect(!span.reading.isEmpty)
                end = span.location + span.length
            }
        }
        let content = try Fixture.content(Fixture.spiderThread)
        let first = try #require(content.ruby.first)
        #expect(substring(content.text, first) == "御釈迦様")
        #expect(first.reading == "おしゃかさま")
        #expect(content.ruby.prefix(4).map { substring(content.text, $0) } == ["御釈迦様", "蓮池", "蓮", "金色"])
        #expect(content.ruby.prefix(4).map(\.reading) == ["おしゃかさま", "はすいけ", "はす", "きんいろ"])
    }

    @Test func aBarMarksWhereAReadingsCharactersBegin() throws {
        // 丁度｜地獄《じごく》の底に: without the bar the reading would take 丁度地獄.
        let content = try Fixture.content(Fixture.spiderThread)
        let hell = try #require(content.ruby.first { $0.reading == "じごく" })
        #expect(substring(content.text, hell) == "地獄")
        let before = (content.text as NSString).substring(with: NSRange(location: hell.location - 2, length: 2))
        #expect(before == "丁度")
        // 色｜硝子《ガラス》, a reading in katakana.
        let lemon = try Fixture.content(Fixture.lemon)
        let glass = try #require(lemon.ruby.first { $0.reading == "ガラス" })
        #expect(substring(lemon.text, glass) == "硝子")
    }

    @Test func aReadingStopsAtCharactersThatAlreadyHaveOne() throws {
        // 瓜実《うりざね》顔《がお》: the second reading is 顔's alone.
        let content = try Fixture.content(Fixture.tenNights)
        let index = try #require(content.ruby.firstIndex { $0.reading == "うりざね" })
        #expect(substring(content.text, content.ruby[index]) == "瓜実")
        #expect(substring(content.text, content.ruby[index + 1]) == "顔")
        #expect(content.ruby[index + 1].reading == "がお")
    }

    @Test func charactersOutsideTheOldCharacterSetAreRestored() throws {
        // ※［＃「特のへん＋廴＋聿」、第3水準1-87-71］陀多《かんだた》
        let thread = try Fixture.content(Fixture.spiderThread)
        #expect(thread.text.contains("犍陀多と云う男が一人"))
        let name = try #require(thread.ruby.first { $0.reading == "かんだた" })
        #expect(substring(thread.text, name) == "犍陀多", "the restored character takes the reading with the rest")
        // Plane 2 of JIS X 0213 as well as plane 1.
        let raw = try Fixture.raw(Fixture.rashomon)
        #expect(raw.contains("※［＃「てへん＋丑」、第4水準2-12-93］"))
        #expect(try Fixture.content(Fixture.rashomon).text.contains("扭"))
        #expect(AozoraText.gaiji("「てへん＋丑」、第4水準2-12-93") == "扭")
        #expect(AozoraText.gaiji("「特のへん＋廴＋聿」、第3水準1-87-71") == "犍")
        #expect(AozoraText.gaiji("ローマ数字1、1-13-21") == "Ⅰ")
        #expect(AozoraText.gaiji("「弓＋椁のつくり」、U+5F34、123-4") == "弴")
        #expect(AozoraText.gaiji("「読めない字」") == nil)
    }

    @Test func emphasisDotsBecomeAMarkBesideEachCharacter() throws {
        // がらくた［＃「がらくた」に傍点］が転がしてあったり
        let raw = try Fixture.raw(Fixture.lemon)
        #expect(raw.contains("がらくた［＃「がらくた」に傍点］"))
        let content = try Fixture.content(Fixture.lemon)
        #expect(content.text.contains("干してあったりがらくたが転がしてあったり"))
        let marks = content.ruby.filter(\.isEmphasis)
        #expect(marks.map { substring(content.text, $0) }.joined() == "がらくたびいどろびいどろ")
        #expect(marks.allSatisfy { $0.length == 1 })
    }

    @Test func aLineOfMarkup() {
        func line(_ source: String, indent: Int = 0) -> (text: String, ruby: [RubySpan], indent: Int) {
            var indent = indent
            let line = AozoraText.line(source, blockIndent: &indent)
            return (line.text, line.ruby, indent)
        }
        #expect(line("　｜山の上《やまのうえ》から").text == "　山の上から")
        #expect(line("　｜山の上《やまのうえ》から").ruby == [RubySpan(location: 1, length: 3, reading: "やまのうえ")])
        // A reading takes the run of kanji, kana or Latin letters before it.
        #expect(line("Tokyo《とうきょう》とカタカナ《かたかな》").ruby == [
            RubySpan(location: 0, length: 5, reading: "とうきょう"), RubySpan(location: 6, length: 4, reading: "かたかな")
        ])
        #expect(line("時々《ときどき》").ruby == [RubySpan(location: 0, length: 2, reading: "ときどき")], "々 goes with its kanji")
        // An indent for one line, and one for the lines until it is ended.
        #expect(line("［＃３字下げ］見出し［＃「見出し」は中見出し］").text == "　　　見出し")
        #expect(line("［＃ここから２字下げ］").indent == 2)
        #expect(line("一行目", indent: 2).text == "　　一行目")
        #expect(line("［＃ここで字下げ終わり］", indent: 2).indent == 0)
        // Notes that set nothing the reader shows are dropped.
        #expect(line("終り［＃地から１字上げ］（大正七年）［＃改ページ］").text == "終り（大正七年）")
        // A character with no code leaves the printers' mark for a missing one.
        #expect(line("これは※［＃「弓＋椁のつくり」、U+5F34、123-4］と※［＃「不明」］です").text == "これは弴と〓です")
        // Brackets with nothing to read are the text's own.
        #expect(line("彼は《と言った").text == "彼は《と言った")
        #expect(line("強く［＃「強く」に傍点］言う").ruby.map(\.reading) == ["﹅", "﹅"])
        // A character outside the Basic Multilingual Plane counts two in a place.
        #expect(line("𠮟《しか》る声《こえ》").ruby == [
            RubySpan(location: 0, length: 2, reading: "しか"), RubySpan(location: 3, length: 1, reading: "こえ")
        ])
    }

    @Test func aFileWithoutTheKeyOrTheNotesKeepsItsText() {
        let raw = "題\r\n著者\r\n\r\n　本文《ほんぶん》の一行目。\r\n　二行目。\r\n"
        let content = AozoraText.parse(raw)
        #expect(content.text == "　本文の一行目。\n\n　二行目。")
        #expect(content.ruby == [RubySpan(location: 1, length: 2, reading: "ほんぶん")])
        #expect(AozoraText.parse("").text.isEmpty)
    }

    @Test func decodesShiftJISAndUTF8() throws {
        #expect(AozoraText.decode(Data([0x96, 0xBC, 0x91, 0x4F])) == "名前")
        #expect(AozoraText.decode(Data([0xEF, 0xBB, 0xBF] + Array("名前".utf8))) == "名前")
    }

    @Test func aBookFromAozoraIsPreparedWithoutItsMarkup() throws {
        let text = BookText.prepared(try Fixture.raw(Fixture.restaurant), from: .aozora("cards/000081/files/43754_ruby_17594.zip"))
        #expect(text.hasPrefix("　二人の若い紳士が、すっかりイギリスの兵隊のかたちをして、"))
        #expect(TextSource.aozora("cards/000081/files/43754_ruby_17594.zip").url?.absoluteString
            == "https://www.aozora.gr.jp/cards/000081/files/43754_ruby_17594.zip")
        #expect(TextSource.aozora("x").name == "Aozora Bunko")
    }
}

/// A place to keep count of downloads, and to fail them, from the catalog's own task.
private actor Downloads {
    private(set) var urls: [URL] = []
    var fails = false
    var files: [URL: Data] = [:]

    func setFails(_ fails: Bool) { self.fails = fails }
    func setFile(_ data: Data, for url: URL) { files[url] = data }

    func fetch(_ url: URL) throws -> Data {
        urls.append(url)
        guard !fails, let data = files[url] else { throw URLError(.notConnectedToInternet) }
        return data
    }
}

/// A clock a test moves by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) { self.date = date }

    var now: Date { lock.withLock { date } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { date = date.addingTimeInterval(seconds) }
    }
}

/// A web catalog that can drop out and come back part-way through a list.
final class FlakyCatalog: BookCatalog, @unchecked Sendable {
    private let lock = NSLock()
    private var catalog: StubCatalog
    private(set) var pagesAsked: [Int] = []

    init(_ catalog: StubCatalog) { self.catalog = catalog }

    func failFromPage(_ page: Int?) {
        lock.withLock { catalog.failingFromPage = page }
    }

    func search(_ query: CatalogQuery) async throws -> CatalogPage {
        let catalog = lock.withLock {
            pagesAsked.append(query.page)
            return self.catalog
        }
        return try await catalog.search(query)
    }

    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource) {
        try await lock.withLock { catalog }.text(from: sources)
    }
}

/// The catalogue, from rows of Aozora Bunko's own file.
struct AozoraCatalogTests {
    private let downloads = Downloads()
    private let directory = URL.temporaryDirectory.appending(path: "BooksTests-aozora-\(UUID().uuidString)")

    private func catalog(now: @escaping @Sendable () -> Date = { .now }) async throws -> AozoraCatalog {
        let csv = try Fixture.data("aozora_catalogue_sample", "csv")
        await downloads.setFile(Fixture.zip(named: "list_person_all_extended_utf8.csv", holding: csv), for: AozoraCatalog.catalogueURL)
        return AozoraCatalog(fetch: { [downloads] in try await downloads.fetch($0) }, directory: directory, now: now)
    }

    @Test func listsOnlyWorksOutOfCopyrightWithTextOnAozorasSite() throws {
        let works = AozoraCatalog.works(fromCatalogue: try Fixture.data("aozora_catalogue_sample", "csv"))
        // The file has 14 works. Left out: four still in copyright (著作権あり), one of
        // them hosted elsewhere too, and one with no text file.
        #expect(Set(works.map(\.id)) == ["000092", "000128", "000127", "000773", "000799", "000789", "001927", "043754", "043837"])
        #expect(works.allSatisfy { $0.textPath.hasPrefix("cards/") && $0.textPath.hasSuffix(".zip") })

        let thread = try #require(works.first { $0.id == "000092" })
        #expect(thread.title == "蜘蛛の糸")
        #expect(thread.titleReading == "くものいと")
        #expect(thread.authors.map(\.name) == ["芥川竜之介"])
        #expect(thread.authors.first?.latinName == "Akutagawa Ryunosuke")
        #expect(thread.year == 1918, "from 「赤い鳥」1918（大正7）年7月")
        #expect(thread.orthography == "新字新仮名")
        #expect(thread.textPath == "cards/000879/files/92_ruby_164.zip")

        let entry = thread.entry
        #expect(entry.id == "aozora-000092")
        #expect(entry.sources == [.aozora("cards/000879/files/92_ruby_164.zip")])
        #expect(entry.languages == ["jpn"])
        #expect(entry.subjects == ["Children's stories", "Fiction"], "from NDC K913")
        #expect(entry.sourceName == "Aozora Bunko")
        #expect(SearchView.sourceLine(for: entry) == "Aozora Bunko (青空文庫) · Japanese · Akutagawa Ryunosuke · 新字新仮名")
        #expect(SearchView.sourceLine(for: StubCatalog().entries[0]) == "Project Gutenberg")

        // A translation: the author is the writer, the translator is named after.
        let suicide = try #require(works.first { $0.id == "043837" })
        #expect(suicide.entry.author == "ギ・ド・モーパッサン（秋田滋訳）")
        #expect(suicide.entry.authors == ["ギ・ド・モーパッサン"])
        #expect(suicide.entry.subjects == ["Translations"])
    }

    @Test func findsWorksTypedInKanjiKanaOrLatinLetters() async throws {
        let catalog = try await catalog()
        func titles(_ text: String, sort: CatalogSort = .relevance) async throws -> [String] {
            try await catalog.search(CatalogQuery(text: text, sort: sort)).entries.map(\.title)
        }
        #expect(try await titles("蜘蛛の糸") == ["蜘蛛の糸"])
        #expect(try await titles("くものいと") == ["蜘蛛の糸"], "by the title's reading")
        #expect(try await titles("クモノイト") == ["蜘蛛の糸"], "katakana or hiragana")
        #expect(try await titles("kokoro") == ["こころ"], "Latin letters are tried as kana")
        #expect(try await titles("吾輩") == ["吾輩は猫である"], "part of a title")
        #expect(Set(try await titles("夏目漱石")) == ["こころ", "夢十夜", "吾輩は猫である"])
        #expect(Set(try await titles("なつめ そうせき")) == ["こころ", "夢十夜", "吾輩は猫である"])
        #expect(Set(try await titles("soseki natsume")) == ["こころ", "夢十夜", "吾輩は猫である"])
        // The catalogue files 芥川 under the modern 竜; readers type 龍.
        #expect(Set(try await titles("芥川龍之介")) == ["蜘蛛の糸", "羅生門"])
        #expect(try await titles("宮沢賢治 注文") == ["注文の多い料理店", "注文の多い料理店"], "every word must match")
        #expect(try await titles("maupassant") == ["ある自殺者の手記"])
        #expect(try await titles("pride and prejudice").isEmpty)
        #expect(try await titles("").isEmpty, "nothing typed and nothing chosen finds nothing")

        // Of two editions, the one in modern spelling comes first.
        let editions = try await catalog.search(CatalogQuery(text: "羅生門")).entries
        #expect(editions.map(\.detail) == ["Akutagawa Ryunosuke · 新字新仮名", "Akutagawa Ryunosuke · 旧字旧仮名"])
        #expect(try await titles("夏目漱石", sort: .oldest).first == "吾輩は猫である", "1905")
    }

    @Test func filtersNarrowJapaneseBooksToo() async throws {
        let catalog = try await catalog()
        let japanese = try await catalog.search(CatalogQuery(filters: [AppliedFilter(filter: .language("jpn"))]))
        #expect(japanese.total == 9)
        let children = try await catalog.search(CatalogQuery(filters: [AppliedFilter(filter: .subject("Children's stories"))]))
        #expect(Set(children.entries.map(\.title)) == ["蜘蛛の糸", "注文の多い料理店"])
        let notSoseki = CatalogQuery(text: "こころ", filters: [AppliedFilter(filter: .author("夏目漱石"), isExcluded: true)])
        #expect(try await catalog.search(notSoseki).entries.isEmpty)
        let english = try await catalog.search(CatalogQuery(text: "こころ", filters: [AppliedFilter(filter: .language("eng"))]))
        #expect(english.entries.isEmpty)
    }

    @Test func theCatalogueIsDownloadedOnceAndKeptOnTheDevice() async throws {
        let first = try await catalog()
        _ = try await first.search(CatalogQuery(text: "こころ"))
        _ = try await first.search(CatalogQuery(text: "夢十夜"))
        #expect(await downloads.urls == [AozoraCatalog.catalogueURL])

        // The next launch, with no network: the saved catalogue answers.
        await downloads.setFails(true)
        let later = try await catalog()
        #expect(try await later.search(CatalogQuery(text: "夢十夜")).entries.map(\.title) == ["夢十夜"])
        #expect(await downloads.urls.count == 1, "nothing was downloaded")
    }

    @Test func anOldCatalogueIsRefreshedAndStillUsedWhenThatFails() async throws {
        _ = try await catalog().search(CatalogQuery(text: "こころ"))
        let later = Date.now.addingTimeInterval(AozoraCatalog.refreshInterval + 60)

        let refreshed = try await catalog(now: { later })
        _ = try await refreshed.search(CatalogQuery(text: "こころ"))
        #expect(await downloads.urls.count == 2, "a month on, a newer catalogue is fetched")

        let clock = TestClock(later.addingTimeInterval(AozoraCatalog.refreshInterval + 60))
        await downloads.setFails(true)
        let offline = try await catalog(now: { clock.now })
        #expect(try await offline.search(CatalogQuery(text: "こころ")).entries.map(\.title) == ["こころ"])
        #expect(await downloads.urls.count == 3, "it tried")

        // Still offline a moment later: the old catalogue answers without another try.
        clock.advance(by: 30)
        #expect(try await offline.search(CatalogQuery(text: "夢十夜")).total == 1)
        #expect(await downloads.urls.count == 3)

        // The network is back. The same catalog, not relaunched, tries again once a few
        // minutes have passed, and has the new catalogue from then on.
        await downloads.setFails(false)
        clock.advance(by: 30)
        _ = try await offline.search(CatalogQuery(text: "こころ"))
        #expect(await downloads.urls.count == 3, "not on every search")
        clock.advance(by: AozoraCatalog.retryInterval)
        #expect(try await offline.search(CatalogQuery(text: "こころ")).entries.map(\.title) == ["こころ"])
        #expect(await downloads.urls.count == 4, "refreshed")
        clock.advance(by: AozoraCatalog.retryInterval * 3)
        _ = try await offline.search(CatalogQuery(text: "こころ"))
        #expect(await downloads.urls.count == 4, "and fresh for another month")

        // A refresh that fails keeps the catalogue in hand, and is tried again later.
        clock.advance(by: AozoraCatalog.refreshInterval)
        await downloads.setFails(true)
        #expect(try await offline.search(CatalogQuery(text: "こころ")).total == 1)
        #expect(await downloads.urls.count == 5)
    }

    @Test func saysSoWhenTheCatalogueCannotBeDownloaded() async throws {
        let catalog = try await catalog()
        await downloads.setFails(true)
        await #expect(throws: AozoraError.catalogueUnavailable) { try await catalog.search(CatalogQuery(text: "こころ")) }
        // And answers once it can be.
        await downloads.setFails(false)
        #expect(try await catalog.search(CatalogQuery(text: "こころ")).total == 1)
    }

    @Test func downloadsAWorkAndTakesOutItsMarkup() async throws {
        let catalog = try await catalog()
        let path = "cards/000879/files/92_ruby_164.zip"
        let url = try #require(TextSource.aozora(path).url)
        await downloads.setFile(try Fixture.data(Fixture.spiderThread, "zip"), for: url)
        let content = try await catalog.content(path: path)
        #expect(content == (try Fixture.content(Fixture.spiderThread)))
        #expect(content.ruby.count == 68)
    }

    @Test func aWorkWithNoUsableTextIsReportedAsUnavailable() async throws {
        let catalog = try await catalog()
        func content(of data: Data?) async throws -> BookContent {
            let url = try #require(TextSource.aozora("cards/1/files/x.zip").url)
            if let data { await downloads.setFile(data, for: url) }
            return try await catalog.content(path: "cards/1/files/x.zip")
        }
        await #expect(throws: CatalogError.textUnavailable, "not found") { try await content(of: nil) }
        await #expect(throws: CatalogError.textUnavailable, "an error page") { try await content(of: Data("<html>404</html>".utf8)) }
        let picture = Fixture.zip(named: "cover.png", holding: Data([1, 2, 3]))
        await #expect(throws: CatalogError.textUnavailable, "no text file") { try await content(of: picture) }
        let empty = Fixture.zip(named: "empty.txt", holding: Data("題\r\n著者\r\n\r\n".utf8))
        await #expect(throws: CatalogError.textUnavailable, "nothing in it") { try await content(of: empty) }
    }
}

/// Open Library and Aozora Bunko searched as one catalog.
@MainActor
struct LibraryCatalogTests {
    private let downloads = Downloads()

    private func catalog(web: StubCatalog = StubCatalog()) async throws -> LibraryCatalog {
        let csv = try Fixture.data("aozora_catalogue_sample", "csv")
        await downloads.setFile(Fixture.zip(named: "list.csv", holding: csv), for: AozoraCatalog.catalogueURL)
        let aozora = AozoraCatalog(
            fetch: { [downloads] in try await downloads.fetch($0) },
            directory: URL.temporaryDirectory.appending(path: "BooksTests-aozora-\(UUID().uuidString)"))
        return LibraryCatalog(openLibrary: web, aozora: aozora)
    }

    /// A web catalog that has a Japanese scan of its own.
    private var webWithJapanese: StubCatalog {
        var web = StubCatalog()
        web.entries.append(CatalogEntry(
            id: "OL1J", title: "こころ", author: "夏目漱石", year: 1914, coverID: nil,
            sources: [.internetArchive("kokoro00nats")], authors: ["夏目漱石"], languages: ["jpn"]))
        return web
    }

    @Test func aSearchInJapanesePutsAozorasBooksFirst() async throws {
        let page = try await catalog(web: webWithJapanese).search(CatalogQuery(text: "こころ"))
        #expect(page.entries.map(\.id) == ["aozora-000773", "OL1J"])
        #expect(page.entries.map(\.sourceName) == ["Aozora Bunko", "Internet Archive"])
        #expect(page.total == 2)
        #expect(page.missing == nil)
        #expect(CatalogQuery(text: "こころ").prefersJapanese)
        #expect(CatalogQuery(text: "夏目").prefersJapanese)
        #expect(!CatalogQuery(text: "kokoro").prefersJapanese)
        #expect(CatalogQuery(text: "soseki", filters: [AppliedFilter(filter: .language("jpn"))]).prefersJapanese)
    }

    @Test func aSearchInEnglishPutsTheWebsBooksFirst() async throws {
        let page = try await catalog().search(CatalogQuery(text: "pride"))
        #expect(page.entries.map(\.title) == ["Pride and Prejudice"])
        // A subject both have: the web's books, then Aozora's.
        var web = StubCatalog()
        web.entries[0].subjects = ["Children's stories"]
        let children = try await catalog(web: web).search(CatalogQuery(filters: [AppliedFilter(filter: .subject("Children's stories"))]))
        #expect(children.entries.first?.title == "Pride and Prejudice")
        #expect(Set(children.entries.dropFirst().map(\.title)) == ["蜘蛛の糸", "注文の多い料理店"])
        #expect(children.total == 4)
    }

    @Test func saysWhichCatalogIsMissingAndShowsTheOther() async throws {
        let catalog = try await catalog(web: webWithJapanese)
        await downloads.setFails(true)
        let withoutAozora = try await catalog.search(CatalogQuery(text: "こころ"))
        #expect(withoutAozora.entries.map(\.id) == ["OL1J"])
        #expect(withoutAozora.missing == .aozora)

        await downloads.setFails(false)
        var offline = StubCatalog()
        offline.failsSearches = true
        let withoutWeb = try await self.catalog(web: offline).search(CatalogQuery(text: "こころ"))
        #expect(withoutWeb.entries.map(\.id) == ["aozora-000773"])
        #expect(withoutWeb.missing == .openLibrary)

        await downloads.setFails(true)
        let neither = try await self.catalog(web: offline)
        await #expect(throws: URLError.self) { try await neither.search(CatalogQuery(text: "こころ")) }
    }

    // MARK: Paging two catalogs as one

    /// A catalogue of made-up works, for lists longer than the saved rows give: each is
    /// the row of 蜘蛛の糸 with another number, title and year.
    private func manyWorks(_ count: Int, year: (Int) -> Int) throws -> Data {
        let csv = try #require(String(data: try Fixture.data("aozora_catalogue_sample", "csv"), encoding: .utf8))
        let lines = csv.components(separatedBy: "\r\n")
        let row = try #require(lines.first { $0.hasPrefix("\"000092\"") })
        let rows = (0..<count).map { index in
            row.replacingOccurrences(of: "\"000092\"", with: "\"9\(String(format: "%05d", index))\"")
                .replacingOccurrences(of: "\"蜘蛛の糸\",\"くものいと\"", with: "\"物語\(String(format: "%03d", index))\",\"ものがたり\(String(format: "%03d", index))\"")
                .replacingOccurrences(of: "1918（大正7）年7月", with: "\(year(index))年")
        }
        return Data(([lines[0]] + rows).joined(separator: "\r\n").utf8)
    }

    private func webBooks(_ count: Int, year: (Int) -> Int) -> StubCatalog {
        var web = StubCatalog()
        web.entries = (0..<count).map { index in
            CatalogEntry(id: "OL\(index)W", title: "物語 web \(String(format: "%03d", index))", author: "A", year: year(index),
                         coverID: nil, sources: [.gutenberg("\(index)")], languages: ["eng"])
        }
        return web
    }

    private func paged(web: any BookCatalog, aozora works: Data) async -> LibraryCatalog {
        await downloads.setFile(Fixture.zip(named: "list.csv", holding: works), for: AozoraCatalog.catalogueURL)
        let aozora = AozoraCatalog(
            fetch: { [downloads] in try await downloads.fetch($0) },
            directory: URL.temporaryDirectory.appending(path: "BooksTests-aozora-\(UUID().uuidString)"))
        return LibraryCatalog(openLibrary: web, aozora: aozora)
    }

    /// Asks for page after page, as the search screen does, until there are no more.
    private func allPages(_ catalog: LibraryCatalog, _ query: CatalogQuery, limit: Int = 20) async throws -> [CatalogPage] {
        var pages: [CatalogPage] = []
        var next = query
        repeat {
            let page = try await catalog.search(next)
            pages.append(page)
            next = query.withPage(pages.count + 1)
            next.cursor = page.cursor
        } while pages.last?.hasMore == true && pages.count < limit
        return pages
    }

    @Test func thirtyFromEachFillAPageAndLeaveTenForTheNext() async throws {
        let catalog = await paged(web: webBooks(30) { 1900 + $0 }, aozora: try manyWorks(30) { 1900 + $0 })
        let pages = try await allPages(catalog, CatalogQuery(text: "物語"))
        #expect(pages.map(\.entries.count) == [50, 10], "no page over its size, and no empty one after")
        #expect(pages.map(\.hasMore) == [true, false])
        #expect(pages.allSatisfy { $0.total == 60 && $0.missing == nil })
        let ids = pages.flatMap(\.entries).map(\.id)
        #expect(Set(ids).count == 60, "every book once")
        // Typed in Japanese: Aozora's thirty, in its order, then the web's.
        #expect(ids.prefix(30).allSatisfy { $0.hasPrefix("aozora-") })
        #expect(ids.dropFirst(30) == (0..<30).map { "OL\($0)W" }[...])

        // Typed otherwise, the web's come first.
        var english = webBooks(30) { 1900 + $0 }
        english.entries = english.entries.map { entry in
            CatalogEntry(id: entry.id, title: "Monogatari \(entry.id)", author: "A", year: entry.year, coverID: nil, sources: entry.sources)
        }
        let other = await paged(web: english, aozora: try manyWorks(30) { 1900 + $0 })
        let latin = try await allPages(other, CatalogQuery(text: "monogatari"))
        #expect(latin.map(\.entries.count) == [50, 10])
        #expect(latin[0].entries.prefix(30).allSatisfy { $0.id.hasPrefix("OL") })
        #expect(latin[1].entries.allSatisfy { $0.id.hasPrefix("aozora-") })
    }

    @Test func sortedByDateTheTwoCatalogsInterleaveAcrossPages() async throws {
        // The web's 70 books are of even years and Aozora's 40 of odd, over the same span.
        let catalog = await paged(web: webBooks(70) { 1800 + $0 * 2 }, aozora: try manyWorks(40) { 1801 + $0 * 3 })
        let pages = try await allPages(catalog, CatalogQuery(text: "物語", sort: .oldest))
        #expect(pages.map(\.entries.count) == [50, 50, 10])
        let entries = pages.flatMap(\.entries)
        #expect(Set(entries.map(\.id)).count == 110)
        let years = entries.compactMap(\.year)
        #expect(years.count == 110)
        #expect(years == years.sorted(), "oldest first across both catalogs and every page")
        #expect(pages[0].entries.contains { $0.id.hasPrefix("aozora-") } && pages[0].entries.contains { $0.id.hasPrefix("OL") })
        // A book of one catalog is never after a later book of the other.
        let firstAfter1950 = try #require(entries.firstIndex { ($0.year ?? 0) >= 1900 })
        #expect(entries[firstAfter1950...].allSatisfy { ($0.year ?? 0) >= 1900 })

        let newest = try await allPages(catalog, CatalogQuery(text: "物語", sort: .newest)).flatMap(\.entries).compactMap(\.year)
        #expect(newest == years.reversed())
        let titles = try await allPages(catalog, CatalogQuery(text: "物語", sort: .title)).flatMap(\.entries)
        #expect(Set(titles.map(\.id)).count == 110)
    }

    @Test func anOutagePartWayLosesNothingOnceItIsOver() async throws {
        for sort in [CatalogSort.oldest, .relevance] {
            let web = FlakyCatalog(webBooks(120) { 1800 + $0 })
            let catalog = await paged(web: web, aozora: try manyWorks(10) { 1805 + $0 * 10 })
            // An English search for relevance, so the web's books come first and Aozora's
            // ten could all be shown while the web is away.
            let query = CatalogQuery(text: sort == .relevance ? "web" : "物語", filters: sort == .relevance ? [AppliedFilter(filter: .language("fra"), isExcluded: true)] : [], sort: sort)
            let first = try await catalog.search(query)
            #expect(first.entries.count == 50 && first.hasMore == true && first.missing == nil)
            var shown = first.entries

            // The web catalog drops out before its second page.
            web.failFromPage(2)
            var next = query.withPage(2)
            next.cursor = first.cursor
            let during = try await catalog.search(next)
            #expect(during.missing == .openLibrary, "the page says what it is waiting for")
            #expect(during.hasMore == true, "and that there is more: \(sort)")
            #expect(during.total == first.total, "the count of matches still includes the web's")
            shown += during.entries
            // Asked again while it is still out: nothing is repeated.
            next.cursor = during.cursor
            let again = try await catalog.search(next)
            #expect(again.missing == .openLibrary && again.hasMore == true)
            #expect(again.entries.isEmpty)

            // It comes back, and the list carries on from where it stopped.
            web.failFromPage(nil)
            var cursor = again.cursor
            var rounds = 0
            while rounds < 10 {
                var more = query.withPage(3 + rounds)
                more.cursor = cursor
                let page = try await catalog.search(more)
                #expect(page.missing == nil)
                shown += page.entries
                cursor = page.cursor
                rounds += 1
                if page.hasMore != true { break }
            }
            let ids = shown.map(\.id)
            #expect(ids.count == Set(ids).count, "no book twice: \(sort)")
            #expect(Set(ids).count == (sort == .relevance ? 120 : 130), "no book missing: \(sort), \(ids.count)")
            if sort == .oldest {
                let years = shown.compactMap(\.year)
                #expect(years == years.sorted(), "and still in order")
            }
        }
    }

    @Test func aJapaneseBookIsAddedWithItsFuriganaAndItsLanguage() async throws {
        let catalog = try await catalog()
        let entry = try #require(try await catalog.search(CatalogQuery(text: "蜘蛛の糸")).entries.first)
        let url = try #require(entry.sources.first?.url)
        await downloads.setFile(try Fixture.data(Fixture.spiderThread, "zip"), for: url)

        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let folder = URL.temporaryDirectory.appending(path: name)
        let library = LibraryStore(catalog: catalog, sync: LocalKeyValueSync(), defaults: defaults, directory: folder)
        try await library.add(entry)

        let book = try #require(library.book(id: "aozora-000092"))
        #expect(book.title == "蜘蛛の糸")
        #expect(book.author == "芥川竜之介")
        #expect(book.language == "ja")
        #expect(book.source == .aozora("cards/000879/files/92_ruby_164.zip"))
        let expected = try Fixture.content(Fixture.spiderThread)
        #expect(book.length == expected.text.utf16.count)

        // The next launch, with no network: text and furigana are both on the device.
        await downloads.setFails(true)
        let relaunched = LibraryStore(catalog: catalog, sync: LocalKeyValueSync(), defaults: defaults, directory: folder)
        #expect(try await relaunched.content(for: book) == expected)
        #expect(relaunched.book(id: book.id)?.language == "ja")

        // Removing the book removes both files.
        relaunched.remove(book)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true)
    }

    @Test func aWorkThatCannotBeDownloadedIsReported() async throws {
        let catalog = try await catalog()
        let entry = try #require(try await catalog.search(CatalogQuery(text: "夢十夜")).entries.first)
        // Nothing is saved for its address: the download fails.
        await #expect(throws: CatalogError.textUnavailable) { try await catalog.content(from: entry.sources) }
        await #expect(throws: CatalogError.textUnavailable) { try await catalog.text(from: []) }
        // The web's books still download through the same catalog.
        let web = try await catalog.content(from: [.gutenberg("1342")])
        #expect(web.content == BookContent(text: StubCatalog.sampleText))
        #expect(web.source == .gutenberg("1342"))
    }

    @Test func anOlderRecordWithoutALanguageStillOpens() throws {
        let saved = Data(#"{"id":"OL1W","title":"T","author":"A","source":{"gutenberg":{"_0":"1"}},"addedAt":0,"position":3,"length":9,"updatedAt":0,"isDeleted":false}"#.utf8)
        let book = try JSONDecoder().decode(Book.self, from: saved)
        #expect(book.language == nil)
        #expect(book.position == 3)
        let aozora = Book(id: "aozora-1", title: "題", author: "著", source: .aozora("cards/1/files/1.zip"), addedAt: .now, updatedAt: .now, language: "ja")
        #expect(try JSONDecoder().decode(Book.self, from: JSONEncoder().encode(aozora)) == aozora)
    }
}
