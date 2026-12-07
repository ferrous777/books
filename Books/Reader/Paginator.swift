import CoreText
import UIKit

/// How book text is set on a page.
struct PageStyle: Hashable, Sendable {
    var fontSize: CGFloat

    static let fontSizes: ClosedRange<CGFloat> = 14...30

    var font: UIFont {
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
    static func pages(in text: String, style: PageStyle, size: CGSize) -> [Range<Int>] {
        let string = text as NSString
        let length = string.length
        guard length > 0, size.width >= 40, size.height >= 40, !Task.isCancelled else { return [] }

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
