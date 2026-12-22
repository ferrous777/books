import Foundation

/// Cleans downloaded book text for reading.
enum BookText {
    /// Removes Project Gutenberg's licence header and footer, leaving the book.
    static func strippingGutenbergBoilerplate(_ text: String) -> String {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if let start = lines.firstIndex(where: { $0.hasPrefix("*** START OF") }) {
            lines.removeSubrange(...start)
        }
        if let end = lines.firstIndex(where: { $0.hasPrefix("*** END OF") }) {
            lines.removeSubrange(end...)
        }
        return lines.joined(separator: "\n")
    }

    /// Joins hard-wrapped lines into paragraphs, so text flows to any page width.
    /// Paragraphs are separated by one blank line.
    static func reflowed(_ text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var paragraphs: [String] = []
        var current: [Substring] = []

        func endParagraph() {
            guard !current.isEmpty else { return }
            paragraphs.append(current.joined(separator: " "))
            current = []
        }

        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.isEmpty {
                endParagraph()
            } else {
                current.append(contentsOf: words)
            }
        }
        endParagraph()
        return paragraphs.joined(separator: "\n\n")
    }

    /// True when a download is a work to read, not an error page or an empty scan. Length
    /// does not decide it: a poem or a short speech is only a few hundred characters.
    static func isReadable(_ text: String) -> Bool {
        let opening = text.prefix(300).lowercased()
        guard !opening.contains("<!doctype html"), !opening.contains("<html") else { return false }
        return text.split(maxSplits: 20, whereSeparator: \.isWhitespace).count >= 20
    }

    /// Text ready to read from a raw download.
    static func prepared(_ raw: String, from source: TextSource) -> String {
        switch source {
        case .gutenberg: reflowed(strippingGutenbergBoilerplate(raw))
        case .internetArchive: reflowed(raw)
        case .aozora: AozoraText.parse(raw).text
        case .file: PlainText.paragraphs(raw)
        }
    }
}
