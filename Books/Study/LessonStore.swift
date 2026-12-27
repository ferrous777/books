import LanguageKit
import CryptoKit
import Foundation
import SwiftUI

/// A sentence's explanation as it is kept on the device.
struct SavedLesson: Codable, Equatable, Sendable {
    /// The sentence explained, so a saved file can be read on its own.
    var sentence: String
    /// BCP 47 code of the sentence's language.
    var language: String
    var lesson: SentenceLesson
    var savedAt: Date
    /// Explanations the reader turned down for this sentence, oldest first, kept so they
    /// can be looked at later and the prompts improved.
    var rejected: [RejectedLesson] = []
}

/// An explanation the reader asked to have written again.
struct RejectedLesson: Codable, Equatable, Sendable {
    var lesson: SentenceLesson
    /// What the reader said was wrong with it. Empty when they did not say.
    var note: String
    var rejectedAt: Date
}

/// Keeps each sentence's explanation, so it is written once and is there the next time the
/// reader meets the sentence, whether or not the model is available then. One small file
/// for each sentence, in a folder for each book.
///
/// AIKit has a cache of its own, but it lives in the Caches folder, which the system empties
/// when space is short, and it is keyed by the whole prompt, so it forgets every explanation
/// when the prompt's wording changes. Nor does it keep the explanations the reader turned down.
///
/// Lessons sync to the reader's other devices through `LessonSync`.
struct LessonStore: Sendable {
    let directory: URL
    private let now: @Sendable () -> Date
    /// Told the sync key of each lesson saved, to send it to the reader's other devices.
    private let onSave: @Sendable (String) -> Void

    init(
        directory: URL = URL.applicationSupportDirectory.appending(path: "StudyLessons"),
        now: @escaping @Sendable () -> Date = { .now },
        onSave: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.directory = directory
        self.now = now
        self.onSave = onSave
    }

    /// The saved explanation of a sentence in a book, if there is one.
    func lesson(bookID: String, sentence: String, language: TextLanguage) -> SavedLesson? {
        guard let data = try? Data(contentsOf: url(bookID: bookID, sentence: sentence, language: language)) else {
            return nil
        }
        return try? JSONDecoder().decode(SavedLesson.self, from: data)
    }

    /// Saves a sentence's explanation in place of any saved before.
    /// - Parameter rejectionNote: When this explanation was written because the reader turned
    ///   the saved one down, what they said was wrong with it (which may be nothing). The
    ///   one turned down is kept with the note. `nil` when nothing was turned down.
    @discardableResult
    func save(
        _ lesson: SentenceLesson, bookID: String, sentence: String, language: TextLanguage,
        rejectionNote: String? = nil
    ) throws -> SavedLesson {
        var rejected: [RejectedLesson] = []
        if let old = self.lesson(bookID: bookID, sentence: sentence, language: language) {
            rejected = old.rejected
            if let rejectionNote {
                rejected.append(RejectedLesson(lesson: old.lesson, note: rejectionNote, rejectedAt: now()))
            }
        }
        let saved = SavedLesson(
            sentence: sentence, language: language.rawValue, lesson: lesson, savedAt: now(), rejected: rejected)
        let url = url(bookID: bookID, sentence: sentence, language: language)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: url, options: .atomic)
        onSave("\(Self.folderName(bookID: bookID)).\(Self.key(sentence: sentence, language: language))")
        return saved
    }

    /// The name a sentence's explanation is filed under: a hash of its language and words.
    /// Spacing does not count, so text that is laid out again keeps its explanations, and
    /// the place in the book does not count, so another edition of the same book does too.
    static func key(sentence: String, language: TextLanguage) -> String {
        hash("\(language.rawValue)\n\(StudyText.flattened(sentence))")
    }

    /// A book ID as a folder name. Book IDs are short and plain; anything else is hashed.
    static func folderName(bookID: String) -> String {
        let plain = !bookID.isEmpty && bookID.utf8.count <= 64
            && bookID.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }
        return plain ? bookID : hash(bookID)
    }

    private func url(bookID: String, sentence: String, language: TextLanguage) -> URL {
        directory
            .appending(path: Self.folderName(bookID: bookID), directoryHint: .isDirectory)
            .appending(path: "\(Self.key(sentence: sentence, language: language)).json", directoryHint: .notDirectory)
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Syncs the saved lessons between the reader's devices. A lesson's key is its book's folder
/// and its file's name, joined by a dot, which neither has in it. Of two copies of a lesson
/// the one saved last is kept.
@MainActor
final class LessonSync: CloudParticipant {
    static let cloudKind = "lesson"
    let store: LessonStore

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "StudyLessons"), cloud: any CloudSync) {
        store = LessonStore(directory: directory, onSave: { key in
            Task { @MainActor in cloud.changed(kind: Self.cloudKind, key: key) }
        })
        cloud.register(self, kind: Self.cloudKind)
    }

    private func url(forKey key: String) -> URL? {
        let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts.contains(where: { $0.contains("/") || $0.hasPrefix(".") }) else { return nil }
        return store.directory
            .appending(path: parts[0], directoryHint: .isDirectory)
            .appending(path: "\(parts[1]).json", directoryHint: .notDirectory)
    }

    private func savedAt(_ data: Data) -> Date? {
        (try? JSONDecoder().decode(SavedLesson.self, from: data))?.savedAt
    }

    func cloudKeys() -> [String] {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(atPath: store.directory.path)) ?? []
        return folders.flatMap { folder in
            let files = (try? manager.contentsOfDirectory(atPath: store.directory.appending(path: folder).path)) ?? []
            return files.filter { $0.hasSuffix(".json") }.map { "\(folder).\($0.dropLast(".json".count))" }
        }
    }

    func cloudPayload(forKey key: String) -> CloudPayload? {
        guard let url = url(forKey: key), let data = try? Data(contentsOf: url), let date = savedAt(data) else { return nil }
        return CloudPayload(modified: date, data: data)
    }

    func received(_ payload: CloudPayload, forKey key: String) {
        guard let url = url(forKey: key), let data = payload.data, let theirs = savedAt(data) else { return }
        if let ours = (try? Data(contentsOf: url)).flatMap(savedAt), ours >= theirs { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    func removed(key: String) {
        guard let url = url(forKey: key) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

extension EnvironmentValues {
    @Entry var lessonStore = LessonStore()
}
