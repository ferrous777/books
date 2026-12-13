import CoreText
import UIKit

/// How book text is set on a page.
struct PageStyle: Hashable, Sendable {
    /// Which way of setting text a book needs.
    enum Script: Hashable, Sendable {
        /// Words with spaces between them, set in lines that may be hyphenated.
        case spaced
        /// Japanese: no spaces, evenly spaced lines with room for furigana, and the
        /// choice of vertical writing.
        case japanese
    }

    var fontSize: CGFloat
    var script = Script.spaced
    /// Vertical writing: columns from top to bottom, right to left. Japanese only.
    var isVertical = false
    /// Whether readings are shown beside kanji that have them. Japanese only.
    var showsFurigana = true

    static let fontSizes: ClosedRange<CGFloat> = 14...30
    /// The size of furigana beside the text it reads.
    static let furiganaScale = 0.5

    var isJapanese: Bool { script == .japanese }

    /// How a book in a language is set.
    static func script(forLanguage code: String?) -> Script {
        JapaneseText.isJapanese(code: code) ? .japanese : .spaced
    }

    /// From one line of Japanese to the next. Wider when furigana shows, to make room
    /// for it between the lines.
    var linePitch: CGFloat {
        (fontSize * (showsFurigana ? 1.9 : 1.7)).rounded()
    }

    var font: UIFont {
        if isJapanese {
            // A Mincho face, as Japanese books are set in, with the forms vertical
            // writing needs for punctuation and long-vowel marks.
            return UIFont(name: "HiraMinProN-W3", size: fontSize) ?? .systemFont(ofSize: fontSize)
        }
        let base = UIFont.systemFont(ofSize: fontSize)
        let serif = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
        return UIFont(descriptor: serif, size: fontSize)
    }

    func attributes(color: UIColor = .label) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = fontSize * 0.35
        paragraph.hyphenationFactor = 0.6
        return [.font: font, .paragraphStyle: paragraph, .foregroundColor: color]
    }
}

/// Splits a book into pages that each fill a given size.
enum Paginator {
    /// The UTF-16 range of text on each page, in order. Together the ranges cover the
    /// whole text apart from blank lines that would fall at the top of a page. Stops early,
    /// with the pages found so far, when its task is cancelled.
    /// - Parameter ruby: The book's furigana, which takes room where it is wider than
    ///   the characters it reads.
    static func pages(in text: String, ruby: [RubySpan] = [], style: PageStyle, size: CGSize) -> [Range<Int>] {
        let string = text as NSString
        let length = string.length
        guard length > 0, size.width >= 40, size.height >= 40, !Task.isCancelled else { return [] }
        if style.isJapanese {
            return GridLayout.pages(in: text, ruby: ruby, style: style, size: size)
        }

        let framesetter = CTFramesetterCreateWithAttributedString(
            NSAttributedString(string: text, attributes: style.attributes()))
        let path = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        let newline = ("\n" as NSString).character(at: 0)

        var pages: [Range<Int>] = []
        var location = 0
        while location < length, !Task.isCancelled {
            while location < length, string.character(at: location) == newline {
                location += 1
            }
            guard location < length else { break }

            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), path, nil)
            // A page too small to fit a line still has to advance.
            let count = max(CTFrameGetVisibleStringRange(frame).length, 1)
            let end = min(location + count, length)
            pages.append(location..<end)
            location = end
        }
        return pages
    }

    /// The index of the page that holds a text offset.
    static func pageIndex(containing offset: Int, in pages: [Range<Int>]) -> Int {
        guard !pages.isEmpty else { return 0 }
        return pages.lastIndex { $0.lowerBound <= offset } ?? 0
    }
}
