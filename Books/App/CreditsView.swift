import LanguageKitDictionary
import SwiftUI
import SwiftUIKit

/// Who the app's books and dictionaries come from, and the credit their licences ask for.
struct CreditsView: View {
    @Environment(\.dismiss) private var dismiss
    /// The app's dictionary, or why it cannot be used.
    var dictionary = JapaneseDictionary.shared

    var body: some View {
        NavigationStack {
            List {
                Section("Books") {
                    credit(
                        "Open Library", "The catalogue of books in every language that the search uses.",
                        link: "https://openlibrary.org")
                    credit(
                        "Project Gutenberg", "Proofread text of books out of copyright.",
                        link: "https://www.gutenberg.org")
                    credit(
                        "Internet Archive", "Scanned text of books out of copyright.",
                        link: "https://archive.org")
                    credit(
                        "Aozora Bunko (青空文庫)",
                        "Japanese books out of copyright in Japan, typed in and proofread by Aozora Bunko's volunteers. The catalogue and the text of every Japanese book come from it.",
                        link: "https://www.aozora.gr.jp")
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("JMdict and KANJIDIC2").textStyle(.bodyEmphasis)
                        Text(Self.attribution(from: dictionary))
                            .textStyle(.caption, color: .secondary)
                            .accessibilityIdentifier("credits.dictionary")
                        if let url = URL(string: "https://www.edrdg.org/edrdg/licence.html") {
                            Link("The EDRDG's licence", destination: url).font(.caption)
                        }
                    }
                    if case .failure = dictionary {
                        Label("The dictionary is missing from this copy of the app. Installing the app again should put it back.",
                              systemImage: "exclamationmark.triangle")
                            .textStyle(.caption, color: .danger)
                            .accessibilityIdentifier("credits.dictionaryMissing")
                    }
                } header: {
                    Text("Japanese dictionary")
                } footer: {
                    Text("Word meanings in study mode come from JMdict, and kanji readings and meanings from KANJIDIC2.")
                }
            }
            .navigationTitle("About and credits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// The credit the EDRDG's licence asks for, in the words the dictionary file carries.
    /// The same words are kept here for a copy of the app whose dictionary cannot be read:
    /// the credit is owed either way.
    static func attribution(from dictionary: Result<JapaneseDictionary, JapaneseDictionary.Failure>) -> String {
        (try? dictionary.get().attribution) ?? fallbackAttribution
    }

    static let fallbackAttribution = "This app uses the JMdict and KANJIDIC2 dictionary files. These files are the property of the Electronic Dictionary Research and Development Group, and are used in conformance with the Group's licence (https://www.edrdg.org/edrdg/licence.html)."

    private func credit(_ name: String, _ detail: String, link: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).textStyle(.bodyEmphasis)
            Text(detail).textStyle(.caption, color: .secondary)
            if let url = URL(string: link) {
                Link(link.replacingOccurrences(of: "https://", with: ""), destination: url).font(.caption)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
