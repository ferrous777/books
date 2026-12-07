import CoreText
import SwiftUI
import UIKit

/// Draws one page of text with the same engine that measured it, so what was counted
/// onto the page is exactly what fits.
struct PageTextView: UIViewRepresentable {
    let text: String
    let style: PageStyle
    let color: Color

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
        view.page = PageTextUIView.Page(text: text, style: style, color: UIColor(color))
        view.accessibilityLabel = text
    }
}

final class PageTextUIView: UIView {
    struct Page: Equatable {
        let text: String
        let style: PageStyle
        let color: UIColor
    }

    var page: Page? {
        didSet {
            if page != oldValue { setNeedsDisplay() }
        }
    }

    override func draw(_ rect: CGRect) {
        guard let page, let context = UIGraphicsGetCurrentContext() else { return }
        let color = page.color.resolvedColor(with: traitCollection)
        let attributed = NSAttributedString(string: page.text, attributes: page.style.attributes(color: color))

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
