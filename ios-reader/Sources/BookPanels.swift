import NaturalLanguage
import ReadiumShared
import SwiftUI
import UniformTypeIdentifiers

struct FolioText: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let text: String
    init(_ text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents,
              let value = String(data: contents, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        text = value
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct FolioPanel<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                }
        }
    }
}

@MainActor
struct ReadingNavigation: View {
    @ObservedObject var reader: BookReader
    let openContents: () -> Void
    let saveBookmark: () -> Void
    let openStatistics: () -> Void
    @State private var draft: Double?

    var body: some View {
        VStack(spacing: 0) {
            Slider(value: Binding(get: { draft ?? reader.progress }, set: { draft = $0 }),
                   in: 0...1, onEditingChanged: { editing in
                       if !editing, let draft {
                           self.draft = nil
                           Task { await reader.seek(to: draft) }
                       }
                   })
                .accessibilityLabel("Reading progress")
            HStack(spacing: 2) {
                control("Contents", symbol: "list.bullet", action: openContents)
                control("Save bookmark", symbol: "bookmark", action: saveBookmark)
                Button(action: openStatistics) {
                    Label(reader.renderedPage ?? (draft ?? reader.progress).formatted(.percent.precision(.fractionLength(0))),
                          systemImage: "info.circle")
                        .font(.caption.monospacedDigit()).foregroundStyle(FolioColors.muted)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows reading statistics")
                control("Previous page", symbol: "chevron.backward") { Task { await reader.move(forward: false) } }
                control("Next page", symbol: "chevron.forward") { Task { await reader.move(forward: true) } }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 5)
        .background(FolioColors.surface)
    }

    private func control(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(FolioColors.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

@MainActor
struct ReaderContentsPanel: View {
    @Environment(\.dismiss) private var dismiss
    let reader: BookReader
    @State private var items: [Row] = []
    @State private var error: String?
    @State private var loading = true

    private struct Row: Identifiable {
        let id = UUID()
        let link: ReadiumShared.Link
        let depth: Int
    }

    var body: some View {
        FolioPanel(title: "Contents") {
            List(items) { row in
                Button {
                    dismiss()
                    Task { await reader.openContents(row.link) }
                } label: {
                    Text(row.link.title ?? row.link.href).padding(.leading, CGFloat(min(row.depth, 6)) * 14)
                }
            }
            .overlay {
                if loading { ProgressView() }
                else if items.isEmpty { ContentUnavailableView("No contents", systemImage: "list.bullet") }
            }
            .task {
                defer { loading = false }
                do { items = flatten(try await reader.contents(), depth: 0) }
                catch { self.error = error.localizedDescription }
            }
            .errorAlert($error)
        }
    }

    private func flatten(_ links: [ReadiumShared.Link], depth: Int) -> [Row] {
        guard depth < 32 else { return [] }
        return links.flatMap { [Row(link: $0, depth: depth)] + flatten($0.children, depth: depth + 1) }
    }
}

@MainActor
struct ReaderSearchPanel: View {
    @Environment(\.dismiss) private var dismiss
    let reader: BookReader
    @State private var query = ""
    @State private var matches: [Locator] = []
    @State private var error: String?
    @State private var searching = false

    var body: some View {
        FolioPanel(title: "Find in book") {
            List(Array(matches.enumerated()), id: \.offset) { entry in
                Button {
                    dismiss()
                    Task { await reader.move(to: entry.element) }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let title = entry.element.title { Text(title).font(.caption).foregroundStyle(.secondary) }
                        Text((entry.element.text.before ?? "") +
                             (entry.element.text.highlight ?? "") +
                             (entry.element.text.after ?? ""))
                            .lineLimit(4)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search the whole book")
            .overlay {
                if searching { ProgressView("Searching") }
                else if !query.isEmpty && matches.isEmpty { ContentUnavailableView.search(text: query) }
            }
            .task(id: query) {
                matches = []
                let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else { searching = false; return }
                searching = true
                do {
                    try await Task.sleep(for: .milliseconds(300))
                    let results = try await reader.search(query)
                    try Task.checkCancellation()
                    matches = results
                    searching = false
                } catch is CancellationError {
                    return
                } catch {
                    searching = false
                    self.error = error.localizedDescription
                }
            }
            .errorAlert($error)
        }
    }
}

@MainActor
struct ReadingStylePanel: View {
    @ObservedObject var data: BookData

    private func setting<Value>(_ key: WritableKeyPath<ReadingStyle, Value>) -> Binding<Value> {
        Binding(get: { data.record.style[keyPath: key] }, set: { value in
            data.change { $0.style[keyPath: key] = value }
        })
    }

    var body: some View {
        FolioPanel(title: "Appearance and navigation") {
            Form {
                Section("Page") {
                    Picker("Theme", selection: setting(\.palette)) {
                        ForEach(ReadingStyle.Palette.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Picker("Typeface", selection: setting(\.font)) {
                        ForEach(["Publisher", "Palatino", "Georgia", "Helvetica Neue", "OpenDyslexic"], id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    LabeledContent("Text size") { Slider(value: setting(\.fontSize), in: 0.6...2.4, step: 0.05) }
                    LabeledContent("Line spacing") { Slider(value: setting(\.lineHeight), in: 1...2.5, step: 0.1) }
                    LabeledContent("Margins") { Slider(value: setting(\.margins), in: 0.5...2, step: 0.1) }
                    Toggle("Publisher formatting", isOn: setting(\.publisherStyles))
                }
                Section("Navigation") {
                    Toggle("Continuous scrolling", isOn: setting(\.scrolling))
                    Toggle("Animate page turns", isOn: setting(\.animatedTurns))
                    Picker("Reading direction", selection: setting(\.direction)) {
                        Text("Automatic").tag(ReadingStyle.Direction.automatic)
                        Text("Left to right").tag(ReadingStyle.Direction.leftToRight)
                        Text("Right to left").tag(ReadingStyle.Direction.rightToLeft)
                    }
                    Picker("Keep screen awake", selection: setting(\.awakeMinutes)) {
                        Text("Device timeout").tag(0)
                        ForEach([2, 5, 10, 15, 30], id: \.self) { Text("\($0) minutes").tag($0) }
                        Text("Always while reading").tag(-1)
                    }
                    Picker("Tap layout", selection: setting(\.tapLayout)) {
                        ForEach(ReaderTapLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Invert tap zones", selection: setting(\.tapInversion)) {
                        ForEach(ReaderTapLayout.Inversion.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Button("Use these settings for new books") {
                        if let settings = try? JSONEncoder().encode(data.record.style) {
                            UserDefaults.standard.set(settings, forKey: "defaultReadingStyle")
                        }
                    }
                }
            }
        }
    }
}

@MainActor
struct ReadingStatsPanel: View {
    let reader: BookReader
    @State private var counts: [(String, Int)] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        FolioPanel(title: "Reading statistics") {
            List {
                if loading { ProgressView("Counting words") }
                else {
                    Section("Book") {
                        let total = counts.reduce(0) { $0 + $1.1 }
                        let location = reader.currentLocator()
                        let chapter = counts.firstIndex { $0.0 == location?.href.string }
                        let before = chapter.map { index in
                            counts.prefix(index).reduce(0) { $0 + $1.1 } +
                                Int(Double(counts[index].1) * (location?.locations.progression ?? 0))
                        } ?? Int(Double(total) * reader.progress)
                        LabeledContent("Words", value: total.formatted())
                        LabeledContent("Estimated words before this page", value: before.formatted())
                        LabeledContent("Estimated words remaining", value: max(0, total - before).formatted())
                        LabeledContent("Reading time at 250 WPM", value: "\((total / 250).formatted()) min")
                    }
                    Section("By chapter") {
                        ForEach(Array(counts.enumerated()), id: \.offset) { entry in
                            let title = reader.publication.readingOrder.first { $0.url().string == entry.element.0 }?.title
                            LabeledContent(title ?? "Chapter \(entry.offset + 1)", value: entry.element.1.formatted())
                        }
                    }
                }
            }
            .task { await countWords() }
            .errorAlert($error)
        }
    }

    private func countWords() async {
        defer { loading = false }
        guard let iterator = reader.publication.content()?.iterator() else { return }
        var counts: [String: Int] = [:]
        var order: [String] = []
        let tokenizer = NLTokenizer(unit: .word)
        do {
            while let element = try await iterator.next() {
                try Task.checkCancellation()
                guard let text = (element as? TextContentElement)?.text, !text.isEmpty else { continue }
                let path = element.locator.href.string
                if counts[path] == nil { order.append(path) }
                tokenizer.string = text
                var increment = 0
                tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { _, _ in
                    increment += 1
                    return true
                }
                counts[path, default: 0] += increment
            }
            self.counts = order.map { ($0, counts[$0, default: 0]) }
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor
struct BookAnnotationsPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var data: BookData
    let open: (BookAnnotation) -> Void
    @State private var exporting = false
    @State private var error: String?

    var body: some View {
        FolioPanel(title: "Bookmarks and highlights") {
            List {
                ForEach(data.record.annotations) { mark in
                    Button {
                        dismiss()
                        open(mark)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(mark.title).lineLimit(4)
                            if !mark.note.isEmpty && !mark.quote.isEmpty { Text(mark.note).font(.subheadline) }
                            Text(mark.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                            if let track = mark.track, let position = mark.position {
                                Text("C\(track + 1) · \(FolioTime.label(position))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    data.change(immediate: true) { $0.annotations.remove(atOffsets: offsets) }
                }
                if !data.record.annotations.isEmpty {
                    Button("Export annotations", systemImage: "square.and.arrow.up") { exporting = true }
                }
            }
            .overlay {
                if data.record.annotations.isEmpty {
                    ContentUnavailableView("No saved marks", systemImage: "bookmark")
                }
            }
            .fileExporter(isPresented: $exporting,
                          document: FolioText(data.record.annotations.map { [$0.quote, $0.note].filter { !$0.isEmpty }.joined(separator: "\n") }.joined(separator: "\n\n")),
                          contentType: .plainText, defaultFilename: "Folio annotations") { result in
                if case .failure(let error) = result { self.error = error.localizedDescription }
            }
            .errorAlert($error)
        }
    }
}

@MainActor
struct NotebookPanel: View {
    let book: LibraryBook
    @ObservedObject var data: BookData
    let timestamp: String?
    @State private var draft: String
    @State private var editor: UITextView?
    @State private var exporting = false
    @State private var addTimestamps = false
    @State private var error: String?

    init(book: LibraryBook, data: BookData, timestamp: String?) {
        self.book = book
        self.data = data
        self.timestamp = timestamp
        let value = data.record.notebook
        _draft = State(initialValue: value + (value.isEmpty || value.hasSuffix("\n") ? "" : "\n") + "• ")
    }

    var body: some View {
        FolioPanel(title: "Notebook") {
            NotebookEditor(text: $draft, onReady: { editor = $0 }) { value in
                data.change {
                    $0.notebook = value
                    $0.notebookUpdated = Date()
                }
            }
            .padding(.horizontal, 12)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Copy all", systemImage: "document.on.document") { UIPasteboard.general.string = data.record.notebook }
                        Button("Undo", systemImage: "arrow.uturn.backward") { editor?.undoManager?.undo() }
                        Button("Redo", systemImage: "arrow.uturn.forward") { editor?.undoManager?.redo() }
                        Button("Find", systemImage: "magnifyingglass") { editor?.findInteraction?.presentFindNavigator(showingReplace: false) }
                        if let timestamp {
                            Toggle("Timestamp entries", isOn: $addTimestamps)
                            Button("Insert playback time", systemImage: "clock") { editor?.insertText(timestamp + " ") }
                        }
                        Button("New entry", systemImage: "plus") {
                            editor?.insertText("\n• " + (addTimestamps ? (timestamp ?? "") + " " : ""))
                        }
                        Button("Export text", systemImage: "square.and.arrow.up") { exporting = true }
                    } label: {
                        Label("Notebook options", systemImage: "ellipsis.circle")
                    }
                }
            }
            .fileExporter(isPresented: $exporting, document: FolioText(data.record.notebook), contentType: .plainText,
                          defaultFilename: book.manifest.title + " notes") { result in
                if case .failure(let error) = result { self.error = error.localizedDescription }
            }
            .errorAlert($error)
            .onDisappear { data.flush() }
        }
    }
}

private struct NotebookEditor: UIViewRepresentable {
    @Binding var text: String
    let onReady: (UITextView) -> Void
    let onEdit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.isFindInteractionEnabled = true
        view.text = text
        view.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        DispatchQueue.main.async {
            onReady(view)
            view.becomeFirstResponder()
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.owner = self
        if view.text != text { view.text = text }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var owner: NotebookEditor
        init(owner: NotebookEditor) { self.owner = owner }

        func textViewDidChange(_ textView: UITextView) {
            owner.text = textView.text ?? ""
            owner.onEdit(owner.text)
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            let current = (view.text ?? "") as NSString
            guard range.location <= current.length, range.length <= current.length - range.location else { return false }
            guard current.length - range.length + (text as NSString).length <= 250_000 || text.isEmpty else { return false }
            let line = current.substring(with: current.lineRange(for: NSRange(location: range.location, length: 0)))
            if text == "\n", line.hasPrefix("• ") {
                view.insertText("\n• ")
                return false
            }
            return true
        }
    }
}
