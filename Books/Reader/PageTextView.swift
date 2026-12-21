import CoreText
import SwiftUI
import UIKit

/// Draws one page of text with the same engine that measured it, so what was counted
/// onto the page is exactly what fits.
struct PageTextView: UIViewRepresentable {
    let text: String
    /// The furigana of this page's text, placed by offsets in it.
    var ruby: [RubySpan] = []
    let style: PageStyle
    let color: Color
    /// A range of this page's text to mark with a band of colour, in UTF-16 offsets: the
    /// word the cursor is on, or the sentence being read aloud.
    var highlight: Range<Int>?
    /// The word being read aloud, set in the highlight colour.
    var spokenWord: Range<Int>?
    var highlightColor: Color = .accentColor
    /// Passages the reader has highlighted, as ranges of this page's text.
    var marks: [Range<Int>] = []
    var markColor: Color = .yellow

    func makeUIView(context: Context) -> PageTextUIView {
        let view = PageTextUIView()
        view.backgroundColor = .clear
        view.isOpaque = false
        view.contentMode = .redraw
        view.isAccessibilityElement = true
        view.accessibilityTraits = .staticText
        view.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PageTextUIView, _) in
            view.setNeedsDisplay()
        }
        return view
    }

    func updateUIView(_ view: PageTextUIView, context: Context) {
        view.page = PageTextUIView.Page(
            text: text, ruby: ruby, style: style, color: UIColor(color),
            highlight: highlight, spokenWord: spokenWord, highlightColor: UIColor(highlightColor),
            marks: marks, markColor: UIColor(markColor))
        view.accessibilityLabel = text
    }
}

final class PageTextUIView: UIView {
    struct Page: Equatable {
        let text: String
        var ruby: [RubySpan] = []
        let style: PageStyle
        let color: UIColor
        var highlight: Range<Int>?
        var spokenWord: Range<Int>?
        var highlightColor: UIColor = .tintColor
        var marks: [Range<Int>] = []
        var markColor: UIColor = .systemYellow
    }

    /// How strongly a highlight is laid over the page.
    static let markOpacity: CGFloat = 0.3

    var page: Page? {
        didSet {
            if page != oldValue { setNeedsDisplay() }
        }
    }

    override func draw(_ rect: CGRect) {
        guard let page, let context = UIGraphicsGetCurrentContext() else { return }
        let color = page.color.resolvedColor(with: traitCollection)
        let highlightColor = page.highlightColor.resolvedColor(with: traitCollection)
        if page.style.isJapanese {
            drawJapanese(page, color: color, highlightColor: highlightColor, in: context)
            return
        }
        let attributed = NSMutableAttributedString(string: page.text, attributes: page.style.attributes(color: color))
        if let word = page.spokenWord, word.lowerBound >= 0, word.upperBound <= attributed.length {
            attributed.addAttributes([
                .foregroundColor: highlightColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: NSRange(location: word.lowerBound, length: word.count))
        }

        // Core Text draws from the bottom-left corner.
        context.textMatrix = .identity
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)

        let layout = PageLayout(attributed, size: bounds.size)
        // The reader's highlights lie under the band that marks the cursor or the voice.
        if !page.marks.isEmpty {
            context.setFillColor(page.markColor.resolvedColor(with: traitCollection).withAlphaComponent(Self.markOpacity).cgColor)
            for band in page.marks.flatMap({ layout.bands(for: $0) }) {
                context.addPath(UIBezierPath(roundedRect: band.insetBy(dx: -2, dy: -1), cornerRadius: 3).cgPath)
            }
            context.fillPath()
        }
        if let highlight = page.highlight {
            // Core Text does not draw background colours, so the band is filled in first.
            context.setFillColor(highlightColor.withAlphaComponent(0.22).cgColor)
            for band in layout.bands(for: highlight) {
                context.addPath(UIBezierPath(roundedRect: band.insetBy(dx: -2, dy: -1), cornerRadius: 3).cgPath)
            }
            context.fillPath()
        }
        CTFrameDraw(layout.frame, context)
    }

    /// Japanese pages are set on an even grid of lines, with furigana, across or down.
    private func drawJapanese(_ page: Page, color: UIColor, highlightColor: UIColor, in context: CGContext) {
        let attributed = GridLayout.attributed(page.text, ruby: page.ruby, style: page.style, color: color)
        if let word = page.spokenWord, word.lowerBound >= 0, word.upperBound <= attributed.length {
            // Colour alone: a line under the word would run into the furigana of the next line.
            attributed.addAttribute(.foregroundColor, value: highlightColor, range: NSRange(location: word.lowerBound, length: word.count))
        }
        let layout = GridLayout(attributed, style: page.style, size: bounds.size)
        if !page.marks.isEmpty {
            context.setFillColor(page.markColor.resolvedColor(with: traitCollection).withAlphaComponent(Self.markOpacity).cgColor)
            for band in page.marks.flatMap({ layout.bands(for: $0) }) {
                context.addPath(UIBezierPath(roundedRect: band.insetBy(dx: -1, dy: -1), cornerRadius: 3).cgPath)
            }
            context.fillPath()
        }
        if let highlight = page.highlight {
            context.setFillColor(highlightColor.withAlphaComponent(0.22).cgColor)
            for band in layout.bands(for: highlight) {
                context.addPath(UIBezierPath(roundedRect: band.insetBy(dx: -1, dy: -1), cornerRadius: 3).cgPath)
            }
            context.fillPath()
        }
        // Core Text draws from the bottom-left corner.
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        layout.draw(in: context)
    }
}

/// One page of text as Core Text sets it: where each line and character falls. Shared by
/// drawing and by finding the word under a tap, so the two always agree.
struct PageLayout {
    let frame: CTFrame
    private let size: CGSize
    private let text: NSString

    init(_ attributed: NSAttributedString, size: CGSize) {
        self.size = size
        text = attributed.string as NSString
        frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(attributed), CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), nil)
    }

    init(text: String, style: PageStyle, size: CGSize) {
        self.init(NSAttributedString(string: text, attributes: style.attributes()), size: size)
    }

    /// A line and its box, in Core Text's coordinates: origin at the bottom-left.
    private struct Line {
        let line: CTLine
        let origin: CGPoint
        let range: Range<Int>
        let box: CGRect
    }

    private var lines: [Line] {
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        return zip(lines, origins).map { line, origin in
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let range = CTLineGetStringRange(line)
            return Line(
                line: line, origin: origin, range: range.location..<(range.location + range.length),
                box: CGRect(x: origin.x, y: origin.y - descent, width: width, height: ascent + descent))
        }
    }

    /// The offset in the page's text of the character at a point, measured from the
    /// page's top-left corner. `nil` in the margins, between paragraphs and on spaces.
    func characterIndex(at point: CGPoint) -> Int? {
        let point = CGPoint(x: point.x, y: size.height - point.y)
        let lines = lines
        // The space between two lines belongs to the nearer one.
        let nearest = lines.min { abs($0.box.midY - point.y) < abs($1.box.midY - point.y) }
        guard let line = nearest, abs(line.box.midY - point.y) <= line.box.height,
              point.x >= 0, point.x <= size.width, !line.range.isEmpty else { return nil }
        // Past either end of a line, such as right of a paragraph's short last line, the
        // nearest word is the one at that end.
        if point.x < line.box.minX { return nearestLetter(to: line.range.lowerBound, in: line.range) }
        if point.x > line.box.maxX { return nearestLetter(to: line.range.upperBound - 1, in: line.range) }

        // Core Text answers with the nearest gap between characters; step back when that
        // gap is to the right of the point.
        var index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: point.x - line.origin.x, y: 0))
        guard index != kCFNotFound else { return nil }
        if index > line.range.lowerBound,
           index >= line.range.upperBound || CTLineGetOffsetForStringIndex(line.line, index, nil) > point.x - line.origin.x {
            index -= 1
        }
        guard line.range.contains(index) else { return nil }
        return nearestLetter(to: index, in: line.range)
    }

    /// The nearest character to `index` on a line that isn't a space, looking back first, so a
    /// tap in the gap after a word finds that word. `nil` for a line of spaces.
    private func nearestLetter(to index: Int, in line: Range<Int>) -> Int? {
        func isSpace(_ index: Int) -> Bool {
            guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        if let back = stride(from: index, through: line.lowerBound, by: -1).first(where: { !isSpace($0) }) { return back }
        return (index..<line.upperBound).first { !isSpace($0) }
    }

    /// The boxes that cover a range of the page's text, one for each line it runs over,
    /// in Core Text's coordinates.
    func bands(for range: Range<Int>) -> [CGRect] {
        lines.compactMap { line in
            let part = range.clamped(to: line.range)
            guard !part.isEmpty else { return nil }
            // Stop before the space a wrapped line ends with.
            var end = part.upperBound
            while end > part.lowerBound, let scalar = Unicode.Scalar(text.character(at: end - 1)),
                  CharacterSet.whitespacesAndNewlines.contains(scalar) {
                end -= 1
            }
            guard end > part.lowerBound else { return nil }
            let left = CTLineGetOffsetForStringIndex(line.line, part.lowerBound, nil)
            let right = CTLineGetOffsetForStringIndex(line.line, end, nil)
            return CGRect(x: line.origin.x + left, y: line.box.minY, width: right - left, height: line.box.height)
        }
    }
}
