import Foundation
import Testing
@testable import Books

/// Builds a zip archive with its files stored as they are, which is all an EPUB needs to be.
func makeZip(_ files: [(name: String, text: String)]) -> Data {
    func u16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }
    func u32(_ value: Int) -> [UInt8] { u16(value & 0xFFFF) + u16((value >> 16) & 0xFFFF) }
    var body: [UInt8] = []
    var directory: [UInt8] = []
    for file in files {
        let name = Array(file.name.utf8)
        let data = Array(file.text.utf8)
        let offset = body.count
        // Bit 11: the name is UTF-8. The reader does not check the CRC.
        body += u32(0x0403_4B50) + u16(20) + u16(0x800) + u16(0) + u16(0) + u16(0) + u32(0)
            + u32(data.count) + u32(data.count) + u16(name.count) + u16(0) + name + data
        directory += u32(0x0201_4B50) + u16(20) + u16(20) + u16(0x800) + u16(0) + u16(0) + u16(0) + u32(0)
            + u32(data.count) + u32(data.count) + u16(name.count) + u16(0) + u16(0) + u16(0) + u16(0) + u32(0)
            + u32(offset) + name
    }
    let end = u32(0x0605_4B50) + u16(0) + u16(0) + u16(files.count) + u16(files.count)
        + u32(directory.count) + u32(body.count) + u16(0)
    return Data(body + directory + end)
}

enum SampleEPUB {
    static let container = """
        <?xml version="1.0"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
        </container>
        """

    static let package = """
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>The Sample &amp; Its Chapters</dc:title>
            <dc:creator>A. Writer</dc:creator>
            <dc:language>en-GB</dc:language>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="c2" href="text/chapter%202.xhtml" media-type="application/xhtml+xml"/>
            <item id="c1" href="text/chapter1.xhtml" media-type="application/xhtml+xml"/>
            <item id="cover" href="images/cover.jpg" media-type="image/jpeg"/>
            <item id="css" href="style.css" media-type="text/css"/>
          </manifest>
          <spine>
            <itemref idref="cover"/>
            <itemref idref="c1"/>
            <itemref idref="c2"/>
          </spine>
        </package>
        """

    static let chapter1 = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
        <head><title>Chapter One</title><style>p { margin: 0 }</style></head>
        <body>
          <h1>Chapter One</h1>
          <p>It was a bright,   cold day
             in April&nbsp;&mdash; and the clocks were striking <em>thirteen</em>.</p>
          <p>&ldquo;Who&#8217;s there?&rdquo; he said.<br/>Nobody answered.</p>
          <!-- a note to the typesetter -->
          <script>track()</script>
        </body>
        </html>
        """

    static let chapter2 = """
        <html><body><h2>Chapter Two</h2><div><p>The second chapter &amp; the last. AT&T was not there.</p></div>
        <p><img src="map.png" alt="A map of the island"/></p></body></html>
        """

    static var files: [(name: String, text: String)] {
        [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", container),
            ("OEBPS/content.opf", package),
            ("OEBPS/text/chapter1.xhtml", chapter1),
            ("OEBPS/text/chapter 2.xhtml", chapter2),
            ("OEBPS/images/cover.jpg", "not really a picture"),
            ("OEBPS/style.css", "p { margin: 0 }"),
        ]
    }
}

struct MarkupTextTests {
    @Test func aPageOfMarkupBecomesParagraphs() {
        let text = MarkupText.content(of: SampleEPUB.chapter1).text
        #expect(text == """
            Chapter One

            It was a bright, cold day in April — and the clocks were striking thirteen.

            “Who’s there?” he said.
            Nobody answered.
            """)
    }

    @Test func entitiesAreReadAndStrayAmpersandsKept() {
        #expect(MarkupText.decoded("Tom &amp; Jerry &lt;3 &#65;&#x42; &unknown; AT&T &") == "Tom & Jerry <3 AB &unknown; AT&T &")
        #expect(MarkupText.content(of: "<p>caf&eacute; &#xZZ; &#1114112;</p>").text == "café &#xZZ; &#1114112;")
    }

    @Test func picturesGiveTheirDescriptionsAndHiddenPartsNothing() {
        let text = MarkupText.content(of: SampleEPUB.chapter2).text
        #expect(text == "Chapter Two\n\nThe second chapter & the last. AT&T was not there.\n\nA map of the island")
        #expect(MarkupText.content(of: "<head><title>T</title></head><body><style>x</style><svg><text>no</text></svg><p>yes</p></body>").text == "yes")
        #expect(MarkupText.content(of: "<p>a<![CDATA[ <b> ]]>c</p>").text == "a <b> c")
    }

    @Test func markupThatIsNotWellFormedIsStillRead() {
        #expect(MarkupText.content(of: "<p>One<p>Two<br>Three</p><P CLASS=x>Four").text == "One\n\nTwo\nThree\n\nFour")
        #expect(MarkupText.content(of: "plain words < and an open tag").text == "plain words")
        #expect(MarkupText.content(of: "").text == "")
    }

    @Test func furiganaIsKeptBesideItsCharacters() {
        let content = MarkupText.content(of: "<p>吾輩は<ruby>猫<rp>(</rp><rt>ねこ</rt><rp>)</rp></ruby>である。</p><p><ruby>名<rt>な</rt>前<rt>まえ</rt></ruby>はまだ<ruby><rb>無</rb><rt>な</rt></ruby>い。</p>")
        #expect(content.text == "吾輩は猫である。\n\n名前はまだ無い。")
        #expect(content.ruby == [
            RubySpan(location: 3, length: 1, reading: "ねこ"),
            RubySpan(location: 10, length: 1, reading: "な"),
            RubySpan(location: 11, length: 1, reading: "まえ"),
            RubySpan(location: 15, length: 1, reading: "な"),
        ])
    }

    @Test func aQuotedAttributeMayHoldAnAngleBracket() {
        let content = MarkupText.content(of: "<p title=\"A > B\">Hello</p><p data-x='1 > 0' class=\"it's\">吾輩は<ruby>猫<rt>ねこ</rt></ruby></p>")
        #expect(content.text == "Hello\n\n吾輩は猫")
        #expect(content.ruby == [RubySpan(location: 10, length: 1, reading: "ねこ")], "what follows keeps its place")
        #expect(MarkupText.content(of: "<p>cut off <a href=\"x").text == "cut off")
    }

    @Test func anAttributeIsFoundByItsWholeName() {
        #expect(MarkupText.attribute("alt", in: "img data-alt=\"no\" alt='A map' src=\"m.png\"") == "A map")
        #expect(MarkupText.attribute("alt", in: "img src=m.png alt=map /") == "map")
        #expect(MarkupText.attribute("alt", in: "img src=\"m.png\"") == nil)
    }
}

struct PlainTextTests {
    @Test func wrappedLinesAreJoinedWhenBlankLinesSeparateParagraphs() {
        #expect(PlainText.paragraphs("It is a truth\r\nuniversally acknowledged.\r\n\r\nNext\nparagraph.\n") == "It is a truth universally acknowledged.\n\nNext paragraph.")
    }

    @Test func withoutBlankLinesEachLineIsAParagraph() {
        #expect(PlainText.paragraphs("\nFirst paragraph,  all on one line.\nSecond paragraph.\n\n") == "First paragraph, all on one line.\n\nSecond paragraph.")
        #expect(PlainText.paragraphs("") == "")
    }

    @Test func commonEncodingsAreRead() throws {
        #expect(PlainText.decoded(Data("naïve café".utf8)) == "naïve café")
        #expect(PlainText.decoded(Data([0xEF, 0xBB, 0xBF] + Array("with a mark".utf8))) == "with a mark")
        let utf16 = try #require("sixteen bits — yes".data(using: .utf16))
        #expect(PlainText.decoded(utf16) == "sixteen bits — yes")
        let japanese = try #require("吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。".data(using: .shiftJIS))
        #expect(PlainText.decoded(japanese) == "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。")
        #expect(PlainText.decoded(Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 13, 0, 0])) == nil, "a picture is not text")
    }
}

struct EPUBTests {
    @Test func readsTitleAuthorLanguageAndChaptersInReadingOrder() throws {
        let book = try ImportedBook.read(makeZip(SampleEPUB.files), named: "sample.epub")
        #expect(book.title == "The Sample & Its Chapters")
        #expect(book.author == "A. Writer")
        #expect(book.language == "en")
        #expect(EPUB.languageCode("ja") == "ja")
        #expect(EPUB.languageCode("JA_jp") == "ja")
        #expect(EPUB.languageCode("und") == nil)
        #expect(EPUB.languageCode("") == nil)
        #expect(book.content.text.hasPrefix("Chapter One\n\nIt was a bright, cold day"))
        #expect(book.content.text.hasSuffix("Chapter Two\n\nThe second chapter & the last. AT&T was not there.\n\nA map of the island"))
        #expect(book.content.text.contains("Nobody answered.\n\nChapter Two"), "chapters are a paragraph apart, in the spine's order")
        #expect(!book.content.text.contains("not really a picture"))
    }

    @Test func furiganaKeepsItsPlaceAcrossChapters() throws {
        var files = SampleEPUB.files
        files[4].text = "<html><body><p><ruby>猫<rt>ねこ</rt></ruby>である。</p></body></html>"
        let book = try ImportedBook.read(makeZip(files), named: "sample.epub")
        let span = try #require(book.content.ruby.first)
        #expect((book.content.text as NSString).substring(with: NSRange(location: span.location, length: span.length)) == "猫")
        #expect(span.reading == "ねこ")
    }

    @Test func aBookWithoutATitleTakesItsFilesName() throws {
        var files = SampleEPUB.files
        files[2].text = SampleEPUB.package.replacingOccurrences(of: "<dc:title>The Sample &amp; Its Chapters</dc:title>", with: "")
        let book = try ImportedBook.read(makeZip(files), named: "My Book.epub")
        #expect(book.title == "My Book")
    }

    /// Chapters are chosen by what the package says they are, not by what their files are called.
    @Test func aChapterIsReadWhateverItsFileIsCalled() throws {
        var files = SampleEPUB.files
        files[2].text = SampleEPUB.package.replacingOccurrences(of: "text/chapter%202.xhtml", with: "text/two.xht")
        files[4].name = "OEBPS/text/two.xht"
        let book = try ImportedBook.read(makeZip(files), named: "sample.epub")
        #expect(book.content.text.contains("Nobody answered.\n\nChapter Two"))
    }

    /// A book that lists a chapter its file lacks is not opened with a hole in it.
    @Test func aBookMissingAChapterIsRefused() {
        var files = SampleEPUB.files
        files.remove(at: 4)
        #expect(throws: ImportedBook.Failure.incomplete) { try ImportedBook.read(makeZip(files), named: "sample.epub") }
        // Undecodable is missing too.
        files = SampleEPUB.files
        let zip = makeZip(files)
        var broken = [UInt8](zip)
        let marker = Array("<html><body><h2>".utf8)
        let at = (0..<(broken.count - marker.count)).first { Array(broken[$0..<($0 + marker.count)]) == marker }!
        broken[at + 2] = 0
        #expect(throws: ImportedBook.Failure.incomplete) { try ImportedBook.read(Data(broken), named: "sample.epub") }
    }

    /// Chapters that each fit, and together do not, are refused before they are unpacked;
    /// files the book does not list cost nothing.
    @Test func aBookIsHeldToABudgetForAllItsTextTogether() throws {
        let files = SampleEPUB.files + [("OEBPS/extra/unlisted.xhtml", String(repeating: "x", count: 50_000))]
        let listed = SampleEPUB.container.utf8.count + SampleEPUB.package.utf8.count
            + SampleEPUB.chapter1.utf8.count + SampleEPUB.chapter2.utf8.count
        let zip = makeZip(files)
        #expect(try EPUB.read(zip, fallbackTitle: "", budget: listed).author == "A. Writer")
        #expect(throws: ImportedBook.Failure.tooBig) { try EPUB.read(zip, fallbackTitle: "", budget: listed - 1) }
        #expect(throws: ImportedBook.Failure.tooBig) { try EPUB.read(zip, fallbackTitle: "", budget: SampleEPUB.chapter1.utf8.count) }
    }

    @Test func theArchiveIsListedWithoutUnpackingAndFilesAreTakenOneAtATime() throws {
        let archive = try ZipReader.Archive(makeZip(SampleEPUB.files))
        #expect(archive.items.map(\.name) == SampleEPUB.files.map(\.name))
        let item = try #require(archive.item(named: "OEBPS/style.css"))
        #expect(item.size == 15)
        #expect(try archive.data(for: item) == Data("p { margin: 0 }".utf8))
        #expect(archive.item(named: "nothing") == nil)
    }

    @Test func chapterAddressesAreResolvedFromThePackagesFolder() {
        #expect(EPUB.resolved("text/chapter%202.xhtml#start", in: "OEBPS") == "OEBPS/text/chapter 2.xhtml")
        #expect(EPUB.resolved("../shared/a.xhtml", in: "OEBPS/pkg") == "OEBPS/shared/a.xhtml")
        #expect(EPUB.resolved("./a.xhtml", in: "") == "a.xhtml")
    }

    @Test func aProtectedBookIsRefusedButScrambledFontsAreNot() throws {
        func encryption(_ uri: String) -> String {
            "<encryption xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><enc:EncryptedData xmlns:enc=\"http://www.w3.org/2001/04/xmlenc#\"><enc:CipherData><enc:CipherReference URI=\"\(uri)\"/></enc:CipherData></enc:EncryptedData></encryption>"
        }
        let locked = SampleEPUB.files + [("META-INF/encryption.xml", encryption("OEBPS/text/chapter1.xhtml"))]
        #expect(throws: ImportedBook.Failure.protected) { try ImportedBook.read(makeZip(locked), named: "locked.epub") }
        let fonts = SampleEPUB.files + [("META-INF/encryption.xml", encryption("OEBPS/fonts/Body.otf"))]
        #expect(try ImportedBook.read(makeZip(fonts), named: "fonts.epub").author == "A. Writer")
    }

    @Test func filesThatAreNotBooksAreRefused() {
        #expect(throws: ImportedBook.Failure.unreadable) { try ImportedBook.read(Data("not a zip at all".utf8), named: "broken.epub") }
        #expect(throws: ImportedBook.Failure.unreadable) {
            try ImportedBook.read(makeZip([("readme.txt", "an archive, but no book")]), named: "archive.zip")
        }
        #expect(throws: ImportedBook.Failure.unreadable) { try ImportedBook.read(Data([0x89, 0x50, 0, 0, 1, 2]), named: "picture.txt") }
        #expect(throws: ImportedBook.Failure.empty) { try ImportedBook.read(Data(" \n\n ".utf8), named: "blank.txt") }
        var files = SampleEPUB.files
        files[3].text = "<html><body></body></html>"
        files[4].text = "<html><body><script>x</script></body></html>"
        #expect(throws: ImportedBook.Failure.empty) { try ImportedBook.read(makeZip(files), named: "empty.epub") }
    }

    @Test func aTextFileIsNamedAfterItsFileAndTheSameTextIsTheSameBook() throws {
        let book = try ImportedBook.read(Data("One line.\nAnother line.".utf8), named: "Notes from a Journey.txt")
        #expect(book.title == "Notes from a Journey")
        #expect(book.author == "")
        #expect(book.content.text == "One line.\n\nAnother line.")
        let again = try ImportedBook.read(Data("One line.\r\nAnother line.\r\n".utf8), named: "renamed.txt")
        #expect(again.id == book.id, "the id comes from the text, so two devices agree on it")
        #expect(book.id.hasPrefix("file-") && book.id.count == 21)
        #expect(try ImportedBook.read(Data("Different.".utf8), named: "x.txt").id != book.id)
    }
}

/// A book from a file in the library: read like any other, and the same book on every device.
@MainActor
struct ImportedLibraryTests {
    static let text = (1...40).map { "Paragraph \($0) of a book of my own, long enough to fill a few pages of the reader." }.joined(separator: "\n")

    func device(sync: LocalKeyValueSync) -> LibraryStore {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return LibraryStore(
            catalog: StubCatalog(failsDownloads: true), sync: sync, defaults: defaults,
            directory: URL.temporaryDirectory.appending(path: name))
    }

    @Test func aFileBecomesABookInTheLibrary() async throws {
        let library = device(sync: LocalKeyValueSync())
        let imported = try ImportedBook.read(Data(Self.text.utf8), named: "My Own Book.txt")
        let id = try library.add(imported, fileName: "My Own Book.txt")
        let book = try #require(library.book(id: id))
        #expect(book.title == "My Own Book")
        #expect(book.source == .file("My Own Book.txt"))
        #expect(book.source.isFile && book.source.url == nil)
        #expect(book.length == imported.content.text.utf16.count)
        #expect(library.hasText(for: book))
        #expect(try await library.text(for: book) == imported.content.text)

        // The same reader as any other book: pages, a cursor, a saved place.
        let model = ReaderModel(bookID: id, library: library)
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 340, height: 620), pagesPerSpread: 1)
        await model.load()
        #expect(model.state == .ready)
        #expect(model.language == "en")
        try #require(model.pages.count > 1)
        model.turn(by: 1)
        #expect(library.book(id: id)?.position == model.pages[1].lowerBound)
    }

    @Test func anEPUBKeepsItsFuriganaAndLanguage() async throws {
        var files = SampleEPUB.files
        files[2].text = SampleEPUB.package.replacingOccurrences(of: "en-GB", with: "ja")
        files[3].text = "<html><body><p>吾輩は<ruby>猫<rt>ねこ</rt></ruby>である。名前はまだ無い。</p></body></html>"
        let library = device(sync: LocalKeyValueSync())
        let id = try library.add(try ImportedBook.read(makeZip(files), named: "neko.epub"), fileName: "neko.epub")
        let book = try #require(library.book(id: id))
        #expect(book.language == "ja")
        #expect(book.author == "A. Writer")
        let content = try await library.content(for: book)
        #expect(content.ruby.first == RubySpan(location: 3, length: 1, reading: "ねこ"))
    }

    @Test func openingTheSameFileAgainChangesNothing() throws {
        let library = device(sync: LocalKeyValueSync())
        let imported = try ImportedBook.read(Data(Self.text.utf8), named: "a.txt")
        let id = try library.add(imported, fileName: "a.txt")
        library.setPosition(500, for: id)
        #expect(try library.add(imported, fileName: "copy of a.txt") == id)
        #expect(library.books.count == 1)
        #expect(library.book(id: id)?.position == 500, "the place is kept")
        #expect(library.book(id: id)?.source == .file("a.txt"))
    }

    /// The record and the place sync; the text does not. Opening the same file on the
    /// second device supplies it, and reading carries on from the synced place.
    @Test func aFileBookReachesASecondDeviceWithoutItsTextUntilTheFileIsOpenedThere() async throws {
        let sync = LocalKeyValueSync()
        let phone = device(sync: sync)
        let imported = try ImportedBook.read(Data(Self.text.utf8), named: "a.txt")
        let id = try phone.add(imported, fileName: "a.txt")
        phone.setPosition(700, for: id)

        let tablet = device(sync: sync)
        let arrived = try #require(tablet.book(id: id))
        #expect(arrived.position == 700)
        #expect(!tablet.hasText(for: arrived))
        await #expect(throws: CatalogError.textUnavailable) { try await tablet.text(for: arrived) }
        let model = ReaderModel(bookID: id, library: tablet)
        await model.load()
        #expect(model.state == .failed, "the reader says the file is not here")

        #expect(tablet.textRevisions[id] == nil)
        #expect(try tablet.add(imported, fileName: "a (1).txt") == id)
        #expect(tablet.textRevisions[id] == 1, "the reader showing the book is told its text has come")
        // The same reader, still showing the book, opens it at the synced place.
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 340, height: 620), pagesPerSpread: 1)
        await model.load()
        #expect(model.state == .ready)
        try #require(model.pages.count > 1)
        #expect(model.rangeOnScreen?.contains(700) == true)
        #expect(tablet.books.count == 1)
        #expect(tablet.book(id: id)?.position == 700)
        #expect(try await tablet.text(for: arrived) == imported.content.text)
    }

    /// Both devices opened the file before hearing of each other, under different names.
    /// It is one book, and neither loses its text when the records meet.
    @Test func theSameFileOpenedOnTwoDevicesUnderTwoNamesIsOneBook() throws {
        let imported = try ImportedBook.read(Data(Self.text.utf8), named: "a.txt")
        let phoneSync = LocalKeyValueSync()
        let phone = device(sync: phoneSync)
        let id = try phone.add(imported, fileName: "a.txt")
        let tabletSync = LocalKeyValueSync()
        let tablet = device(sync: tabletSync)
        try tablet.add(imported, fileName: "Download (2).txt")
        tablet.setPosition(900, for: id)

        // The tablet's later record reaches the phone.
        for (key, data) in tabletSync.allRecords() { phoneSync.set(data, forKey: key) }
        phone.mergeFromSync()
        let book = try #require(phone.book(id: id))
        #expect(phone.books.count == 1)
        #expect(book.position == 900)
        #expect(phone.hasText(for: book), "the phone's own copy of the text stays")
    }

    @Test func removingAFileBookRemovesItsText() throws {
        let library = device(sync: LocalKeyValueSync())
        let id = try library.add(try ImportedBook.read(Data(Self.text.utf8), named: "a.txt"), fileName: "a.txt")
        let book = try #require(library.book(id: id))
        library.remove(book)
        #expect(library.books.isEmpty)
        #expect(!library.hasText(for: book))
    }

    @Test func recordsOfFileBooksSurviveEncoding() throws {
        let book = Book(id: "file-1", title: "T", author: "", source: .file("t.epub"), addedAt: .now, updatedAt: .now)
        let decoded = try JSONDecoder().decode(Book.self, from: JSONEncoder().encode(book))
        #expect(decoded.source == .file("t.epub"))
        #expect(TextSource.file("t.epub").name == "Your file")
    }
}
