import CoreText
import SwiftUI
import UIKit

/// Draws one page of text with the same engine that measured it, so what was counted
/// onto the page is exactly what fits.
struct PageTextView: UIViewRepresentable {
    let text: String
    let style: PageStyle
    let color: Color
    /// A range of this page's text to mark, in UTF-16 offsets: the word being read aloud.
    var highlight: Range<Int>?
    var highlightColor: Color = .accentColor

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
            text: text, style: style, color: UIColor(color),
            highlight: highlight, highlightColor: UIColor(highlightColor))
        view.accessibilityLabel = text
    }
}

final class PageTextUIView: UIView {
    struct Page: Equatable {
        let text: String
        let style: PageStyle
        let color: UIColor
        var highlight: Range<Int>?
        var highlightColor: UIColor = .tintColor
    }

    var page: Page? {
        didSet {
            if page != oldValue { setNeedsDisplay() }
        }
    }

    override func draw(_ rect: CGRect) {
        guard let page, let context = UIGraphicsGetCurrentContext() else { return }
        let color = page.color.resolvedColor(with: traitCollection)
        let attributed = NSMutableAttributedString(string: page.text, attributes: page.style.attributes(color: color))
        if let highlight = page.highlight, highlight.lowerBound >= 0, highlight.upperBound <= attributed.length {
            // Core Text does not draw background colours, so the word is coloured and underlined.
            attributed.addAttributes([
                .foregroundColor: page.highlightColor.resolvedColor(with: traitCollection),
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: NSRange(location: highlight.lowerBound, length: highlight.count))
        }

        // Core Text draws from the bottom-left corner.
        context.textMatrix = .identity
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)

        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let frame = CTFramesetterCreateFrame(
            framesetter, CFRange(location: 0, length: 0), CGPath(rect: bounds, transform: nil), nil)
        CTFrameDraw(frame, context)
    }
}
