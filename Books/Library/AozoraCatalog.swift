import Foundation

/// One work in Aozora Bunko's catalogue.
struct AozoraWork: Codable, Hashable, Sendable {
    /// Aozora's number for the work, such as `000092`.
    var id: String
    var title: String
    /// The title in hiragana.
    var titleReading: String
    var subtitle: String
    var authors: [AozoraPerson]
    var translators: [AozoraPerson]
    /// The year the work first appeared, where the catalogue says.
    var year: Int?
    /// Which characters and kana spelling the edition uses, such as 新字新仮名: modern
    /// characters, modern spelling.
    var orthography: String
    /// The library classification, such as `NDC 913`.
    var classification: String
    /// The zipped text file's path on aozora.gr.jp.
    var textPath: String

    var entry: CatalogEntry {
        let names = authors.map(\.name)
        let translated = translators.isEmpty ? "" : "（\(translators.map(\.name).joined(separator: "、"))訳）"
        let latin = authors.map(\.latinName).filter { !$0.isEmpty }.joined(separator: ", ")
        return CatalogEntry(
            id: "aozora-\(id)",
            title: subtitle.isEmpty ? title : "\(title)　\(subtitle)",
            author: names.joined(separator: "、") + translated,
            year: year, coverID: nil, sources: [.aozora(textPath)],
            authors: names, subjects: subjects, languages: ["jpn"],
            detail: [latin, orthography].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    /// Subjects in the catalog's words, from the library classification, so the search's
    /// subject filters find Japanese books too.
    var subjects: [String] {
        var subjects: [String] = []
        let code = classification.replacingOccurrences(of: "NDC", with: "").trimmingCharacters(in: .whitespaces)
        if code.hasPrefix("K") { subjects.append("Children's stories") }
        let number = code.drop { !$0.isNumber }.prefix(3)
        switch number {
        case "913": subjects.append("Fiction")
        case "911": subjects.append("Poetry")
        case "912": subjects.append("Drama")
        case "914": subjects.append("Essays")
        case "915": subjects.append("Diaries")
        default:
            if number.hasPrefix("9"), !number.hasPrefix("91") { subjects.append("Translations") }
        }
        return subjects
    }
}

struct AozoraPerson: Codable, Hashable, Sendable {
    var familyName: String
    var givenName: String
    var familyReading: String
    var givenReading: String
    var familyLatin: String
    var givenLatin: String

    /// The name as it is written in Japan: family name first, and for a name in katakana,
    /// which is a foreign one, the given name first with a dot between.
    var name: String {
        guard !givenName.isEmpty else { return familyName }
        guard !familyName.isEmpty else { return givenName }
        let isForeign = familyName.unicodeScalars.allSatisfy { (0x30A0...0x30FF).contains($0.value) }
        return isForeign ? "\(givenName)・\(familyName)" : familyName + givenName
    }

    /// The name in Latin letters, family name first as the catalogue gives Japanese names.
    var latinName: String {
        [familyLatin, givenLatin].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

enum AozoraError: Error, Equatable {
    /// The catalogue could not be downloaded and there is no saved copy.
    case catalogueUnavailable
}

/// Aozora Bunko, the volunteer library of Japanese books out of copyright. Its catalogue
/// is one file, published as a zipped spreadsheet; it is downloaded once, kept on the
/// device and searched there, so searching works in kanji, kana or Latin letters and
/// needs the network only to refresh the list and to download a book.
actor AozoraCatalog {
    static let catalogueURL = URL(string: "https://www.aozora.gr.jp/index_pages/list_person_all_extended_utf8.zip")!
    /// How long a saved catalogue is used before a newer one is fetched. Aozora adds a
    /// few works a day; a month-old list still finds nearly everything.
    static let refreshInterval: TimeInterval = 30 * 24 * 60 * 60

    private let fetch: @Sendable (URL) async throws -> Data
    private let directory: URL
    private let now: @Sendable () -> Date

    private var works: [AozoraWork]?
    /// What each work is matched on, in step with `works`.
    private var keys: [SearchKey] = []
    private var loading: Task<Saved, any Error>?

    /// - Parameters:
    ///   - fetch: Downloads a file. Tests pass saved files.
    ///   - directory: Where the catalogue is kept between launches.
    init(
        fetch: @escaping @Sendable (URL) async throws -> Data = AozoraCatalog.download,
        directory: URL = URL.cachesDirectory.appending(path: "Aozora"),
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.fetch = fetch
        self.directory = directory
        self.now = now
    }

    static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    // MARK: - Search

    func search(_ query: CatalogQuery) async throws -> CatalogPage {
        try await search(query, offset: (query.page - 1) * CatalogQuery.pageSize, limit: CatalogQuery.pageSize)
    }

    /// The matches from one place in the results on, for merging with another catalog's.
    func search(_ query: CatalogQuery, offset: Int, limit: Int) async throws -> CatalogPage {
        let works = try await catalogue()
        let found = Self.matches(for: query, in: works, keys: keys)
        let page = found.dropFirst(max(offset, 0)).prefix(limit)
        return CatalogPage(entries: page.map { works[$0].entry }, total: found.count)
    }

    /// The indexes of the works a query finds, best first.
    static func matches(for query: CatalogQuery, in works: [AozoraWork], keys: [SearchKey]) -> [Int] {
        let terms = SearchKey.terms(in: query.trimmedText)
        // With nothing typed, a subject or the like has to choose the books.
        guard !terms.isEmpty || query.filters.contains(where: { !$0.isExcluded }) else { return [] }
        var scored: [(index: Int, score: Int)] = []
        for index in works.indices {
            guard let score = keys[index].score(for: terms) else { continue }
            if !query.filters.isEmpty {
                let entry = works[index].entry
                guard query.filters.allSatisfy({ $0.isExcluded != entry.matches($0.filter) }) else { continue }
            }
            scored.append((index, score))
        }
        func inOrder(_ a: (index: Int, score: Int), _ b: (index: Int, score: Int)) -> Bool {
            let (first, second) = (works[a.index], works[b.index])
            switch query.sort {
            case .oldest where first.year != second.year:
                return (first.year ?? .max) < (second.year ?? .max)
            case .newest where first.year != second.year:
                return (first.year ?? .min) > (second.year ?? .min)
            case .title where first.titleReading != second.titleReading:
                return first.titleReading < second.titleReading
            default:
                break
            }
            if a.score != b.score { return a.score > b.score }
            // Of two editions of a work, the one in modern characters and spelling first.
            let modern = (first.orthography == "新字新仮名", second.orthography == "新字新仮名")
            if modern.0 != modern.1 { return modern.0 }
            if first.titleReading != second.titleReading { return first.titleReading < second.titleReading }
            return first.id < second.id
        }
        return scored.sorted(by: inOrder).map(\.index)
    }

    // MARK: - Text

    /// Downloads a work and takes out Aozora's markup.
    func content(path: String) async throws -> BookContent {
        guard let url = TextSource.aozora(path).url else { throw CatalogError.textUnavailable }
        let archive: Data
        do {
            archive = try await fetch(url)
        } catch let error where Self.isCancellation(error) {
            throw error
        } catch {
            throw CatalogError.textUnavailable
        }
        guard let file = try? ZipReader.entries(in: archive).first(where: { $0.name.lowercased().hasSuffix(".txt") }),
              let raw = AozoraText.decode(file.data) else { throw CatalogError.textUnavailable }
        let content = AozoraText.parse(raw)
        guard Self.isReadable(content.text) else { throw CatalogError.textUnavailable }
        return content
    }

    /// True when a download holds a work to read. Japanese has no spaces to count words
    /// by, and a poem is short, so a few characters are enough.
    static func isReadable(_ text: String) -> Bool {
        text.unicodeScalars.lazy.filter { JapaneseText.isJapanese($0) }.prefix(20).count >= 20
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    // MARK: - Catalogue

    /// The catalogue: from memory, else the saved copy while it is fresh, else a new
    /// download. When the download fails an old saved copy is better than nothing.
    func catalogue() async throws -> [AozoraWork] {
        if let works, !isDueForRefresh { return works }
        // Searches that arrive while the catalogue is loading share the one load.
        let task = loading ?? Task { try await load() }
        if loading == nil { lastAttempt = now() }
        loading = task
        do {
            let loaded = try await task.value
            if loading == task { loading = nil }
            if works == nil || loaded.savedAt != savedAt {
                works = loaded.works
                keys = loaded.works.map(SearchKey.init)
                savedAt = loaded.savedAt
            }
            return loaded.works
        } catch {
            if loading == task { loading = nil }
            // A refresh that fails leaves the catalogue in hand in use.
            if let works, !Self.isCancellation(error) { return works }
            throw error
        }
    }

    /// When the catalogue in memory was downloaded: earlier than it was loaded, when an
    /// old saved copy had to do because a newer one could not be fetched.
    private var savedAt: Date?
    /// When a load was last started, so a failed refresh is not tried on every search.
    private var lastAttempt: Date?
    /// How long after a failed refresh the next is tried.
    static let retryInterval: TimeInterval = 5 * 60

    /// True when the catalogue in memory is past its time and a refresh has not just
    /// been tried: an old copy used offline is replaced once the network is back,
    /// without waiting for the next launch.
    private var isDueForRefresh: Bool {
        guard let savedAt, now().timeIntervalSince(savedAt) >= Self.refreshInterval else { return false }
        guard let lastAttempt else { return true }
        return now().timeIntervalSince(lastAttempt) >= Self.retryInterval
    }

    private var cacheURL: URL { directory.appending(path: "catalogue.json") }

    private struct Saved: Codable {
        var savedAt: Date
        var works: [AozoraWork]
    }

    private func load() async throws -> Saved {
        let saved = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        if let saved, now().timeIntervalSince(saved.savedAt) < Self.refreshInterval, !saved.works.isEmpty {
            return saved
        }
        do {
            let archive = try await fetch(Self.catalogueURL)
            guard let file = try ZipReader.entries(in: archive).first(where: { $0.name.lowercased().hasSuffix(".csv") }) else {
                throw AozoraError.catalogueUnavailable
            }
            let works = Self.works(fromCatalogue: file.data)
            guard !works.isEmpty else { throw AozoraError.catalogueUnavailable }
            let fresh = Saved(savedAt: now(), works: works)
            // Saving is a convenience: without it the catalogue is downloaded again next launch.
            if let data = try? JSONEncoder().encode(fresh) {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: cacheURL, options: .atomic)
            }
            return fresh
        } catch let error where Self.isCancellation(error) {
            throw error
        } catch {
            // Kept with the time it was downloaded, so it is known to be old.
            if let saved, !saved.works.isEmpty { return saved }
            throw AozoraError.catalogueUnavailable
        }
    }

    /// Reads Aozora's catalogue file: one row for each person's part in each work. Kept are
    /// works out of copyright (著作権なし) whose text file is on Aozora's own site.
    static func works(fromCatalogue data: Data) -> [AozoraWork] {
        let rows = CSV.rows(in: data)
        guard let header = rows.first else { return [] }
        var columns: [String: Int] = [:]
        for (index, name) in header.enumerated() {
            columns[name.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))] = index
        }
        func column(_ name: String) -> Int? { columns[name] }
        guard let id = column("作品ID"), let title = column("作品名"), let copyright = column("作品著作権フラグ"),
              let textURL = column("テキストファイルURL"), let role = column("役割フラグ"),
              let family = column("姓"), let given = column("名") else { return [] }

        var works: [AozoraWork] = []
        var indexByID: [String: Int] = [:]
        let prefix = "https://www.aozora.gr.jp/"
        for row in rows.dropFirst() where row.count > max(id, title, copyright, textURL, role, family, given) {
            func field(_ name: String) -> String { column(name).flatMap { $0 < row.count ? row[$0] : nil } ?? "" }
            guard row[copyright] == "なし" else { continue }
            let url = row[textURL]
            guard url.hasPrefix(prefix + "cards/"), url.lowercased().hasSuffix(".zip") else { continue }

            let person = AozoraPerson(
                familyName: row[family], givenName: row[given],
                familyReading: field("姓読み"), givenReading: field("名読み"),
                familyLatin: field("姓ローマ字"), givenLatin: field("名ローマ字"))
            let index: Int
            if let known = indexByID[row[id]] {
                index = known
            } else {
                index = works.count
                indexByID[row[id]] = index
                works.append(AozoraWork(
                    id: row[id], title: row[title], titleReading: field("作品名読み"), subtitle: field("副題"),
                    authors: [], translators: [], year: year(in: field("初出")),
                    orthography: field("文字遣い種別"), classification: field("分類番号"),
                    textPath: String(url.dropFirst(prefix.count))))
            }
            if row[role] == "翻訳者" {
                works[index].translators.append(person)
            } else {
                works[index].authors.append(person)
            }
        }
        return works
    }

    /// The first year named in a note of where a work first appeared, such as
    /// 「赤い鳥」1918（大正7）年7月.
    static func year(in note: String) -> Int? {
        note.firstMatch(of: #/(1[5-9]\d\d|20\d\d)/#).flatMap { Int($0.1) }
    }
}

/// What a work is matched on: its title, the title's reading, and its people's names in
/// kanji, kana and Latin letters, all folded so that spelling differences do not matter.
struct SearchKey: Sendable {
    let title: String
    let reading: String
    let subtitle: String
    let people: [String]

    init(_ work: AozoraWork) {
        title = Self.folded(work.title)
        reading = Self.folded(work.titleReading)
        subtitle = Self.folded(work.subtitle)
        people = (work.authors + work.translators).flatMap { person in
            [
                person.familyName + person.givenName,
                person.givenName + person.familyName,
                person.familyReading + person.givenReading,
                person.familyLatin + person.givenLatin,
                person.givenLatin + person.familyLatin
            ].map(Self.folded).filter { !$0.isEmpty }
        }
    }

    /// The words of a search, each with its spelling in hiragana when typed in Latin
    /// letters, so "kokoro" finds こころ.
    static func terms(in text: String) -> [[String]] {
        text.split(whereSeparator: \.isWhitespace).compactMap { word in
            let term = folded(String(word))
            guard !term.isEmpty else { return nil }
            var spellings = [term]
            if term.unicodeScalars.allSatisfy(\.isASCII),
               let kana = term.applyingTransform(.latinToHiragana, reverse: false), kana != term,
               kana.unicodeScalars.allSatisfy({ (0x3041...0x309F).contains($0.value) || $0.value == 0x30FC }) {
                spellings.append(kana)
            }
            return spellings
        }
    }

    /// How well the work matches every word of a search, or `nil` when a word is missing.
    /// A title that is the word scores highest, then a person whose name it is, so an
    /// author's own works come before works about them.
    func score(for terms: [[String]]) -> Int? {
        var total = 0
        for spellings in terms {
            var best = 0
            for term in spellings {
                best = max(best, Self.score(term, in: title, exact: 100, prefix: 60, part: 40))
                best = max(best, Self.score(term, in: reading, exact: 90, prefix: 50, part: 30))
                best = max(best, Self.score(term, in: subtitle, exact: 25, prefix: 20, part: 15))
                for person in people {
                    best = max(best, Self.score(term, in: person, exact: 70, prefix: 35, part: 20))
                }
            }
            guard best > 0 else { return nil }
            total += best
        }
        return total
    }

    private static func score(_ term: String, in field: String, exact: Int, prefix: Int, part: Int) -> Int {
        guard !field.isEmpty, field.contains(term) else { return 0 }
        if field == term { return exact }
        return field.hasPrefix(term) ? prefix : part
    }

    /// Text reduced to what a search should compare: no spaces or dots between names,
    /// lower case, katakana as hiragana, half and full width alike, and older forms of
    /// common name characters as the modern forms the catalogue files them under.
    static func folded(_ text: String) -> String {
        let plain = text.precomposedStringWithCompatibilityMapping.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
        let kana = plain.applyingTransform(.hiraganaToKatakana, reverse: true) ?? plain
        var folded = String.UnicodeScalarView()
        for scalar in kana.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "・" || scalar == "=" || scalar == "＝" { continue }
            folded.append(variants[scalar] ?? scalar)
        }
        return String(folded)
    }

    /// Older character forms readers type in names, and the forms the catalogue uses.
    static let variants: [Unicode.Scalar: Unicode.Scalar] = {
        let pairs = "龍竜澤沢國国邊辺邉辺齋斎齊斉廣広濱浜藝芸學学鷗鴎條条萬万與与嶋島嶌島髙高﨑崎德徳惠恵壽寿眞真榮栄實実彌弥禮礼靜静澁渋瀧滝櫻桜豐豊淺浅鐵鉄傳伝圓円兒児聲声戀恋繪絵舊旧體体氣気龜亀假仮會会壯壮莊荘藏蔵瀨瀬顯顕"
        var map: [Unicode.Scalar: Unicode.Scalar] = [:]
        let scalars = Array(pairs.unicodeScalars)
        for index in stride(from: 0, to: scalars.count - 1, by: 2) {
            map[scalars[index]] = scalars[index + 1]
        }
        return map
    }()
}

/// Reads comma-separated text in which a field may be in double quotes.
enum CSV {
    static func rows(in data: Data) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field: [UInt8] = []
        var quoted = false
        let bytes = [UInt8](data)
        var index = 0
        func endField() {
            row.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
        }
        while index < bytes.count {
            let byte = bytes[index]
            if quoted {
                if byte == 0x22 {
                    if index + 1 < bytes.count, bytes[index + 1] == 0x22 {
                        field.append(byte)
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(byte)
                }
            } else {
                switch byte {
                case 0x22: quoted = true
                case 0x2C: endField()
                case 0x0A:
                    endField()
                    rows.append(row)
                    row = []
                case 0x0D: break
                default: field.append(byte)
                }
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty {
            endField()
            rows.append(row)
        }
        return rows
    }
}

extension CatalogEntry {
    /// True when the entry has what a filter asks for.
    func matches(_ filter: CatalogFilter) -> Bool {
        switch filter {
        case .subject(let subject): subjects.contains { $0.caseInsensitiveCompare(subject) == .orderedSame }
        case .author(let author): authors.contains(author)
        case .language(let code): languages.contains(code)
        case .era(let era): year.map(era.contains) ?? false
        }
    }
}
