| `Books/Library` | catalog search (Open Library and Aozora Bunko), text download and clean-up, Aozora's markup, reading EPUB and text files, the library store, library and search screens || `Books/Marks` | bookmarks, highlights and notes: the store that syncs them, and their list |
# books

An iPhone and iPad e-reader for public-domain books, in English and in Japanese. It finds books through Open Library and Aozora Bunko, downloads their text from Project Gutenberg, the Internet Archive or Aozora Bunko, and keeps your library and your place in each book in step across your devices.

## What works today

- **Library:** search Open Library for public-domain books and add them. Text comes from Project Gutenberg when the book is there, because it is proofread, and from the Internet Archive's scans otherwise. Text is stored on the device.
- **Your own files:** "Open a file" in the library opens an EPUB or a plain-text file from Files, for books that are not in the public domain. It is read with the same reader, focus mode, read-aloud, study mode, training and marks as any other book. An EPUB gives its title, author, language, chapters in reading order and any furigana; a text file takes its name as its title. Copy-protected EPUBs cannot be read and say so. The book's text, record, place and marks sync to your other devices through your own iCloud.
- **Japanese books:** the same search finds the works of Aozora Bunko (青空文庫), typed in kanji, kana or Latin letters ("夏目漱石", "こころ", "kokoro"); each result says where its text comes from. Aozora's catalogue is downloaded once, kept on the device and refreshed monthly, and only works out of copyright are listed. A Japanese book is set in a Mincho face on evenly spaced lines, with the furigana of its source above the kanji, and can be set vertically: columns from right to left, pages turning the other way. Furigana and vertical text are in the reader's text menu. Words are found with Apple's NaturalLanguage framework, so a tap marks one word, focus mode shows a word at a time with its speed counted in characters, and reading aloud uses a Japanese voice and marks whole words.
- **Reader:** pages sized to the screen, in a serif face, with adjustable type size. Swipe, tap a margin, or use the arrow keys to turn. Tap a word to put the cursor on it: the word is highlighted, and reading aloud, focus mode and study mode start from it. Press and hold a word to look it up in the system dictionary. Your place is saved as you read.
- **Bookmarks, highlights and notes:** the bookmark button under the page bookmarks the page, highlights the sentence the cursor is in (or the one being read aloud), and adds a note to a highlight. Highlights are drawn on the page; a bookmarked page shows a bookmark beside its number. "Show all" lists a book's bookmarks, highlights and notes in the order they come, and tapping one opens the book there. Each is kept as a place in the text, not a page number, so it stays on its words at any type size and on every device.
- **Focus mode:** one word, or a phrase of up to four, at a time in the middle of the screen, from 100 to 900 words a minute. Speed and phrase length change while it plays; it pauses a little at commas and sentence ends, and hands its place back to the reader when closed.
- **Read aloud:** reads from the cursor, or the top of the page, a sentence at a time. It highlights the sentence being spoken, marks each word within it as the voice reaches it, and turns the page itself. Tap a word while it reads and it carries on from there. It carries on with the screen locked and while you use another app, with play, pause and skip on the lock screen and headphones, and pauses for phone calls. Voice and speed are adjustable. The voices are the device's own and, for English and Japanese, the Kokoro neural voices, which run on the device's CPU with Core ML, using a model (138 MB) downloaded the first time one is chosen; the voice sheet shows the download's progress, and why it failed if it does. The voice you choose stays until you choose another; if it is removed from the device, the best one there reads instead. A neural voice makes the next few sentences while one is spoken, locked or not, so there is no gap between them. A Japanese neural voice's word marks are estimates.
- **Study mode in Japanese:** each sentence is read aloud, then explained for a learner: every word with its reading, dictionary form and meanings, every kanji with its meanings, on and kun readings, school year, stroke count, old JLPT level and a few common words that use it, and on a tap its radical, parts, older form, readings in names and origin, then a translation and a short lesson on the sentence's grammar. Words and kanji come from the bundled dictionary (JMdict and KANJIDIC2, with kanji parts from KanjiVG and origins from Wiktionary), so they are there without Apple Intelligence; the translation, the grammar lesson and the notes marked "here" are written on the device by Apple Intelligence, which is given the dictionary's meanings to go by.
- **Study mode:** for English books, one sentence at a time. It reads the sentence aloud, then explains it: the sentence in plain English, its hard or old-fashioned words, and the constructions that make it hard to follow. It stays on the sentence until you move on; you can hear it again or go back a sentence, and it hands its place back to the reader when closed. Explanations are written on the device by Apple Intelligence, so they need a device that has it turned on; without it, study mode says so and still reads each sentence. Each explanation is written once and saved on the device for the next time you meet the sentence. If one is wrong or unhelpful, ask for another, with a note of what was wrong if you like.
- **Training:** five speed-reading exercises on a passage from the book you are reading: follow a pacer, read in groups of three words, read with passed words hidden so there is no going back, catch words flashed either side of a dot, and a timed reading with fill-the-gap questions. Progress shows your measured speed, speed adjusted for understanding, and a daily streak.
- **Reading statistics:** time read each day, pages read, books finished and reading speed, shown under Training beside training progress, with a chart of the last seven days and a count of days running. Time is counted while a book is open in front of you; a page left open for more than five minutes is taken for a reader who walked away. A page counts once you move on from it, speed is measured only from pages you turn yourself (not while reading aloud), and Japanese is counted in characters. A book is finished when you read up to its last page. A Home Screen widget, small or medium, shows today's time and pages, the week's time, books finished and speed.
- **iPhone and iPad:** on iPhone the library and reader are separate screens. On iPad the library is a sidebar beside the reader, the reader shows two pages side by side when it is wide enough in landscape, and each window opens its own book.
- **Sync:** the library, reading positions, bookmarks, highlights, notes and reading settings sync through iCloud's key-value store. The text of books from your own files, reading statistics, training sessions and study lessons sync through your private CloudKit database. Statistics add up the reading on all your devices. A place is saved as a position in the text, not a page number, so it lands on the same words on a different screen. Marks made on two devices before they hear of each other are all kept: a book's marks are merged one by one, the later change to each winning. A book from a catalogue is downloaded again on each device. The voice and the last book opened stay on each device. A library belongs to the first Apple Account it syncs with. Under a different account it stays on the device and nothing syncs, unless you choose to use it with that account. Erasing Books' data in iCloud's settings leaves what is on the device, and only later changes go up.

## Privacy

Books tracks nobody and collects nothing. It sends search terms to Open Library, and searches a downloaded copy of Aozora Bunko's catalogue on your device. Book text is downloaded from Project Gutenberg, the Internet Archive and Aozora Bunko, and the neural voices' model from Hugging Face; none of them is told who you are. A file you open is read on the device. Your library, the text of books from your own files, reading positions, bookmarks, highlights, notes, reading settings, reading statistics, training sessions and study lessons sync through your own iCloud, in storage only your Apple Account can open. Study lessons are written on the device. The widget reads their figures, with no titles or text, from storage only the app and its widget share. `Books/PrivacyInfo.xcprivacy` says the same for the App Store: no tracking, no data collected, and `UserDefaults` used only by the app itself (reason CA92.1) and by its widget through their app group (1C8F.1). The widget has its own manifest.

## Build

Install `git-lfs` before cloning (`brew install git-lfs`, then `git lfs install`): the Japanese dictionary, `Books/Resources/dictionary.sqlite` (72.6 MB), is stored with Git LFS, and so are files in SpeechKit. Without it the clone holds a small pointer file in the dictionary's place; the app then says the dictionary cannot be read, and `git lfs pull` fetches it.

Open `Books.xcodeproj` in Xcode 27 and run the `Books` scheme. It needs iOS 26 or later and depends on [SwiftUIKit](https://github.com/ferrous777/SwiftUIKit) for its theme, [SpeechKit](https://github.com/ferrous777/SpeechKit) for speech and [LanguageKit](https://github.com/ferrous777/LanguageKit), built on [AIKit](https://github.com/ferrous777/AIKit), for study mode's explanations. The neural voices' model (138 MB, Kokoro-82M compiled for Core ML) is not in the app: SpeechKit downloads it the first time a neural voice is chosen, and deletes the 327 MB MLX model earlier versions used.

```sh
xcodebuild -project Books.xcodeproj -scheme Books \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

Tests use fixed books and local storage; they never touch the network or iCloud. The Japanese tests read works and catalogue rows saved from Aozora Bunko (`BooksTests/Fixtures`) and look words up in the real bundled dictionary. Three study-mode tests ask Apple's on-device model for real explanations. They run on a Mac with Apple Intelligence turned on, in a simulator that can use the Mac's model: on macOS 27 the iOS 27 simulator can, while the iOS 26.5 simulator reports the model as available and then fails every request. Anywhere else they are skipped and say why. Sync on real devices needs a build signed with the iCloud key-value and CloudKit capabilities and push notifications, which `Books.entitlements` requests. Before a TestFlight or App Store build, deploy the `iCloud.com.psion.books` schema (record type `Item`) to Production in the CloudKit Console, or nothing syncs through CloudKit there. The widget needs the app group `group.com.psion.books`, which `Books.entitlements` and `BooksWidget.entitlements` request; without it the app keeps its statistics and the widget shows none.

## Layout

| Folder | Contents |
| --- | --- |
| `Books/App` | app entry point and the split-view root |
| `Books/Library` | catalog search (Open Library and Aozora Bunko), text download and clean-up, Aozora's markup, the library store, library and search screens |
| `Books/Reader` | pagination, page drawing, Japanese words, sentences and page setting, the reader |
| `Books/Resources` | the Japanese dictionary, and the table of JIS X 0213 characters Aozora's files refer to |
| `Books/Focus` | focus mode |
| `Books/ReadAloud` | reading aloud through SpeechKit |
| `Books/Study` | study mode: sentence stepping, explanations through LanguageKit, word and kanji notes from LanguageKit's dictionary reader, and the saved explanations |
| `Books/Training` | speed-reading exercises and progress |
| `Books/Sync` | sync through iCloud: the key-value store, CloudKit and the reading settings |
| `Books/Reading` | reading statistics: timing a stretch of reading, and the store of each day's figures |
| `Shared` | what the app and its widget both use: the figures the widget shows |
| `BooksWidget` | the Home Screen widget |
| `BooksTests` | unit tests |
| `tools/jisx0213` | makes the JIS X 0213 table |

## The Japanese dictionary

`Books/Resources/dictionary.sqlite` is read by `LanguageKitDictionary`, a library in [LanguageKit](https://github.com/ferrous777/LanguageKit) (1.4.0 or later); the app opens it read-only with `JapaneseDictionary.bundled()`. The file is built from the EDRDG's JMdict and KANJIDIC2 files, KanjiVG, Unihan and Wiktionary by the tool in LanguageKit's [`Tools/dictionary`](https://github.com/ferrous777/LanguageKit/tree/main/Tools/dictionary), and is copied into the app as it is. To rebuild it, download the files named here (that tool's README links to each) and run, in a clone of LanguageKit:

```sh
cd Tools/dictionary
cargo run --release -- --jmdict JMdict_e.gz --kanjidic kanjidic2.xml.gz \
  --kanjivg kanjivg.xml.gz --unihan Unihan_Variants.txt \
  --wiktionary kaikki.org-dictionary-Japanese.jsonl.gz \
  --wiktionary kaikki.org-dictionary-Chinese.jsonl.gz \
  --wiktionary kaikki.org-dictionary-Translingual.jsonl.gz \
  --out <path to books>/Books/Resources/dictionary.sqlite --app
```

Leaving out KanjiVG, Unihan or Wiktionary still makes a working file, but without the parts, older forms or origins of kanji; the tests notice. `--app` builds the copy for the app: it leaves out the English full-text index, which the app never searches (a fifth of the full file), and adds `kanji_words`, the commonest words written with each kanji. Commit the result as usual; `.gitattributes` sends it to Git LFS.

`Books/Resources/jisx0213.tsv` maps places in JIS X 0213 to characters, for the notes in Aozora's files on characters their character set lacks. `swift tools/jisx0213/make-table.swift > Books/Resources/jisx0213.tsv` remakes it on a Mac.

## Credits

- Japanese books and their catalogue: [Aozora Bunko](https://www.aozora.gr.jp) (青空文庫), typed in and proofread by its volunteers.
- Japanese dictionary: this app uses the JMdict and KANJIDIC2 dictionary files. These files are the property of the [Electronic Dictionary Research and Development Group](https://www.edrdg.org), and are used in conformance with the Group's [licence](https://www.edrdg.org/edrdg/licence.html).
- Kanji parts: [KanjiVG](https://kanjivg.tagaini.net), copyright Ulrich Apel, [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/). Older forms: the Unicode Han Database, under the [Unicode licence](https://www.unicode.org/license.txt). Origins: adapted and shortened from [Wiktionary](https://en.wiktionary.org), [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), as extracted by [Wiktextract](https://kaikki.org).
- Neural voices: [Kokoro-82M](https://huggingface.co/hexgrad/Kokoro-82M) by hexgrad, converted for Core ML by [FluidInference](https://huggingface.co/FluidInference/kokoro-82m-coreml), both [Apache 2.0](https://www.apache.org/licenses/LICENSE-2.0). English phonemes from [MisakiSwift](https://github.com/mlalma/MisakiSwift) (Apache 2.0), with `MToken` from [MLXUtilsLibrary](https://github.com/mlalma/MLXUtilsLibrary) (Apache 2.0); English word timing adapted from [kokoro-ios](https://github.com/mlalma/kokoro-ios) (MIT).
- Catalogue and text of other books: [Open Library](https://openlibrary.org), [Project Gutenberg](https://www.gutenberg.org) and the [Internet Archive](https://archive.org).

The app shows these under About and credits, on the library screen.

