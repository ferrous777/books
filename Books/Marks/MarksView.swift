import SwiftUI
import SwiftUIKit

/// A book's bookmarks and highlights, in the order they come in the text. Tapping one
/// opens the book there.
struct MarksView: View {
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(MarkStore.self) private var marks
    let bookID: String
    let text: String
    /// The page a text offset is on, counting from one, as the book is laid out now.
    let pageNumber: (Int) -> Int?
    /// Opens the book at a mark.
    let open: (Mark) -> Void
    @State private var editing: Mark?

    var body: some View {
        NavigationStack {
            List {
                let bookmarks = marks.bookmarks(in: bookID)
                let highlights = marks.highlights(in: bookID)
                if !bookmarks.isEmpty {
                    Section("Bookmarks") {
                        ForEach(bookmarks) { row($0) }
                            .onDelete { offsets in offsets.map { bookmarks[$0] }.forEach(marks.remove) }
                    }
                }
                if !highlights.isEmpty {
                    Section("Highlights and notes") {
                        ForEach(highlights) { mark in
                            row(mark)
                                .swipeActions(edge: .leading) {
                                    Button(mark.note == nil ? "Add a note" : "Edit note", systemImage: "square.and.pencil") {
                                        editing = mark
                                    }
                                    .tint(theme.colors.fill.primary)
                                }
                        }
                        .onDelete { offsets in offsets.map { highlights[$0] }.forEach(marks.remove) }
                    }
                }
            }
            .overlay {
                if marks.marks(in: bookID).isEmpty {
                    ContentUnavailableView(
                        "Nothing marked yet", systemImage: "bookmark",
                        description: Text("Bookmark a page, or tap a word and highlight its sentence, from the bookmark button under the page."))
                }
            }
            .navigationTitle("Bookmarks and highlights")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $editing) { mark in
                NoteEditor(mark: mark, quote: MarkText.excerpt(for: mark, in: text))
            }
        }
    }

    private func row(_ mark: Mark) -> some View {
        Button {
            open(mark)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                Text(MarkText.excerpt(for: mark, in: text))
                    .textStyle(.body)
                    .lineLimit(3)
                if let note = mark.note {
                    Label(note, systemImage: "note.text")
                        .textStyle(.caption)
                }
                Text(place(of: mark))
                    .textStyle(.caption, color: .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("marks.row")
    }

    /// Where a mark is: its page in the current layout, and how far through the book.
    private func place(of mark: Mark) -> String {
        let length = max(text.utf16.count, 1)
        let percent = (Double(mark.start) / Double(length)).formatted(.percent.precision(.fractionLength(0)))
        guard let page = pageNumber(mark.start) else { return percent }
        return "Page \(page) · \(percent)"
    }
}

/// Writes or changes the note on a highlight.
struct NoteEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MarkStore.self) private var marks
    let mark: Mark
    /// The highlighted words, shown above the note.
    let quote: String
    @State private var note: String
    /// True once saving found the highlight gone, removed on another device meanwhile.
    @State private var isGone = false
    @FocusState private var isWriting: Bool

    init(mark: Mark, quote: String) {
        self.mark = mark
        self.quote = quote
        _note = State(initialValue: mark.note ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if isGone {
                    Section {
                        Label("This highlight was removed on another device, so the note could not be saved. It is still here to copy.",
                              systemImage: "exclamationmark.triangle")
                            .textStyle(.caption, color: .danger)
                            .accessibilityIdentifier("note.gone")
                    }
                }
                Section {
                    Text(quote)
                        .textStyle(.caption, color: .secondary)
                }
                Section {
                    TextField("Note", text: $note, axis: .vertical)
                        .lineLimit(4...12)
                        .focused($isWriting)
                        .accessibilityIdentifier("note.text")
                } footer: {
                    if note.count > Mark.noteLimit {
                        Text("A note holds \(Mark.noteLimit) characters. This one will be cut short.")
                    }
                }
                if mark.note != nil, !isGone {
                    Section {
                        Button("Remove note", role: .destructive) {
                            marks.setNote(nil, for: mark)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(mark.note == nil ? "Add a note" : "Edit note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        // A note that cannot be saved stays on screen, not lost with the sheet.
                        if marks.setNote(note, for: mark) {
                            dismiss()
                        } else {
                            isGone = true
                        }
                    }
                    .disabled(isGone)
                }
            }
            .onAppear { isWriting = true }
        }
        .presentationDetents([.medium, .large])
    }
}
