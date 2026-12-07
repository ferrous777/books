import Foundation

/// A few hundred words from a book, used as the text for a training exercise.
struct Passage: Equatable, Sendable {
    let words: [String]

    var wordCount: Int { words.count }
    var text: String { words.joined(separator: " ") }

    /// Used when the library is empty.
    static let sample = Passage.make(from: """
        The habit of reading quickly is built the same way as any other skill, by short and regular practice. \
        Most readers move their eyes in small jumps, stopping on nearly every word, and often jump backwards to \
        read a phrase again. Each stop takes about a quarter of a second, so fewer stops mean faster reading. \
        A trained reader takes in three or four words at each stop and seldom looks back. The exercises here \
        work on those habits one at a time. A moving guide sets a steady pace for the eyes to follow. Groups of \
        words train the eye to take in more at each stop. Hiding the words already read removes the temptation \
        to go back. Flashing words away from the centre widens the span the eye can use. Speed is only useful \
        with understanding, so a timed reading ends with a few questions about what was read. Practise for ten \
        minutes a day, and compare this week with last week, not today with yesterday.
        """, at: 0)

    /// Takes about `length` words starting at the sentence that holds `offset`, and ends
    /// at a sentence end so the passage reads whole.
    static func make(from text: String, at offset: Int, length: Int = 220) -> Passage {
        let words = FocusText.words(in: text)
        guard !words.isEmpty else { return Passage(words: []) }

        var start = FocusText.wordIndex(at: offset, in: words)
        while start > 0, !endsSentence(words[start - 1].text) {
            start -= 1
        }
        var end = min(start + length, words.count)
        // Run on to the end of the sentence, within reason.
        while end < words.count, end < start + length + 60, !endsSentence(words[end - 1].text) {
            end += 1
        }
        return Passage(words: words[start..<end].map(\.text))
    }

    /// The word indexes of each sentence.
    var sentences: [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        for (index, word) in words.enumerated() where Self.endsSentence(word) {
            ranges.append(start..<(index + 1))
            start = index + 1
        }
        if start < words.count {
            ranges.append(start..<words.count)
        }
        return ranges
    }

    static func endsSentence(_ word: String) -> Bool {
        guard let last = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]")).last else { return false }
        return ".!?".contains(last)
    }
}

/// A sentence from the passage with one word missing, and four words to choose from.
struct ClozeQuestion: Equatable, Sendable, Identifiable {
    let id: Int
    /// The sentence with the missing word shown as a blank.
    let prompt: String
    let choices: [String]
    let answer: String
}

enum Comprehension {
    /// Questions that check the passage was understood: each takes a sentence, removes one
    /// of its longer words, and offers it among three other words from the passage.
    static func questions(
        for passage: Passage, count: Int = 3, using generator: inout some RandomNumberGenerator
    ) -> [ClozeQuestion] {
        func bare(_ word: String) -> String {
            word.trimmingCharacters(in: .punctuationCharacters.union(.symbols)).lowercased()
        }
        // Longer words carry the meaning; short ones are guessable from grammar alone.
        let content = Array(Set(passage.words.map(bare).filter { $0.count >= 6 })).sorted()
        guard content.count >= 4 else { return [] }

        let candidates = passage.sentences
            .filter { $0.count >= 8 && $0.contains { bare(passage.words[$0]).count >= 6 } }
            .shuffled(using: &generator)
            .prefix(count)

        return candidates.enumerated().map { number, sentence in
            let targets = sentence.filter { bare(passage.words[$0]).count >= 6 }
            let target = targets.randomElement(using: &generator)!
            let answer = bare(passage.words[target])
            let prompt = sentence.map { $0 == target ? "_____" : passage.words[$0] }.joined(separator: " ")
            let wrong = content.filter { $0 != answer }.shuffled(using: &generator).prefix(3)
            return ClozeQuestion(
                id: number, prompt: prompt,
                choices: (Array(wrong) + [answer]).shuffled(using: &generator), answer: answer)
        }
        .sorted { $0.id < $1.id }
    }
}
