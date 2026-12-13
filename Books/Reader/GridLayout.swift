import CoreText
import UIKit

/// One page of Japanese text, set the way Japanese books are: every line the same
/// distance from the last, whether or not it carries furigana, running across the page
/// or, in vertical writing, down it in columns from right to left.
///
/// Core Text's own page setting moves a line down when it has furigana, so lines sit
/// unevenly; here Core Text breaks the lines and draws them, and this type places them.
/// It is shared by pagination, drawing, highlighting and finding the word under a tap,
/// so the four always agree. Points are measured from the page's top-left corner.
struct GridLayout {
    /// A line of text and the row or column it sits in, counted from the top, or in
    /// vertical writing from the right.
    struct Line {
        let line: CTLine
        let range: Range<Int>
        let slot: Int
    }

    let lines: [Line]
    let style: PageStyle
    let size: CGSize
    /// Where the text set on this page ends: less than the text's length when it did
    /// not all fit.
    let end: Int
    private let text: NSString

    init(text: String, ruby: [RubySpan] = [], style: PageStyle, size: CGSize, color: UIColor = .label) {
        self.init(Self.attributed(text, ruby: ruby, style: style, color: color), style: style, size: size)
    }

    init(_ attributed: NSAttributedString, style: PageStyle, size: CGSize) {
        self.style = style
        self.size = size
        let text = attributed.string as NSString
        self.text = text
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let metrics = Metrics(style: style, size: size)
        let placed = Self.place(typesetter, text: text, from: 0, metrics: metrics)
        end = placed.end
        lines = placed.lines.map { placed in
            var line = CTTypesetterCreateLine(typesetter, CFRange(location: placed.range.lowerBound, length: placed.range.count))
            // A line that runs on is spread to the full measure, so both edges are straight
            // where a full stop could not start the next line and left this one short.
            let last = text.character(at: placed.range.upperBound - 1)
            if !JapaneseText.isNewline(last), placed.range.upperBound < text.length,
               CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line) > Double(metrics.length) * 0.85,
               let justified = CTLineCreateJustifiedLine(line, 1, Double(metrics.length)) {
                line = justified
            }
            return Line(line: line, range: placed.range, slot: placed.slot)
        }
    }

    // MARK: - Text and its furigana

    /// The text as Core Text sets it, with each reading attached to its characters.
    static func attributed(_ text: String, ruby: [RubySpan], style: PageStyle, color: UIColor = .label) -> NSMutableAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: style.font,
            .foregroundColor: color,
            NSAttributedString.Key(kCTLanguageAttributeName as String): "ja"
        ]
        if style.isVertical {
            attributes[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true
        }
        let attributed = NSMutableAttributedString(string: text, attributes: attributes)
        let length = attributed.length
        let options = [kCTRubyAnnotationSizeFactorAttributeName: PageStyle.furiganaScale] as CFDictionary
        for span in ruby where span.location >= 0 && span.length > 0 && span.location + span.length <= length {
            // Emphasis dots are part of the text; readings are a help that can be turned off.
            guard style.showsFurigana || span.isEmphasis else { continue }
            let annotation = CTRubyAnnotationCreateWithAttributes(.auto, .auto, .before, span.reading as CFString, options)
            attributed.addAttribute(
                NSAttributedString.Key(kCTRubyAnnotationAttributeName as String), value: annotation,
                range: NSRange(location: span.location, length: span.length))
        }
        return attributed
    }

    // MARK: - Placing lines

    /// The measurements of a page: how long a line is, how far apart lines sit, and how
    /// many fit.
    struct Metrics {
        let isVertical: Bool
        /// The length of a line: the page's width, or its height in vertical writing.
        let length: CGFloat
        /// From one line to the next.
        let pitch: CGFloat
        /// The size of the square each character sits in.
        let em: CGFloat
        let slots: Int

        init(style: PageStyle, size: CGSize) {
            isVertical = style.isVertical
            length = isVertical ? size.height : size.width
            pitch = style.linePitch
            em = style.fontSize
            slots = max(Int(((isVertical ? size.width : size.height) / pitch).rounded(.down)), 1)
        }

        /// The room before each line's characters, which is where furigana goes: above
        /// a row, or to the right of a column.
        var lead: CGFloat { pitch - em }
    }

    /// Breaks text into lines from `start` until the page is full or the text ends.
    ///
    /// Paragraphs are separated by a blank line in the text, as in every book in the app,
    /// but Japanese books set paragraphs without a gap, so that blank line takes no room.
    /// A second blank line, as between scenes, does. A page never starts with a gap.
    static func place(
        _ typesetter: CTTypesetter, text: NSString, from start: Int, metrics: Metrics
    ) -> (lines: [(range: Range<Int>, slot: Int)], end: Int) {
        var lines: [(range: Range<Int>, slot: Int)] = []
        var location = start
        var slot = 0
        // Line breaks passed since the last line of text.
        var breaks = 0
        let length = text.length
        while location < length, slot < metrics.slots {
            let count = max(CTTypesetterSuggestLineBreak(typesetter, location, Double(metrics.length)), 1)
            let range = location..<min(location + count, length)
            if range.count == 1, JapaneseText.isNewline(text.character(at: location)) {
                breaks += 1
                // The first break ends the paragraph; each pair after it is a line left empty.
                if breaks % 2 == 1, breaks > 1, slot > 0 { slot += 1 }
            } else {
                lines.append((range, slot))
                slot += 1
                breaks = JapaneseText.isNewline(text.character(at: range.upperBound - 1)) ? 1 : 0
            }
            location = range.upperBound
        }
        return (lines, location)
    }

    /// The UTF-16 range of text on each page of a book. See `Paginator.pages`.
    static func pages(in text: String, ruby: [RubySpan], style: PageStyle, size: CGSize) -> [Range<Int>] {
        let string = text as NSString
        let length = string.length
        let typesetter = CTTypesetterCreateWithAttributedString(attributed(text, ruby: ruby, style: style))
        let metrics = Metrics(style: style, size: size)
        var pages: [Range<Int>] = []
        var location = 0
        while location < length, !Task.isCancelled {
            while location < length, JapaneseText.isNewline(string.character(at: location)) {
                location += 1
            }
            guard location < length else { break }
            let placed = place(typesetter, text: string, from: location, metrics: metrics)
            // A page too small to fit a line still has to advance.
            let end = max(placed.end, location + 1)
            pages.append(location..<end)
            location = end
        }
        return pages
    }

    // MARK: - Geometry

    private var metrics: Metrics { Metrics(style: style, size: size) }

    /// The box of the characters in a slot, without the room for furigana.
    private func characterBox(slot: Int, from start: CGFloat, to end: CGFloat) -> CGRect {
        let metrics = metrics
        if metrics.isVertical {
            let right = size.width - CGFloat(slot) * metrics.pitch - metrics.lead
            return CGRect(x: right - metrics.em, y: start, width: metrics.em, height: end - start)
        }
        let top = CGFloat(slot) * metrics.pitch + metrics.lead
        return CGRect(x: start, y: top, width: end - start, height: metrics.em)
    }

    /// Where a line is drawn from: the left end of its baseline, or in vertical writing
    /// the top of the column's centre line.
    func origin(of line: Line) -> CGPoint {
        let box = characterBox(slot: line.slot, from: 0, to: 0)
        if style.isVertical {
            return CGPoint(x: box.midX, y: 0)
        }
        // The baseline sits where the font puts it within the character's square.
        let font = style.font
        let height = font.ascender - font.descender
        return CGPoint(x: 0, y: box.minY + (height > 0 ? font.ascender / height : 0.88) * style.fontSize)
    }

    /// The offset in the page's text of the character at a point. `nil` in the margins
    /// and on lines left empty.
    func characterIndex(at point: CGPoint) -> Int? {
        let metrics = metrics
        guard point.x >= 0, point.x <= size.width, point.y >= 0, point.y <= size.height else { return nil }
        let across = metrics.isVertical ? size.width - point.x : point.y
        let along = metrics.isVertical ? point.y : point.x
        let slot = Int((across / metrics.pitch).rounded(.down))
        guard let line = lines.first(where: { $0.slot == slot }), !line.range.isEmpty else { return nil }

        let width = CTLineGetTypographicBounds(line.line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line.line)
        // Past the end of a line, such as below a paragraph's short last column, the
        // nearest character is the one at that end.
        if along > width { return nearestLetter(to: line.range.upperBound - 1, in: line.range) }

        // Core Text answers with the nearest gap between characters; step back when that
        // gap is after the point.
        var index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: along, y: 0))
        guard index != kCFNotFound else { return nil }
        if index > line.range.lowerBound,
           index >= line.range.upperBound || CTLineGetOffsetForStringIndex(line.line, index, nil) > along {
            index -= 1
        }
        guard line.range.contains(index) else { return nil }
        return nearestLetter(to: index, in: line.range)
    }

    private func nearestLetter(to index: Int, in line: Range<Int>) -> Int? {
        if let back = stride(from: index, through: line.lowerBound, by: -1).first(where: { !JapaneseText.isSpace(text.character(at: $0)) }) {
            return back
        }
        return (index..<line.upperBound).first { !JapaneseText.isSpace(text.character(at: $0)) }
    }

    /// The boxes that cover a range of the page's text, one for each line it runs over.
    func bands(for range: Range<Int>) -> [CGRect] {
        lines.compactMap { line in
            let part = range.clamped(to: line.range)
            guard !part.isEmpty else { return nil }
            // Stop before the line break or space a line ends with.
            var end = part.upperBound
            while end > part.lowerBound, JapaneseText.isSpace(text.character(at: end - 1)) {
                end -= 1
            }
            guard end > part.lowerBound else { return nil }
            let start = CTLineGetOffsetForStringIndex(line.line, part.lowerBound, nil)
            let finish = CTLineGetOffsetForStringIndex(line.line, end, nil)
            return characterBox(slot: line.slot, from: start, to: finish)
        }
    }

    // MARK: - Drawing

    /// Draws the page into a context whose origin is the page's bottom-left corner, as
    /// Core Text draws.
    func draw(in context: CGContext) {
        context.textMatrix = .identity
        for line in lines {
            let origin = origin(of: line)
            if style.isVertical {
                // A vertical line is set along the x axis and turned to run down the page.
                context.saveGState()
                context.translateBy(x: origin.x, y: size.height - origin.y)
                context.rotate(by: -.pi / 2)
                context.textPosition = .zero
                CTLineDraw(line.line, context)
                context.restoreGState()
            } else {
                context.textPosition = CGPoint(x: origin.x, y: size.height - origin.y)
                CTLineDraw(line.line, context)
            }
        }
    }
}
