import LanguageKitDictionary
import SwiftUI
import SwiftUIKit

/// Where a kanji comes from: its radical and parts, how it was once written, how it came to
/// be, and its readings in names. Closed until the reader asks, so the notes on a sentence
/// stay short.
struct KanjiHistorySection: View {
    @Environment(\.theme) private var theme
    let kanji: KanjiDetail
    /// The kanji whose sections are open. Kept by the screen, not here: this view is made
    /// again when the lesson arrives, and what the reader was reading must stay open.
    @Binding var openKanji: Set<String>

    private var isOpen: Binding<Bool> {
        Binding {
            openKanji.contains(kanji.literal)
        } set: { open in
            if open { openKanji.insert(kanji.literal) } else { openKanji.remove(kanji.literal) }
        }
    }

    var body: some View {
        if KanjiHistoryView.hasContent(for: kanji) {
            DisclosureGroup(isExpanded: isOpen) {
                KanjiHistoryView(kanji: kanji)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, theme.spacing.stack.tight)
            } label: {
                // Named on the heading alone, so VoiceOver reads what is inside as it is.
                Text("Origin and parts").studyText(.subheadline.weight(.semibold))
                    .accessibilityLabel("Origin and parts of \(kanji.literal)")
                    .accessibilityIdentifier("study.kanjiHistory.\(kanji.literal)")
            }
        }
    }
}

struct KanjiHistoryView: View {
    @Environment(\.theme) private var theme
    let kanji: KanjiDetail

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.regular) {
            ForEach(Self.facts(about: kanji), id: \.title) { fact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fact.title).studyText(.caption.weight(.semibold), secondary: true)
                    Text(fact.detail).studyText(.subheadline)
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(kanji.origins, id: \.character) { origin in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.title(for: origin, of: kanji)).studyText(.caption.weight(.semibold), secondary: true)
                    if let kind = Self.explanation(of: origin) {
                        Text(kind).studyText(.subheadline.weight(.semibold))
                    }
                    Text(origin.text).studyText(.subheadline)
                    if let source = origin.source {
                        Link("\(origin.character) on Wiktionary", destination: source).font(.caption)
                    }
                }
            }
        }
        // Kanji are drawn as Japan writes them, not as China does.
        .environment(\.locale, Locale(identifier: "ja"))
    }

    struct Fact: Equatable {
        var title: String
        var detail: String
    }

    static func hasContent(for kanji: KanjiDetail) -> Bool {
        !kanji.origins.isEmpty || !facts(about: kanji).isEmpty
    }

    /// What the dictionary knows of a kanji's make-up, leaving out what it does not.
    static func facts(about kanji: KanjiDetail) -> [Fact] {
        var facts: [Fact] = []
        if let radical = kanji.radical {
            let name = radical.names.first.map { ", \($0)" } ?? ""
            facts.append(Fact(title: "Radical", detail: "\(radical.symbol) \(radical.meaning)\(name) (no. \(radical.number))"))
        }
        if !kanji.components.isEmpty {
            facts.append(Fact(title: "Parts", detail: kanji.components.map(line).joined(separator: " + ")))
        }
        if !kanji.olderForms.isEmpty {
            facts.append(Fact(
                title: kanji.olderForms.count == 1 ? "Older form" : "Older forms",
                detail: kanji.olderForms.joined(separator: "、")))
        }
        if !kanji.nameReadings.isEmpty {
            facts.append(Fact(title: "Readings in names", detail: kanji.nameReadings.joined(separator: "、")))
        }
        if let frequency = kanji.frequency {
            facts.append(Fact(title: "Use", detail: "No. \(frequency) of the kanji most used in newspapers"))
        }
        return facts
    }

    /// A part, as "亻 (人, person)".
    static func line(for component: KanjiDetail.Component) -> String {
        let notes = [component.standardForm ?? "", component.meaning].filter { !$0.isEmpty }
        return notes.isEmpty ? component.symbol : "\(component.symbol) (\(notes.joined(separator: ", ")))"
    }

    /// A simplified kanji is explained by the form it had, so the title says which.
    static func title(for origin: KanjiDetail.Origin, of kanji: KanjiDetail) -> String {
        origin.character == kanji.literal ? "Origin" : "Origin of \(origin.character)"
    }

    /// The class of a character in plain words: the source's own terms are a scholar's.
    static func explanation(of origin: KanjiDetail.Origin) -> String? {
        let kind: String? = switch origin.kind {
        case .pictograph: "A picture of a thing"
        case .ideograph: "A sign for an idea"
        case .compound: "Meanings put together"
        case .phonoSemantic: "One part for meaning, one for sound"
        case .loan: "Borrowed for its sound"
        case nil: nil
        }
        // A guess is not told as a fact.
        let told = origin.isUncertain ? kind.map { "Possibly: \($0.prefix(1).lowercased() + $0.dropFirst())" } : kind
        let parts = [told, origin.isMadeInJapan ? "Made in Japan" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
