import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// A book read from a file of the reader's own: an EPUB or a plain-text file.
struct ImportedBook: Equatable, Sendable {
    var title: String
    var author: String
    /// The book's language as a BCP 47 code, where the file says.
    var language: String?
    var content: BookContent

    enum Failure: Error, Equatable {
        /// Not an EPUB or a text file this app can read.
        case unreadable
        /// An EPUB locked with digital rights management.
        case protected
        /// A file with no text to read in it.
        case empty
        /// An EPUB that lists a chapter the file does not hold, or holds unreadably.
        case incomplete
        /// An EPUB whose text is more than the app will unpack.
        case tooBig

        var message: String {
            switch self {
            case .unreadable: "This file could not be read. Books can be opened from EPUB and plain-text files."
            case .protected: "This book is copy-protected, so its text cannot be read here."
            case .empty: "There is no text to read in this file."
            case .incomplete: "Part of this book is missing from the file, so it was not opened."
            case .tooBig: "This book is too big to open here."
            }
        }
    }

    /// The kinds of file that can be opened.
    static let contentTypes: [UTType] = [.epub, .plainText]

    /// The id of a book with this text. It is made from the text itself, so the same file
    /// opened on two devices is the same book, and its place and marks sync between them.
    var id: String {
        let digest = SHA256.hash(data: Data(content.text.utf8))
        return "file-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// The largest file read. A book's text is a few megabytes; an EPUB with pictures can be many more.
    static let sizeLimit = 200 * 1024 * 1024

    /// Reads a file the reader picked, off the main actor: unpacking a book takes a moment.
    static func read(contentsOf url: URL) async throws -> ImportedBook {
        try await Task.detached(priority: .userInitiated) {
            // A file picked from another app's folder is only readable inside this scope.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= sizeLimit, let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                throw Failure.unreadable
            }
            return try read(data, named: url.lastPathComponent)
        }.value
    }

    /// Reads a file's bytes as a book.
    /// - Parameter name: The file's name, which says what kind it is and, for a text
    ///   file, gives the book its title.
    static func read(_ data: Data, named name: String) throws -> ImportedBook {
        let file = name as NSString
        let stem = file.deletingPathExtension
        let book: ImportedBook
        // A zip archive whatever it is called, since an EPUB is one.
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) || file.pathExtension.lowercased() == "epub" {
            book = try EPUB.read(data, fallbackTitle: stem)
        } else {
            guard let text = PlainText.decoded(data) else { throw Failure.unreadable }
            book = ImportedBook(title: stem, author: "", language: nil, content: BookContent(text: PlainText.paragraphs(text)))
        }
        guard !book.content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
        return book
    }
}

/// Plain-text files: working out their encoding and their paragraphs.
enum PlainText {
    /// The text of a file, in whichever common encoding it was saved. `nil` for a file
    /// that is not text.
    static func decoded(_ data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        // Bytes that never occur in text mean a binary file.
        guard !data.prefix(4_096).contains(0) else { return nil }
        if let text = String(data: data, encoding: .utf8) {
            return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        }
        var converted: NSString?
        let suggested = [String.Encoding.shiftJIS, .japaneseEUC, .windowsCP1252, .isoLatin1].map { NSNumber(value: $0.rawValue) }
        let encoding = NSString.stringEncoding(
            for: data, encodingOptions: [.suggestedEncodingsKey: suggested, .allowLossyKey: false],
            convertedString: &converted, usedLossyConversion: nil)
        guard encoding != 0, let converted else { return nil }
        return converted as String
    }

    /// The text as the reader sets it: paragraphs separated by a blank line. A file with
    /// blank lines between its paragraphs may wrap its lines, which are joined; one
    /// without has a paragraph to a line.
    static func paragraphs(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let hasBlankLines = lines.drop { $0.allSatisfy(\.isWhitespace) }
            .reversed().drop { $0.allSatisfy(\.isWhitespace) }
            .contains { $0.allSatisfy(\.isWhitespace) }
        if hasBlankLines { return BookText.reflowed(normalized) }
        return lines
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

/// Reads the text of an EPUB: a zip archive of HTML chapters, with a package file that
/// names the book and lists its chapters in reading order.
enum EPUB {
    /// The most text, in bytes once unpacked, that a book's package file and chapters may
    /// come to together. The longest novels are a few megabytes; a file past this is not
    /// a book to read, and unpacking it could use up the device's memory.
    static let textBudget = 64 * 1024 * 1024

    /// - Parameter budget: The most the package file and chapters may unpack to, together.
    static func read(_ data: Data, fallbackTitle: String, budget: Int = textBudget) throws -> ImportedBook {
        let archive: ZipReader.Archive
        do {
            archive = try ZipReader.Archive(data)
        } catch {
            throw ImportedBook.Failure.unreadable
        }
        // Files are unpacked one at a time, and only those the book's own list names:
        // pictures, fonts and anything else in the archive stay packed.
        var remaining = budget
        func unpack(_ name: String) throws -> Data? {
            guard let item = archive.item(named: name) else { return nil }
            guard item.size <= remaining else { throw ImportedBook.Failure.tooBig }
            remaining -= item.size
            do {
                return try archive.data(for: item)
            } catch {
                throw ImportedBook.Failure.unreadable
            }
        }

        // Fonts may be scrambled in a book that is free to read; anything else locked is the text.
        if let encryption = try unpack("META-INF/encryption.xml"), isProtected(encryption) {
            throw ImportedBook.Failure.protected
        }
        guard let container = try unpack("META-INF/container.xml"),
              let packagePath = XMLScan.elements(named: "rootfile", in: container).first?["full-path"],
              let packageData = try unpack(packagePath) else {
            throw ImportedBook.Failure.unreadable
        }
        let package = Package(packageData)
        let folder = (packagePath as NSString).deletingLastPathComponent

        var content = BookContent(text: "")
        for href in package.chapters {
            // A chapter the book lists and the file lacks would leave a hole in the text,
            // and give the book the id of some other, shorter text.
            guard let chapter = try unpack(resolved(href, in: folder)), let markup = PlainText.decoded(chapter) else {
                throw ImportedBook.Failure.incomplete
            }
            let piece = MarkupText.content(of: markup)
            guard !piece.text.isEmpty else { continue }
            if !content.text.isEmpty { content.text += "\n\n" }
            let offset = content.text.utf16.count
            content.text += piece.text
            content.ruby += piece.ruby.map { RubySpan(location: $0.location + offset, length: $0.length, reading: $0.reading) }
        }
        return ImportedBook(
            title: package.title ?? fallbackTitle, author: package.author ?? "", language: package.language, content: content)
    }

    /// A chapter's path in the archive, from its address in the package file, which is
    /// relative to the package's folder and may be percent-encoded.
    static func resolved(_ href: String, in folder: String) -> String {
        let plain = href.split(separator: "#").first.map(String.init) ?? href
        let decoded = plain.removingPercentEncoding ?? plain
        var parts = folder.split(separator: "/").map(String.init)
        for part in decoded.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    /// The language of a book as the app keeps it: the bare language of a tag such as
    /// `en-GB`, in lower case. `nil` for a tag that names none, such as `und`.
    static func languageCode(_ tag: String) -> String? {
        let code = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        guard (2...3).contains(code.count), code.allSatisfy(\.isLetter), code != "und" else { return nil }
        return code
    }

    /// True when the archive says a chapter, not just a font, is encrypted.
    static func isProtected(_ encryption: Data) -> Bool {
        XMLScan.elements(named: "CipherReference", in: encryption).contains { reference in
            let name = (reference["URI"] ?? "").lowercased()
            return !["otf", "ttf", "ttc", "woff", "woff2"].contains((name as NSString).pathExtension)
        }
    }

    /// What the package file says: the book's name, and its chapters in reading order.
    struct Package {
        var title: String?
        var author: String?
        var language: String?
        /// The chapters' addresses, in reading order.
        var chapters: [String] = []

        init(_ data: Data) {
            let scan = XMLScan(data)
            title = scan.text(of: "title")
            author = scan.text(of: "creator")
            language = scan.text(of: "language").flatMap(EPUB.languageCode)
            var hrefs: [String: String] = [:]
            for item in scan.elements(named: "item") {
                guard let id = item["id"], let href = item["href"] else { continue }
                // Chapters are HTML, whatever their files are called. A package may list
                // pictures in its reading order too, which are passed over.
                let type = (item["media-type"] ?? "").lowercased()
                let kind = (href as NSString).pathExtension.lowercased()
                if type.contains("html") || (type.isEmpty && ["xhtml", "html", "htm", "xht"].contains(kind)) {
                    hrefs[id] = href
                }
            }
            chapters = scan.elements(named: "itemref").compactMap { $0["idref"].flatMap { hrefs[$0] } }
        }
    }
}

/// Reads the little XML an EPUB keeps its contents list in, by element name, whatever
/// namespace prefix the file uses.
struct XMLScan {
    private var found: [(name: String, attributes: [String: String], text: String)] = []

    init(_ data: Data) {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.parse()
        // A file cut short still gives what came before the damage.
        found = reader.found
    }

    static func elements(named name: String, in data: Data) -> [[String: String]] {
        XMLScan(data).elements(named: name)
    }

    /// The attributes of every element with a name, in the file's order.
    func elements(named name: String) -> [[String: String]] {
        found.filter { $0.name == name }.map(\.attributes)
    }

    /// The text inside the first element with a name that has any.
    func text(of name: String) -> String? {
        found.first { $0.name == name && !$0.text.isEmpty }?.text
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var found: [(name: String, attributes: [String: String], text: String)] = []
        private var open: [Int] = []

        private static func local(_ name: String) -> String {
            name.split(separator: ":").last.map(String.init) ?? name
        }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String] = [:]
        ) {
            var plain: [String: String] = [:]
            for (key, value) in attributes {
                plain[Self.local(key)] = value
            }
            open.append(found.count)
            found.append((Self.local(elementName), plain, ""))
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard let index = open.last else { return }
            found[index].text += string
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
            guard let index = open.popLast() else { return }
            found[index].text = found[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
