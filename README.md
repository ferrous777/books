# books

An iPhone and iPad e-reader for public-domain books. It finds books through Open Library, downloads their text from Project Gutenberg or the Internet Archive, and keeps your library and your place in each book in step across your devices.

Planned next: study mode for language learners, and Japanese.

## What works today

- **Library:** search Open Library for public-domain books and add them. Text comes from Project Gutenberg when the book is there, because it is proofread, and from the Internet Archive's scans otherwise. Text is stored on the device.
- **Reader:** pages sized to the screen, in a serif face, with adjustable type size. Swipe, tap a margin, or use the arrow keys to turn. Tap a word to put the cursor on it: the word is highlighted, and reading aloud and focus mode start from it. Your place is saved as you read.
- **Focus mode:** one word, or a phrase of up to four, at a time in the middle of the screen, from 100 to 900 words a minute. Speed and phrase length change while it plays; it pauses a little at commas and sentence ends, and hands its place back to the reader when closed.
- **Read aloud:** reads from the cursor, or the top of the page, a sentence at a time. It highlights the sentence being spoken, marks each word within it when the voice reports them, and turns the page itself. Tap a word while it reads and it carries on from there. It carries on with the screen locked, with play, pause and skip on the lock screen and headphones, and pauses for phone calls. Voice and speed are adjustable.
- **Training:** five speed-reading exercises on a passage from the book you are reading: follow a pacer, read in groups of three words, read with passed words hidden so there is no going back, catch words flashed either side of a dot, and a timed reading with fill-the-gap questions. Progress shows your measured speed, speed adjusted for understanding, and a daily streak.
- **iPhone and iPad:** on iPhone the library and reader are separate screens. On iPad the library is a sidebar beside the reader, the reader shows two pages side by side when it is wide enough in landscape, and each window opens its own book.
- **Sync:** the library and reading positions sync through iCloud's key-value store. A place is saved as a position in the text, not a page number, so it lands on the same words on a different screen. Book text is not synced; each device downloads its own copy on first open.

## Build

Open `Books.xcodeproj` in Xcode 27 and run the `Books` scheme. It needs iOS 26 or later and depends on [SwiftUIKit](https://github.com/ferrous777/SwiftUIKit) for its theme and [SpeechKit](https://github.com/ferrous777/SpeechKit) for speech. SpeechKit stores large files with Git LFS, so install `git-lfs` first; it also bundles a 330 MB neural voice model, which the app does not use yet.

```sh
xcodebuild -project Books.xcodeproj -scheme Books \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

Tests use fixed books and local storage; they never touch the network or iCloud. Sync on real devices needs a build signed with the iCloud key-value capability, which `Books.entitlements` requests.

## Layout

| Folder | Contents |
| --- | --- |
| `Books/App` | app entry point and the split-view root |
| `Books/Library` | catalog search, text download and clean-up, the library store, library and search screens |
| `Books/Reader` | pagination, page drawing, the reader |
| `Books/Focus` | focus mode |
| `Books/ReadAloud` | reading aloud through SpeechKit |
| `Books/Training` | speed-reading exercises and progress |
| `Books/Sync` | the key-value sync store |
| `BooksTests` | unit tests |

