import Foundation

/// Turns a page of HTML, as the chapters of an EPUB are, into the plain text the reader
/// sets: paragraphs separated by a blank line, with the furigana of `<ruby>` kept beside it.
///
/// It is a scanner, not an XML parser: books are full of pages that are not quite
/// well-formed, and a page with one bad entity should still be read.
enum MarkupText {
    /// Elements whose start and end break the paragraph.
    private static let blocks: Set<String> = [
        "p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "li", "ul", "ol", "blockquote", "section", "article",
        "aside", "header", "footer", "nav", "figure", "figcaption", "table", "tr", "dt", "dd", "dl", "pre",
        "hr", "body", "title", "address",
    ]
    /// Elements whose contents are not the book's text.
    private static let hidden: Set<String> = ["head", "script", "style", "svg", "math", "rp", "template"]

    private static let entities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ensp": " ", "emsp": " ",
        "thinsp": " ", "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“",
        "rdquo": "”", "laquo": "«", "raquo": "»", "copy": "©", "reg": "®", "trade": "™", "deg": "°",
        "eacute": "é", "egrave": "è", "ecirc": "ê", "euml": "ë", "aacute": "á", "agrave": "à", "acirc": "â",
        "auml": "ä", "ccedil": "ç", "iacute": "í", "icirc": "î", "iuml": "ï", "oacute": "ó", "ocirc": "ô",
        "ouml": "ö", "uacute": "ú", "ucirc": "û", "uuml": "ü", "ntilde": "ñ", "szlig": "ß", "aelig": "æ",
        "oelig": "œ", "AElig": "Æ", "OElig": "Œ", "Eacute": "É", "pound": "£", "euro": "€", "sect": "§",
        "para": "¶", "middot": "·", "bull": "•", "shy": "", "zwnj": "", "zwj": "", "times": "×", "frac12": "½",
    ]

    /// The text of a page of markup, and its furigana placed by offsets in that text.
    static func content(of markup: String) -> BookContent {
        var builder = Builder()
        var hiddenDepth = 0
        var hiddenName = ""
        var index = markup.startIndex
        let end = markup.endIndex

        while index < end {
            let character = markup[index]
            if character == "<" {
                // Comments, CDATA, declarations and processing instructions are not text.
                if markup[index...].hasPrefix("<!--") {
                    index = markup.range(of: "-->", range: index..<end)?.upperBound ?? end
                    continue
                }
                if markup[index...].hasPrefix("<![CDATA[") {
                    let start = markup.index(index, offsetBy: 9)
                    let close = markup.range(of: "]]>", range: start..<end)
                    if hiddenDepth == 0 { builder.append(String(markup[start..<(close?.lowerBound ?? end)])) }
                    index = close?.upperBound ?? end
                    continue
                }
                guard let close = tagEnd(in: markup, from: index) else { break }
                let tag = markup[markup.index(after: index)..<close]
                index = markup.index(after: close)
                guard let first = tag.first, first != "!", first != "?" else { continue }
                let isEnd = first == "/"
                let isEmpty = tag.last == "/"
                let name = tag.dropFirst(isEnd ? 1 : 0)
                    .prefix { !$0.isWhitespace && $0 != "/" }
                    .lowercased()
                    .split(separator: ":").last.map(String.init) ?? ""

                if hiddenDepth > 0 {
                    if name == hiddenName, !isEmpty { hiddenDepth += isEnd ? -1 : 1 }
                    continue
                }
                if hidden.contains(name) {
                    if !isEnd, !isEmpty {
                        hiddenDepth = 1
                        hiddenName = name
                    }
                } else if name == "br" {
                    builder.lineBreak()
                } else if blocks.contains(name) {
                    builder.paragraphBreak()
                } else if name == "ruby" {
                    isEnd ? builder.endRuby() : builder.startRuby()
                } else if name == "rt" {
                    isEnd ? builder.endReading() : builder.startReading()
                } else if name == "img", !isEnd, let alt = attribute("alt", in: tag), !alt.isEmpty {
                    builder.append(decoded(alt))
                }
            } else if hiddenDepth > 0 {
                index = markup.index(after: index)
            } else if character == "&" {
                let (text, next) = entity(in: markup, at: index)
                builder.append(text)
                index = next
            } else {
                builder.append(character)
                index = markup.index(after: index)
            }
        }
        return builder.finished()
    }

    /// Where the tag that opens at `start` closes: its first `>` that is not inside a quoted
    /// attribute, as in `<p title="A > B">`. `nil` for a tag the page ends inside.
    static func tagEnd(in markup: String, from start: String.Index) -> String.Index? {
        var quote: Character?
        var index = markup.index(after: start)
        while index < markup.endIndex {
            let character = markup[index]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ">" {
                return index
            }
            index = markup.index(after: index)
        }
        return nil
    }

    /// The value of an attribute in a tag's inside, such as `alt` in `img alt="A map" src="…"`.
    static func attribute(_ name: String, in tag: Substring) -> String? {
        var search = tag.startIndex
        while let found = tag.range(of: name, options: .caseInsensitive, range: search..<tag.endIndex) {
            search = found.upperBound
            // A whole name, not the tail of another such as `data-alt`.
            if found.lowerBound > tag.startIndex {
                let before = tag[tag.index(before: found.lowerBound)]
                guard before.isWhitespace else { continue }
            }
            var index = found.upperBound
            while index < tag.endIndex, tag[index].isWhitespace { index = tag.index(after: index) }
            guard index < tag.endIndex, tag[index] == "=" else { continue }
            index = tag.index(after: index)
            while index < tag.endIndex, tag[index].isWhitespace { index = tag.index(after: index) }
            guard index < tag.endIndex else { return nil }
            let quote = tag[index]
            if quote == "\"" || quote == "'" {
                let start = tag.index(after: index)
                guard let close = tag[start...].firstIndex(of: quote) else { return nil }
                return String(tag[start..<close])
            }
            return String(tag[index...].prefix { !$0.isWhitespace && $0 != "/" })
        }
        return nil
    }

    /// Text with its character references turned into the characters they stand for.
    static func decoded(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "&" {
                let (piece, next) = entity(in: text, at: index)
                result += piece
                index = next
            } else {
                result.append(text[index])
                index = text.index(after: index)
            }
        }
        return result
    }

    /// The character an entity at `index` stands for, and where the text carries on. An
    /// ampersand that starts no entity stands for itself.
    private static func entity(in text: String, at index: String.Index) -> (String, String.Index) {
        let after = text.index(after: index)
        let limit = text.index(after, offsetBy: 12, limitedBy: text.endIndex) ?? text.endIndex
        guard let semicolon = text[after..<limit].firstIndex(of: ";") else { return ("&", after) }
        let name = text[after..<semicolon]
        let next = text.index(after: semicolon)
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let isHex = digits.hasPrefix("x") || digits.hasPrefix("X")
            if let value = UInt32(isHex ? digits.dropFirst() : digits, radix: isHex ? 16 : 10),
               let scalar = Unicode.Scalar(value) {
                return (String(Character(scalar)), next)
            }
            return ("&", after)
        }
        if let known = entities[String(name)] { return (known, next) }
        return ("&", after)
    }

    /// Gathers text into paragraphs, with single spaces, and notes where furigana falls.
    private struct Builder {
        private var text = ""
        private var length = 0
        private var ruby: [RubySpan] = []
        /// What has been asked for before the next visible character.
        private var pending = Break.none
        private var isInRuby = false
        /// Where the base text of the reading being gathered starts.
        private var baseStart: Int?
        private var baseEnd: Int?
        /// The reading being gathered, between `<rt>` and `</rt>`.
        private var reading: String?

        private enum Break: Comparable { case none, space, line, paragraph }

        mutating func append(_ string: String) {
            for character in string { append(character) }
        }

        mutating func append(_ character: Character) {
            if reading != nil {
                reading?.append(character)
                return
            }
            if character.isWhitespace {
                pending = max(pending, .space)
                return
            }
            if !text.isEmpty {
                switch pending {
                case .none: break
                case .space: add(" ")
                case .line: add("\n")
                case .paragraph: add("\n\n")
                }
            }
            pending = .none
            // The base starts at its first visible character, after any break owed before it.
            if isInRuby, baseStart == nil { baseStart = length }
            add(String(character))
        }

        private mutating func add(_ string: String) {
            text += string
            length += string.utf16.count
        }

        mutating func lineBreak() { pending = max(pending, .line) }
        mutating func paragraphBreak() { pending = max(pending, .paragraph) }

        mutating func startRuby() {
            isInRuby = true
            baseStart = nil
        }

        mutating func startReading() {
            guard isInRuby else { return }
            baseEnd = length
            reading = ""
        }

        mutating func endReading() {
            guard let reading, let end = baseEnd else { return }
            self.reading = nil
            let cleaned = reading.trimmingCharacters(in: .whitespacesAndNewlines)
            if let start = baseStart, end > start, !cleaned.isEmpty {
                ruby.append(RubySpan(location: start, length: end - start, reading: cleaned))
            }
            // A ruby may hold several bases, each with its own reading.
            baseStart = nil
        }

        mutating func endRuby() {
            reading = nil
            isInRuby = false
            baseStart = nil
        }

        func finished() -> BookContent {
            BookContent(text: text, ruby: ruby)
        }
    }
}
