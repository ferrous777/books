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
    /// word the cursor is on.
    var highlight: Range<Int>?
    /// The sentence being read aloud, given a faint tint so the word stands out within it.
    var spokenSentence: Range<Int>?
    /// The word being read aloud. A marker glides to it, its letters take the highlight
    /// colour and a little more weight, and an underline follows a beat behind.
    var spokenWord: Range<Int>?
    /// True while the voice has a word marked anywhere in the book. The word may be on the
    /// facing page, and both halves of its sentence are tinted alike.
    var hasSpokenWord = false
    var highlightColor: Color = .accentColor
    /// Passages the reader has highlighted, as ranges of this page's text.
    var marks: [Range<Int>] = []
    var markColor: Color = .yellow

    func makeUIView(context: Context) -> PageTextUIView {
        let view = PageTextUIView()
        view.isAccessibilityElement = true
        view.accessibilityTraits = .staticText
        return view
    }

    func updateUIView(_ view: PageTextUIView, context: Context) {
        view.show(
            PageTextUIView.Content(
                text: text, ruby: ruby, style: style, color: UIColor(color),
                highlightColor: UIColor(highlightColor), markColor: UIColor(markColor)),
            marks: PageTextUIView.Marks(
                passages: marks, highlight: highlight, sentence: spokenSentence, word: spokenWord,
                hasSpokenWord: hasSpokenWord))
        view.accessibilityLabel = text
    }
}

/// A page drawn in layers, so following the voice never redraws the text:
///
/// 1. the passages the reader has highlighted;
/// 2. a tint over the sentence being read, or a band over the cursor's word;
/// 3. a soft marker behind the spoken word;
/// 4. the text, typeset and drawn once;
/// 5. the same text in the highlight colour and a little bolder, seen only through the
///    marker's shape, so the word is inked as the marker reaches it. It is set only
///    while reading aloud;
/// 6. an underline that trails the marker, except in Japanese, where it would run into
///    the furigana of the next line.
///
/// A new word only moves shape layers, which Core Animation slides on its own.
final class PageTextUIView: UIView {
    /// What is typeset. Changing it lays out and draws the page again.
    struct Content: Equatable {
        let text: String
        var ruby: [RubySpan] = []
        var style: PageStyle
        let color: UIColor
        let highlightColor: UIColor
        var markColor: UIColor = .systemYellow
    }

    /// What is marked on the page, as UTF-16 ranges of its text.
    struct Marks: Equatable {
        var passages: [Range<Int>] = []
        var highlight: Range<Int>?
        var sentence: Range<Int>?
        var word: Range<Int>?
        /// True while a word is marked here or on the facing page.
        var hasSpokenWord = false
    }

    /// How strongly a highlighted passage is laid over the page.
    static let markOpacity: CGFloat = 0.3

    private var content: Content?
    private var marks = Marks()

    private let passagesLayer = CAShapeLayer()
    let tintLayer = CAShapeLayer()
    let markerLayer = CAShapeLayer()
    private let textView = TypesetTextView()
    let inkView = TypesetTextView()
    let inkMask = CAShapeLayer()
    let underlineLayer = CAShapeLayer()

    private var typeset: TypesetPage?
    private var laidOutSize: CGSize = .zero
    /// The boxes of the word marked now, in this view's coordinates, to tell a step along
    /// a line, which glides, from a jump to another line, which fades in.
    private var wordBands: [CGRect] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        for view in [textView, inkView] {
            view.isUserInteractionEnabled = false
            addSubview(view)
        }
        inkMask.fillColor = UIColor.black.cgColor
        inkView.layer.mask = inkMask
        layer.insertSublayer(passagesLayer, below: textView.layer)
        layer.insertSublayer(tintLayer, below: textView.layer)
        layer.insertSublayer(markerLayer, below: textView.layer)
        layer.addSublayer(underlineLayer)
        for shape in [markerLayer, inkMask, underlineLayer] {
            shape.opacity = 0
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PageTextUIView, _) in
            view.rebuild()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = bounds
        inkView.frame = bounds
        if bounds.size != laidOutSize { rebuild() }
    }

    /// Shows a page and its marks. The two are set together because marks are ranges of the
    /// text they came with: when the text changes, its marks are put in place, not glided to.
    func show(_ content: Content, marks: Marks) {
        let isNewContent = content != self.content
        let areNewMarks = marks != self.marks
        self.content = content
        self.marks = marks
        if isNewContent {
            rebuild()
        } else if areNewMarks {
            updateMarks(animated: true)
        }
    }

    // MARK: - Text

    /// Typesets the page and draws it in both inks, then puts the marks back in place.
    private func rebuild() {
        laidOutSize = bounds.size
        guard let content, bounds.width > 0, bounds.height > 0 else {
            typeset = nil
            textView.page = nil
            inkView.page = nil
            return
        }
        let color = content.color.resolvedColor(with: traitCollection)
        let ink = content.highlightColor.resolvedColor(with: traitCollection)
        let page = TypesetPage(content, color: color, size: bounds.size)
        typeset = page
        textView.page = page
        // Set again by `updateMarks`, if a word is marked.
        inkView.page = nil

        passagesLayer.fillColor = content.markColor.resolvedColor(with: traitCollection)
            .withAlphaComponent(Self.markOpacity).cgColor
        tintLayer.fillColor = ink.cgColor
        markerLayer.fillColor = ink.withAlphaComponent(0.16).cgColor
        underlineLayer.fillColor = ink.cgColor
        updateMarks(animated: false)
    }

    // MARK: - Marks

    private func updateMarks(animated: Bool) {
        guard let typeset else { return }
        func bands(_ range: Range<Int>?) -> [CGRect] {
            range.map { typeset.bands(for: $0) } ?? []
        }
        let motion = animated && !UIAccessibility.isReduceMotionEnabled

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !animated {
            // Moves still running were between places in the old layout.
            for layer in [tintLayer, markerLayer, inkMask, underlineLayer] { layer.removeAllAnimations() }
        }
        passagesLayer.path = Self.path(
            for: marks.passages.flatMap { typeset.bands(for: $0) }, outset: tintOutset, radius: { _ in 3 })
        updateInk()
        updateTint(bands(marks.sentence ?? marks.highlight), animated: animated)
        updateWord(bands(marks.word), glides: motion, fades: animated)
        CATransaction.commit()
    }

    /// Sets the page in the highlight colour when the first word on it is marked, and lets it
    /// go when reading stops, so a page that is only read by eye is drawn once.
    private func updateInk() {
        guard let content else { return }
        if marks.word != nil, inkView.page == nil {
            let ink = content.highlightColor.resolvedColor(with: traitCollection)
            inkView.page = TypesetPage(content, color: ink, isInked: true, size: bounds.size)
        } else if marks.word == nil, marks.sentence == nil {
            inkView.page = nil
        }
    }

    private var isJapanese: Bool { content?.style.isJapanese == true }
    private var isVertical: Bool { content?.style.isVertical == true }

    /// How far a band reaches past its characters: less in Japanese, which has no spaces.
    private var tintOutset: CGSize { CGSize(width: isJapanese ? 1 : 2, height: 1) }

    /// The sentence tint stays faint while a word is marked in it, on either page, and firms up when
    /// the voice reports no words, so the place is still clear.
    private func updateTint(_ bands: [CGRect], animated: Bool) {
        let opacity: Float = marks.sentence == nil ? 0.22 : (marks.hasSpokenWord ? 0.07 : 0.16)
        let path = Self.path(for: bands, outset: tintOutset, radius: { _ in 3 })
        if animated, tintLayer.path != path {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.25
            tintLayer.add(fade, forKey: "fade")
        }
        tintLayer.path = path
        if tintLayer.opacity != opacity {
            if animated { animate(tintLayer, "opacity", from: tintLayer.presentation()?.opacity, duration: 0.25) }
            tintLayer.opacity = opacity
        }
    }

    private func updateWord(_ bands: [CGRect], glides: Bool, fades: Bool) {
        let layers = [markerLayer, inkMask, underlineLayer]
        defer { wordBands = bands }
        guard !bands.isEmpty else {
            // Between words and sentences the marker lingers where it was and fades.
            for layer in layers where layer.opacity != 0 {
                if fades { animate(layer, "opacity", from: layer.presentation()?.opacity, duration: 0.18) }
                layer.opacity = 0
            }
            return
        }
        // Another mark on the page changed, not the word: leave it, and any glide to it, be.
        if fades, bands == wordBands, markerLayer.opacity > 0 { return }

        let markerOutset = isJapanese ? CGSize(width: 1, height: 1) : CGSize(width: 3, height: 1.5)
        let marker = Self.path(for: bands, outset: markerOutset) { min($0.width, $0.height) * 0.3 }
        // A word's furigana takes its colour too.
        let lead = typeset?.furiganaLead ?? 0
        let ink = lead == 0 ? marker : Self.path(for: bands.map { band in
            isVertical
                ? CGRect(x: band.minX, y: band.minY, width: band.width + lead, height: band.height)
                : CGRect(x: band.minX, y: band.minY - lead, width: band.width, height: band.height + lead)
        }, outset: markerOutset) { _ in 0 }
        let underline = isJapanese ? nil : Self.path(
            for: bands.map { CGRect(x: $0.minX, y: $0.maxY + 1.5, width: $0.width, height: 2) },
            outset: .zero) { _ in 1 }

        // A step along the same line glides; anything else (a new line, a word split by a
        // hyphen, the first word) appears in place.
        let sameLine = bands.count == 1 && wordBands.count == 1 && markerLayer.opacity > 0
            && abs(isVertical ? bands[0].midX - wordBands[0].midX : bands[0].midY - wordBands[0].midY) < 1
        if glides && sameLine {
            animate(markerLayer, "path", from: markerLayer.presentation()?.path, duration: 0.14)
            animate(inkMask, "path", from: inkMask.presentation()?.path, duration: 0.14)
            // The underline lags a little, like a pen following the voice.
            animate(underlineLayer, "path", from: underlineLayer.presentation()?.path, duration: 0.24)
        } else if fades {
            for layer in layers {
                // A glide still running would sweep across the page to the new line.
                layer.removeAnimation(forKey: "path")
                // Fades up from nothing, or from a dip when it leaves one line for another.
                animate(layer, "opacity", from: layer.opacity == 0 ? 0 : 0.3, duration: 0.14)
            }
        }
        markerLayer.path = marker
        inkMask.path = ink
        underlineLayer.path = underline
        for layer in layers { layer.opacity = 1 }
    }

    /// Adds an animation from a layer's on-screen value to the model value about to be set,
    /// so a move that interrupts another carries on from wherever the first had reached.
    private func animate(_ layer: CALayer, _ keyPath: String, from value: Any?, duration: CFTimeInterval) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = value
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: keyPath)
    }

    private static func path(for bands: [CGRect], outset: CGSize, radius: (CGRect) -> CGFloat) -> CGPath? {
        guard !bands.isEmpty else { return nil }
        let path = CGMutablePath()
        for band in bands {
            let rect = band.insetBy(dx: -outset.width, dy: -outset.height)
            let corner = min(radius(rect), rect.height / 2, rect.width / 2)
            path.addRoundedRect(in: rect, cornerWidth: corner, cornerHeight: corner)
        }
        return path
    }
}

/// A page of text set and ready to draw: by Core Text, or for Japanese on a grid of lines.
struct TypesetPage {
    private enum Layout {
        case lines(PageLayout)
        case grid(GridLayout)
    }

    private let layout: Layout
    private let size: CGSize
    private let length: Int

    /// - Parameter isInked: True for the slightly bolder letters of the word being read.
    init(_ content: PageTextUIView.Content, color: UIColor, isInked: Bool = false, size: CGSize) {
        let style = content.style
        let attributed = style.isJapanese
            ? GridLayout.attributed(content.text, ruby: content.ruby, style: style, color: color)
            : NSMutableAttributedString(string: content.text, attributes: style.attributes(color: color))
        if isInked {
            // A negative stroke fills and outlines each letter: a touch bolder, without
            // changing any widths, so both inks set every glyph in the same place.
            attributed.addAttribute(.strokeWidth, value: -2.5, range: NSRange(location: 0, length: attributed.length))
        }
        self.size = size
        length = attributed.length
        layout = style.isJapanese
            ? .grid(GridLayout(attributed, style: style, size: size))
            : .lines(PageLayout(attributed, size: size))
    }

    /// The room beside each line's characters that its furigana is set in.
    var furiganaLead: CGFloat {
        guard case .grid(let grid) = layout else { return 0 }
        return GridLayout.Metrics(style: grid.style, size: size).lead
    }

    /// The boxes that cover a range of the page's text, one for each line it runs over,
    /// measured from the page's top-left corner.
    func bands(for range: Range<Int>) -> [CGRect] {
        guard range.lowerBound >= 0, range.upperBound <= length else { return [] }
        switch layout {
        case .lines(let page):
            // Core Text's boxes run up from the bottom.
            return page.bands(for: range).map {
                CGRect(x: $0.minX, y: size.height - $0.maxY, width: $0.width, height: $0.height)
            }
        case .grid(let grid):
            return grid.bands(for: range)
        }
    }

    /// Draws into a context whose origin is the page's bottom-left corner.
    func draw(in context: CGContext) {
        context.textMatrix = .identity
        switch layout {
        case .lines(let page): CTFrameDraw(page.frame, context)
        case .grid(let grid): grid.draw(in: context)
        }
    }
}

/// Draws a typeset page and nothing else.
final class TypesetTextView: UIView {
    var page: TypesetPage? {
        didSet {
            // A hidden view is not drawn, and keeps no bitmap once its layer is emptied.
            isHidden = page == nil
            if page == nil {
                layer.contents = nil
            } else {
                setNeedsDisplay()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ rect: CGRect) {
        guard let page, let context = UIGraphicsGetCurrentContext() else { return }
        // Core Text draws from the bottom-left corner.
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        page.draw(in: context)
    }
}

/// One page of text as Core Text sets it: where each line and character falls. Shared by
/// drawing and by finding the word under a tap, so the two always agree.
struct PageLayout {
    let frame: CTFrame
    private let size: CGSize
    private let text: NSString
    /// Measured once, since the marks on a page ask for boxes with every word read.
    private let lines: [Line]

    init(_ attributed: NSAttributedString, size: CGSize) {
        self.size = size
        text = attributed.string as NSString
        frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(attributed), CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(origin: .zero, size: size), transform: nil), nil)
        lines = Self.lines(in: frame)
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

    private static func lines(in frame: CTFrame) -> [Line] {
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
