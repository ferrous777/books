import Foundation

/// Furigana for a run of a book's text: the small reading printed beside the characters
/// it belongs to. The reading is kept apart from the text, so the text reads, counts and
/// is spoken as written, and the reader can show the readings or leave them out.
struct RubySpan: Codable, Hashable, Sendable {
    /// Where the base characters start, as a UTF-16 offset in the text.
    var location: Int
    /// How many UTF-16 units the base characters take.
    var length: Int
    var reading: String

    var range: Range<Int> { location..<(location + length) }

    /// The mark Aozora's emphasis dots are kept as: one beside each character.
    static let emphasisMark = "﹅"

    var isEmphasis: Bool { reading == Self.emphasisMark }

    private enum CodingKeys: String, CodingKey {
        case location = "l"
        case length = "n"
        case reading = "r"
    }
}

/// A book ready to read: its text, and the furigana that goes with it.
struct BookContent: Equatable, Sendable {
    var text: String
    /// In order of place, never overlapping. Empty for books without furigana.
    var ruby: [RubySpan] = []
}

/// Turns an Aozora Bunko text file into text for reading.
///
/// Aozora's files are plain text with their own markup: `漢字《かんじ》` gives a reading,
/// `｜` marks where the characters a reading belongs to begin when that is not plain,
/// `［＃…］` holds the transcriber's notes (layout, emphasis, characters outside the old
/// character set), and each file opens with a title block and a key to the markup and
/// closes with notes on the edition transcribed.
enum AozoraText {
    /// The file's text, from Shift_JIS as nearly all Aozora files are, or UTF-8.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        // Microsoft's Shift_JIS has the maker-specific characters some files use.
        let windows = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
        return String(data: data, encoding: .shiftJIS)
            ?? String(data: data, encoding: windows)
            ?? String(data: data, encoding: .utf8)
    }

    /// The work itself, without the title block, the key to the markup or the edition
    /// notes, and with the markup taken out: readings become `ruby`, emphasis dots become
    /// marks beside each character, simple indents are applied and other notes dropped.
    ///
    /// Each line of the file is a paragraph. Paragraphs are separated by a blank line, as
    /// in every book in the app; a blank line in the file, as between scenes, is kept as
    /// a second one.
    static func parse(_ raw: String) -> BookContent {
        let lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let body = lines[bodyRange(of: lines)]

        var text = ""
        var length = 0
        var ruby: [RubySpan] = []
        var blockIndent = 0
        var blankBefore = false
        for source in body {
            let line = Self.line(source, blockIndent: &blockIndent)
            guard !line.text.allSatisfy(\.isWhitespace) else {
                blankBefore = true
                continue
            }
            if !text.isEmpty {
                let separator = blankBefore ? "\n\n\n\n" : "\n\n"
                text += separator
                length += separator.utf16.count
            }
            blankBefore = false
            ruby += line.ruby.map { RubySpan(location: $0.location + length, length: $0.length, reading: $0.reading) }
            text += line.text
            length += line.text.utf16.count
        }
        return BookContent(text: text, ruby: ruby)
    }

    // MARK: - Header and footer

    /// The lines of the work itself.
    static func bodyRange(of lines: [String]) -> Range<Int> {
        func isRule(_ line: String) -> Bool {
            line.count >= 20 && line.allSatisfy { $0 == "-" }
        }
        // The key to the markup sits between two rules, after the title and author.
        let rules = lines.prefix(120).indices.filter { isRule(lines[$0]) }
        var start = 0
        if rules.count >= 2 {
            start = rules[1] + 1
        } else if let blank = lines.prefix(12).firstIndex(where: { $0.allSatisfy(\.isWhitespace) }) {
            // No key: the title block ends at the first blank line.
            start = blank + 1
        }
        // The edition notes begin "底本：" and run to the end of the file.
        var end = lines.count
        if let notes = lines.lastIndex(where: { $0.hasPrefix("底本：") || $0.hasPrefix("底本:") }), notes > start {
            end = notes
        }
        return start..<max(end, start)
    }

    // MARK: - One line

    /// One line of the file with its markup taken out.
    /// - Parameter blockIndent: The indent a `［＃ここから２字下げ］` note set for the lines
    ///   that follow, until `［＃ここで字下げ終わり］`.
    static func line(_ source: String, blockIndent: inout Int) -> (text: String, ruby: [RubySpan]) {
        let characters = Array(replacingGaiji(in: source))
        var out: [Character] = []
        // Readings and emphasis, as ranges of `out`.
        var marks: [(range: Range<Int>, reading: String)] = []
        var baseStart: Int?
        var lineIndent = 0
        var index = 0

        while index < characters.count {
            let character = characters[index]
            switch character {
            case "｜":
                baseStart = out.count
                index += 1
            case "《":
                guard let close = characters[index...].firstIndex(of: "》") else {
                    out.append(character)
                    index += 1
                    continue
                }
                let reading = String(characters[(index + 1)..<close])
                // A reading never reaches back over characters that already have one, as in
                // 瓜実《うりざね》顔《がお》.
                let readTo = marks.last { !RubySpan(location: 0, length: 0, reading: $0.reading).isEmphasis }?.range.upperBound ?? 0
                let start = baseStart ?? max(Self.baseStart(in: out), readTo)
                if start < out.count, !reading.isEmpty {
                    marks.append((start..<out.count, reading))
                } else {
                    // Brackets with nothing to read: they are the text's own.
                    out.append(contentsOf: characters[index...close])
                }
                baseStart = nil
                index = close + 1
            case "［" where index + 1 < characters.count && characters[index + 1] == "＃":
                guard let close = characters[index...].firstIndex(of: "］") else {
                    out.append(character)
                    index += 1
                    continue
                }
                let note = String(characters[(index + 2)..<close])
                if let indent = Self.indent(in: note) {
                    if indent.isBlock {
                        blockIndent = indent.count
                    } else if out.isEmpty {
                        lineIndent = indent.count
                    }
                } else if note.contains("字下げ終わり") {
                    blockIndent = 0
                } else if let target = Self.emphasisTarget(in: note) {
                    let target = Array(target)
                    if let found = Self.lastRange(of: target, in: out) {
                        for place in found where !marks.contains(where: { $0.range.contains(place) }) {
                            marks.append((place..<(place + 1), RubySpan.emphasisMark))
                        }
                    }
                }
                index = close + 1
            default:
                out.append(character)
                index += 1
            }
        }

        // Indents are full-width spaces, as the rest of the file indents its paragraphs.
        let indent = out.contains(where: { !$0.isWhitespace }) ? min(max(lineIndent, blockIndent), 12) : 0
        let prefix = String(repeating: "　", count: indent)
        var offsets = [prefix.utf16.count]
        offsets.reserveCapacity(out.count + 1)
        for character in out {
            offsets.append(offsets[offsets.count - 1] + character.utf16.count)
        }
        let ruby = marks
            .map { RubySpan(location: offsets[$0.range.lowerBound], length: offsets[$0.range.upperBound] - offsets[$0.range.lowerBound], reading: $0.reading) }
            .sorted { $0.location < $1.location }
        return (prefix + String(out), ruby)
    }

    /// Where the characters a reading belongs to begin, when no `｜` says: the run of
    /// characters of one kind that the text ends with, which for nearly every reading is
    /// a run of kanji.
    static func baseStart(in text: [Character]) -> Int {
        guard let last = text.last else { return 0 }
        let kind = Kind(last)
        guard kind != .other else { return text.count - 1 }
        var start = text.count
        while start > 0, Kind(text[start - 1]) == kind { start -= 1 }
        return start
    }

    private enum Kind {
        case kanji, hiragana, katakana, latin, other

        init(_ character: Character) {
            guard let scalar = character.unicodeScalars.first else {
                self = .other
                return
            }
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x323AF,
                 0x3005, 0x3006, 0x3007, 0x30F5, 0x30F6, 0x4EDD: // 々〆〇ヵヶ仝 read with the kanji beside them
                self = .kanji
            case 0x3041...0x309F: self = .hiragana
            case 0x30A0...0x30FF: self = .katakana
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A:
                self = .latin
            default: self = .other
            }
        }
    }

    // MARK: - Notes

    /// An indent note: `３字下げ` for one line, `ここから３字下げ` for the lines that follow.
    static func indent(in note: String) -> (count: Int, isBlock: Bool)? {
        var rest = Substring(note)
        let isBlock = rest.hasPrefix("ここから")
        if isBlock { rest = rest.dropFirst(4) }
        if rest.hasPrefix("改行") { rest = rest.dropFirst(2) }
        let digits = rest.prefix { $0.isNumber }
        guard !digits.isEmpty, rest.dropFirst(digits.count).hasPrefix("字下げ"),
              let count = Int(String(digits).applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? "") else { return nil }
        return (count, isBlock)
    }

    /// The words an emphasis note puts dots beside: `「ここ」に傍点`, and its variants with
    /// other marks. Lines under words are not kept.
    static func emphasisTarget(in note: String) -> String? {
        guard note.hasPrefix("「"), note.contains("傍点"), let close = note.range(of: "」に", options: .backwards) else {
            return nil
        }
        let target = String(note[note.index(after: note.startIndex)..<close.lowerBound])
        return target.isEmpty ? nil : target
    }

    private static func lastRange(of target: [Character], in text: [Character]) -> Range<Int>? {
        guard !target.isEmpty, target.count <= text.count else { return nil }
        var start = text.count - target.count
        while start >= 0 {
            if Array(text[start..<(start + target.count)]) == target { return start..<(start + target.count) }
            start -= 1
        }
        return nil
    }

    // MARK: - Characters outside the old character set

    /// Replaces each note standing for a character the file's character set lacks, such
    /// as `※［＃「特のへん＋廴＋聿」、第3水準1-87-71］`, with the character. A note that gives
    /// no code for its character leaves 〓, the printers' mark for a missing one.
    static func replacingGaiji(in line: String) -> String {
        guard line.contains("※［＃") else { return line }
        var result = ""
        var rest = Substring(line)
        while let open = rest.range(of: "※［＃") {
            result += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].firstIndex(of: "］") else {
                rest = rest[open.lowerBound...]
                break
            }
            result += gaiji(String(rest[open.upperBound..<close])) ?? "〓"
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }

    /// The character a note describes, from its Unicode code point or its place in
    /// JIS X 0213 (plane-row-cell), whichever the note gives.
    static func gaiji(_ note: String) -> String? {
        if let match = note.firstMatch(of: #/U\+([0-9A-Fa-f]{4,6})/#),
           let value = UInt32(match.1, radix: 16), let scalar = Unicode.Scalar(value) {
            return String(Character(scalar))
        }
        if let match = note.firstMatch(of: #/([12])-(\d{1,2})-(\d{1,2})/#),
           let plane = Int(match.1), let row = Int(match.2), let cell = Int(match.3) {
            return jisX0213(plane: plane, row: row, cell: cell)
        }
        return nil
    }

    /// The character at a place in JIS X 0213, from the table bundled with the app. (iOS
    /// cannot decode JIS X 0213 itself; `tools/jisx0213` makes the table on a Mac.)
    static func jisX0213(plane: Int, row: Int, cell: Int) -> String? {
        jisX0213Table["\(plane)-\(row)-\(cell)"]
    }

    /// Every place in JIS X 0213 outside JIS X 0208's kanji, as "plane-row-cell".
    static let jisX0213Table: [String: String] = {
        guard let url = Bundle.main.url(forResource: "jisx0213", withExtension: "tsv"),
              let table = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var characters: [String: String] = [:]
        for line in table.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 1)
            if fields.count == 2 { characters[String(fields[0])] = String(fields[1]) }
        }
        return characters
    }()
}
