import SwiftUI
import SwiftUIKit

/// The paged reading view for one book. One page on iPhone and in portrait; a two-page
/// spread on a wide screen.
struct ReaderView: View {
    @Environment(\.theme) private var theme
    @Environment(LibraryStore.self) private var library
    @AppStorage("reader.fontSize") private var fontSize = 19.0
    @State private var model: ReaderModel
    @State private var turnsForward = true
    @State private var isFocusing = false

    private let book: Book

    init(book: Book, library: LibraryStore) {
        self.book = book
        _model = State(initialValue: ReaderModel(bookID: book.id, library: library))
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = SpreadLayout(container: proxy.size, margin: theme.spacing.inset.spacious)
            content(layout)
                .onChange(of: layout, initial: true) { _, layout in apply(layout) }
                .onChange(of: fontSize) { _, _ in apply(layout) }
        }
        .background(theme.colors.background.canvas)
        .navigationTitle(book.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task { await model.load() }
        .fullScreenCover(isPresented: $isFocusing) {
            FocusView(title: book.title, text: model.text, startOffset: model.offset) { offset in
                model.show(offset: offset)
            }
        }
    }

    @ViewBuilder
    private func content(_ layout: SpreadLayout) -> some View {
        switch model.state {
        case .loading:
            ProgressView("Opening book")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed:
            ContentUnavailableView {
                Label("Couldn't open this book", systemImage: "wifi.slash")
            } description: {
                Text("Its text is not on this device and could not be downloaded. Check your connection.")
            } actions: {
                Button("Try again") { Task { await model.load() } }
            }
        case .ready:
            VStack(spacing: 0) {
                pager(layout)
                footer
            }
        }
    }

    /// Shows the current spread and nothing else, so what is on screen always matches the
    /// reader's place, whatever the page size becomes. Swipe, tap an edge, or use the arrows.
    private func pager(_ layout: SpreadLayout) -> some View {
        HStack(spacing: layout.gutter) {
            ForEach(model.pageIndexes(inSpread: model.spread), id: \.self) { page in
                PageTextView(
                    text: model.text(onPage: page),
                    style: PageStyle(fontSize: fontSize),
                    color: theme.colors.text.primary)
                    .frame(width: layout.pageSize.width, height: layout.pageSize.height)
            }
        }
        .padding(.horizontal, layout.margin)
        .frame(width: layout.container.width, height: layout.pagerHeight, alignment: .topLeading)
        .id(model.spread)
        .transition(.push(from: turnsForward ? .trailing : .leading))
        .contentShape(Rectangle())
        .onTapGesture { location in
            turn(by: location.x < layout.container.width / 3 ? -1 : 1)
        }
        .gesture(
            DragGesture(minimumDistance: 30).onEnded { drag in
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                turn(by: drag.translation.width < 0 ? 1 : -1)
            }
        )
        .clipped()
        .accessibilityIdentifier("reader.pages")
    }

    private func turn(by spreads: Int) {
        turnsForward = spreads > 0
        withAnimation(.easeInOut(duration: 0.25)) {
            model.turn(by: spreads)
        }
    }

    private var footer: some View {
        HStack {
            Text("Page \(model.pageNumber) of \(model.pages.count)")
                .accessibilityIdentifier("reader.pageNumber")
            Spacer()
            Text((library.book(id: book.id) ?? book).progress, format: .percent.precision(.fractionLength(0)))
        }
        .font(theme.typography.app.meta.font)
        .foregroundStyle(theme.colors.text.secondary)
        .padding(.horizontal, theme.spacing.inset.spacious)
        .frame(height: SpreadLayout.footerHeight)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Focus mode", systemImage: "scope") { isFocusing = true }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(model.state != .ready)
            Button("Smaller text", systemImage: "textformat.size.smaller") {
                fontSize = max(PageStyle.fontSizes.lowerBound, fontSize - 1)
            }
            .keyboardShortcut("-", modifiers: .command)
            Button("Larger text", systemImage: "textformat.size.larger") {
                fontSize = min(PageStyle.fontSizes.upperBound, fontSize + 1)
            }
            .keyboardShortcut("+", modifiers: .command)
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button("Previous page", systemImage: "chevron.left") { turn(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(model.spread == 0)
            Spacer()
            Button("Next page", systemImage: "chevron.right") { turn(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(model.spread >= model.spreadCount - 1)
        }
    }

    private func apply(_ layout: SpreadLayout) {
        model.setLayout(
            style: PageStyle(fontSize: fontSize), pageSize: layout.pageSize, pagesPerSpread: layout.pagesPerSpread)
    }
}

/// How pages sit in the reading area: one page, or two side by side when the area is
/// wide and landscape, as on an iPad turned sideways.
struct SpreadLayout: Equatable {
    static let footerHeight: CGFloat = 32

    let container: CGSize
    let margin: CGFloat

    var pagesPerSpread: Int {
        container.width >= 900 && container.width > container.height ? 2 : 1
    }

    var gutter: CGFloat { margin * 2 }

    var pagerHeight: CGFloat {
        max(container.height - Self.footerHeight, 0)
    }

    var pageSize: CGSize {
        let columns = CGFloat(pagesPerSpread)
        let width = (container.width - margin * 2 - gutter * (columns - 1)) / columns
        return CGSize(width: max(width.rounded(.down), 0), height: max((pagerHeight - margin).rounded(.down), 0))
    }
}
