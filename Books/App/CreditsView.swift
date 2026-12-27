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
                Section {
                    Text(Self.versionLine()).textStyle(.bodyEmphasis)
                        .accessibilityIdentifier("credits.version")
                }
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
                        Text("Words and kanji").textStyle(.bodyEmphasis)
                        Text(Self.attribution(from: dictionary))
                            .textStyle(.caption, color: .secondary)
                            .accessibilityIdentifier("credits.dictionary")
                        if let url = URL(string: "https://www.edrdg.org/edrdg/licence.html") {
                            Link("The EDRDG's licence", destination: url).font(.caption)
                        }
                        if let url = URL(string: "https://kanjivg.tagaini.net") {
                            Link("KanjiVG", destination: url).font(.caption)
                        }
                        if let url = URL(string: "https://en.wiktionary.org") {
                            Link("Wiktionary", destination: url).font(.caption)
                        }
                        if let url = URL(string: "https://creativecommons.org/licenses/by-sa/4.0/") {
                            Link("The Creative Commons Attribution-ShareAlike licence", destination: url).font(.caption)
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
                    Text("Word meanings in study mode come from JMdict, and kanji readings and meanings from KANJIDIC2. The parts of kanji come from KanjiVG, their older forms from Unicode, and their origins from Wiktionary, shortened.")
                }
                Section {
                    credit(
                        "Kokoro", "The neural voices for reading aloud are Kokoro-82M, converted for Core ML by FluidInference, both used under the Apache 2.0 licence. Their English word timing is adapted from kokoro-ios, used under the MIT licence. The texts are under Licences.",
                        link: "https://huggingface.co/hexgrad/Kokoro-82M")
                    NavigationLink("Licences") { LicenseListView() }
                        .accessibilityIdentifier("credits.licences")
                } header: {
                    Text("Built with")
                } footer: {
                    Text("Study mode's translations and lessons are written on this device by Apple Intelligence. They can be wrong.")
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

    /// The credits the dictionary's sources ask for, in the words the dictionary file carries.
    /// The same words are kept here for a copy of the app whose dictionary cannot be read:
    /// the credit is owed either way.
    static func attribution(from dictionary: Result<JapaneseDictionary, JapaneseDictionary.Failure>) -> String {
        (try? dictionary.get().attribution) ?? fallbackAttribution
    }

    static let fallbackAttribution = """
        This app uses the JMdict and KANJIDIC2 dictionary files. These files are the property of the Electronic Dictionary Research and Development Group, and are used in conformance with the Group's licence (https://www.edrdg.org/edrdg/licence.html).

        Kanji components are from KanjiVG (https://kanjivg.tagaini.net), copyright Ulrich Apel, under the Creative Commons Attribution-ShareAlike 3.0 licence (https://creativecommons.org/licenses/by-sa/3.0/).

        Older forms of kanji are from the Unicode Han Database, copyright Unicode, Inc. (https://www.unicode.org/license.txt).

        Kanji origins are adapted and shortened from Wiktionary (https://en.wiktionary.org), by its contributors, under the Creative Commons Attribution-ShareAlike 4.0 licence (https://creativecommons.org/licenses/by-sa/4.0/), as extracted by Wiktextract (https://kaikki.org).
        """

    /// "Books 1.0 (12)", from the app's own Info.plist.
    static func versionLine(info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> String {
        let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? "Books"
        let version = info["CFBundleShortVersionString"] as? String
        let build = info["CFBundleVersion"] as? String
        switch (version, build) {
        case let (version?, build?): return "\(name) \(version) (\(build))"
        case let (version?, nil): return "\(name) \(version)"
        default: return name
        }
    }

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

/// A licence text bundled with the app, so it can be read without a connection.
struct BundledLicense: Identifiable, Equatable {
    /// The project the licence covers, such as "MisakiSwift".
    var name: String
    var url: URL
    var id: String { name }

    /// Licence files are bundled as `License-<project>.txt`.
    static let prefix = "License-"

    /// Every licence text in a bundle, by project name.
    static func all(in bundle: Bundle = .main) -> [BundledLicense] {
        (bundle.urls(forResourcesWithExtension: "txt", subdirectory: nil) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) }
            .map { BundledLicense(name: String($0.deletingPathExtension().lastPathComponent.dropFirst(prefix.count)), url: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var text: String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? "This licence could not be read."
    }
}

/// The licences of the projects the app is built with, each with its full text.
struct LicenseListView: View {
    private let licenses = BundledLicense.all()

    var body: some View {
        List(licenses) { license in
            NavigationLink(license.name) {
                ScrollView {
                    Text(license.text)
                        .font(.system(.footnote, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .textSelection(.enabled)
                }
                .navigationTitle(license.name)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }
}
