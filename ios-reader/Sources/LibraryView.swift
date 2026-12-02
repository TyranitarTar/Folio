import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryView: View {
    private enum LibrarySection: String, CaseIterable { case books = "Books", audio = "Audiobooks", history = "History" }
    private enum Layout: String, CaseIterable { case list = "List", comfortable = "Comfortable grid", compact = "Compact grid" }
    private enum Sort: String, CaseIterable { case title = "Title", author = "Author", recent = "Last opened" }
    private enum ImportKind: String, Identifiable {
        case book, audiobook, folder
        var id: String { rawValue }
        var types: [UTType] {
            switch self {
            case .book: [.epub, UTType(exportedAs: "app.folio.foliobook", conformingTo: .archive)]
            case .audiobook: [.audio, UTType(filenameExtension: "m4b") ?? .audio]
            case .folder: [.folder]
            }
        }
    }

    @State private var section: LibrarySection = .books
    @State private var books: [LibraryBook] = []
    @State private var records: [String: BookRecord] = [:]
    @State private var selected: LibraryBook?
    @State private var selectedMark: BookAnnotation?
    @State private var importKind: ImportKind = .book
    @State private var pickingFile = false
    @State private var importing = false
    @State private var error: String?
    @State private var search = ""
    @State private var status: ReadingStatus?
    @State private var shelf: String?
    @State private var onlyAnnotated = false
    @State private var removing: LibraryBook?
    @State private var splitting: LibraryBook?
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var removingSelection = false
    @State private var addingShelf = false
    @State private var newShelf = ""
    @State private var showingSettings = false
    @State private var showingSaved = false
    @State private var showingDownloads = false
    @AppStorage("libraryLayout") private var layout: Layout = .comfortable
    @AppStorage("librarySort") private var sort: Sort = .title
    @AppStorage("folioShelves") private var shelfData = Data()
    private let library = FolioLibrary()

    private var shelves: [String] {
        let saved = (try? JSONDecoder().decode([String].self, from: shelfData)) ?? []
        let assigned = records.values.flatMap { $0.shelves }
        return Set(saved + assigned).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var visibleBooks: [LibraryBook] {
        books.filter { book in
            let record = records[book.id] ?? BookRecord()
            let inSection = switch section {
            case .books: book.hasEPUB
            case .audio: book.hasAudio
            case .history: record.lastOpened != nil
            }
            return inSection && (status == nil || status == record.status) &&
                (shelf.map { record.shelves.contains($0) } ?? true) &&
                (!onlyAnnotated || !record.annotations.isEmpty || !record.notebook.isEmpty) &&
                (search.isEmpty || book.manifest.title.localizedCaseInsensitiveContains(search) ||
                    (book.manifest.author ?? "").localizedCaseInsensitiveContains(search))
        }
        .sorted { first, second in
            switch section == .history ? .recent : sort {
            case .title:
                first.manifest.title.localizedStandardCompare(second.manifest.title) == .orderedAscending
            case .author:
                (first.manifest.author ?? "").localizedStandardCompare(second.manifest.author ?? "") == .orderedAscending
            case .recent:
                (records[first.id]?.lastOpened ?? .distantPast) > (records[second.id]?.lastOpened ?? .distantPast)
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                sectionPicker
                if status != nil || shelf != nil || onlyAnnotated {
                    HStack {
                        Text([status?.title, shelf, onlyAnnotated ? "With annotations" : nil]
                            .compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Clear filters") {
                            status = nil
                            shelf = nil
                            onlyAnnotated = false
                        }
                    }
                    .font(.subheadline)
                    .padding([.horizontal, .bottom])
                }
                entries
            }
            .navigationTitle("Folio")
            .searchable(text: $search, prompt: "Title or author")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if selecting { selectionMenu }
                    else { importMenu }
                }
                ToolbarItem(placement: .topBarLeading) { libraryMenu }
            }
            .overlay(alignment: .bottom) {
                if importing {
                    ProgressView("Importing to your library")
                        .padding()
                        .background(.regularMaterial, in: Capsule())
                        .padding()
                }
            }
            .task { await reload() }
            .onOpenURL { url in
                if url.isFileURL, ["epub", "foliobook"].contains(url.pathExtension.lowercased()) {
                    importFiles([url], kind: .book)
                }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: importKind.types,
                          allowsMultipleSelection: importKind != .folder) { result in
                switch result {
                case .success(let urls): importFiles(urls, kind: importKind)
                case .failure(let error): self.error = error.localizedDescription
                }
            }
            .fullScreenCover(item: $selected, onDismiss: {
                selectedMark = nil
                Task { await reload() }
            }) { book in
                BookScreen(book: book, preferListening: selectedMark?.track != nil || section == .audio, annotation: selectedMark)
            }
            .sheet(isPresented: $showingSettings) {
                LibrarySettings(library: library, books: books) { await reload() }
            }
            .sheet(isPresented: $showingDownloads) {
                BookDownloadsPanel(library: library, books: books) { await reload() }
            }
            .sheet(isPresented: $showingSaved) {
                FolioPanel(title: "Saved highlights and quotes") {
                    List {
                        ForEach(books) { book in
                            let marks = (records[book.id]?.annotations ?? []).filter { $0.kind != .bookmark }
                            if !marks.isEmpty {
                                Section(book.manifest.title) {
                                    ForEach(marks) { mark in
                                        Button(mark.title) {
                                            selectedMark = mark
                                            showingSaved = false
                                            selected = book
                                        }
                                        .lineLimit(4)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .alert("New shelf", isPresented: $addingShelf) {
                TextField("Shelf name", text: $newShelf)
                Button("Create") {
                    let name = newShelf.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { shelfData = (try? JSONEncoder().encode(shelves + [name])) ?? shelfData }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Remove this item from Folio?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible) {
                if let book = removing {
                    Button("Remove \(book.manifest.title)", role: .destructive) {
                        Task {
                            do {
                                try await library.remove(book)
                                await reload()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes Folio’s copy and its saved activity. The file in Files is kept.")
            }
            .confirmationDialog("Split this audiobook into separate books?", isPresented: Binding(
                get: { splitting != nil }, set: { if !$0 { splitting = nil } }
            ), titleVisibility: .visible) {
                if let book = splitting {
                    Button("Create one book per file") {
                        importing = true
                        Task {
                            defer { importing = false }
                            do {
                                _ = try await library.splitAudiobook(book)
                                await reload()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Remove selected items?", isPresented: $removingSelection, titleVisibility: .visible) {
                Button("Remove \(selection.count) items", role: .destructive) {
                    let chosen = books.filter { selection.contains($0.id) }
                    Task {
                        do {
                            for book in chosen { try await library.remove(book) }
                            selection.removeAll()
                            selecting = false
                            await reload()
                        } catch {
                            self.error = error.localizedDescription
                            await reload()
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .errorAlert($error)
        }
    }

    private var sectionPicker: some View {
        Picker("Library", selection: $section) {
            ForEach(LibrarySection.allCases, id: \.self) { section in
                Text(section.rawValue).tag(section)
            }
        }
        .pickerStyle(.segmented)
        .padding()
    }

    @ViewBuilder private var entries: some View {
        if visibleBooks.isEmpty {
            ContentUnavailableView {
                Label(books.isEmpty ? "Your library is empty" : "No matching items", systemImage: "books.vertical")
            } description: {
                if books.isEmpty { Text("Import books and audiobooks from Files.") }
            } actions: {
                if books.isEmpty {
                    Button("Import from Files") { choose(.book) }
                        .buttonStyle(.borderedProminent)
                        .disabled(importing)
                }
            }
        } else if layout == .list || section == .history {
            List(visibleBooks) { book in
                entry(book, compact: true)
                    .contextMenu { bookMenu(book) }
            }
            .listStyle(.plain)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: layout == .compact ? 100 : 150), spacing: 16)],
                          alignment: .leading, spacing: 20) {
                    ForEach(visibleBooks) { book in
                        entry(book, compact: false)
                            .contextMenu { bookMenu(book) }
                    }
                }
                .padding()
            }
        }
    }

    private func entry(_ book: LibraryBook, compact: Bool) -> some View {
        Button {
            if selecting {
                if selection.contains(book.id) { selection.remove(book.id) }
                else { selection.insert(book.id) }
            } else {
                selectedMark = nil
                selected = book
            }
        } label: {
            if compact {
                HStack(spacing: 14) {
                    LibraryCover(book: book).frame(width: 45, height: 65)
                    entryTitle(book, inGrid: false)
                    Spacer()
                    Image(systemName: selecting ? (selection.contains(book.id) ? "checkmark.circle.fill" : "circle") : "chevron.right")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    LibraryCover(book: book).aspectRatio(2.0 / 3.0, contentMode: .fit)
                        .overlay(alignment: .topTrailing) {
                            if selecting {
                                Image(systemName: selection.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                    .padding(6).background(.regularMaterial, in: Circle()).padding(4)
                            }
                        }
                    entryTitle(book, inGrid: true)
                }
            }
        }
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
        .disabled(importing)
        .accessibilityAddTraits(selection.contains(book.id) ? .isSelected : [])
    }

    private func entryTitle(_ book: LibraryBook, inGrid: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(book.manifest.title).font(.headline).lineLimit(inGrid ? 2 : 3)
            if let author = book.manifest.author, !author.isEmpty {
                Text(author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            if book.manifest.preview == true || book.manifest.incomplete == true {
                Text(book.manifest.preview == true ? "Preview recording" : "Partial recording")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let record = records[book.id], record.progress > 0, book.hasEPUB {
                ProgressView(value: record.progress).accessibilityLabel("Reading progress")
            }
            if section == .history, let lastOpened = records[book.id]?.lastOpened {
                Text(lastOpened, style: .date).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var importMenu: some View {
        Menu {
            Button("EPUB or FolioBook", systemImage: "book") { choose(.book) }
            Button("Audiobook files", systemImage: "waveform") { choose(.audiobook) }
            Button("Audiobook folder", systemImage: "folder") { choose(.folder) }
            Button("Private downloads", systemImage: "arrow.down.circle") { showingDownloads = true }
            if let sample = Bundle.main.url(forResource: "sample", withExtension: "epub") {
                Button("Open Folio sample", systemImage: "text.book.closed") { importFiles([sample], kind: .book) }
            }
        } label: {
            Label("Add to library", systemImage: "plus")
        }
        .disabled(importing)
    }

    private var libraryMenu: some View {
        Menu {
            Picker("Display", selection: $layout) {
                ForEach(Layout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Sort", selection: $sort) {
                ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Status", selection: $status) {
                Text("All").tag(nil as ReadingStatus?)
                ForEach(ReadingStatus.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            Picker("Shelf", selection: $shelf) {
                Text("All shelves").tag(nil as String?)
                ForEach(shelves, id: \.self) { Text($0).tag(Optional($0)) }
            }
            Toggle("With annotations", isOn: $onlyAnnotated)
            Button("New shelf", systemImage: "folder.badge.plus") { newShelf = ""; addingShelf = true }
            Button(selecting ? "End selection" : "Select multiple", systemImage: "checkmark.circle") {
                selecting.toggle()
                selection.removeAll()
            }
            Button("Saved highlights and quotes", systemImage: "quote.opening") { showingSaved = true }
            Button("Settings and storage", systemImage: "gearshape") { showingSettings = true }
        } label: {
            Label("Library options", systemImage: "ellipsis.circle")
        }
    }

    private var selectionMenu: some View {
        Menu {
            Button("Select all visible") { selection.formUnion(visibleBooks.map(\.id)) }
            if !selection.isEmpty {
                Menu("Set status") {
                    ForEach(ReadingStatus.allCases, id: \.self) { value in
                        Button(value.title) { updateSelection { $0.status = value } }
                    }
                }
                if !shelves.isEmpty {
                    Menu("Add to shelf") {
                        ForEach(shelves, id: \.self) { name in
                            Button(name) { updateSelection { $0.shelves.insert(name) } }
                        }
                    }
                    Menu("Remove from shelf") {
                        ForEach(shelves, id: \.self) { name in
                            Button(name) { updateSelection { $0.shelves.remove(name) } }
                        }
                    }
                }
                Button("Remove selected", systemImage: "trash", role: .destructive) { removingSelection = true }
            }
            Button("Done") { selecting = false; selection.removeAll() }
        } label: { Text("\(selection.count) selected") }
    }

    private func updateSelection(_ change: (inout BookRecord) -> Void) {
        for book in books where selection.contains(book.id) { update(book, change) }
    }

    @ViewBuilder private func bookMenu(_ book: LibraryBook) -> some View {
        Menu("Mark reading status") {
            ForEach(ReadingStatus.allCases, id: \.self) { value in
                Button(value.title) { update(book) { $0.status = value } }
            }
        }
        if !shelves.isEmpty {
            Menu("Shelves") {
                ForEach(shelves, id: \.self) { value in
                    Button {
                        update(book) { record in
                            if record.shelves.contains(value) { record.shelves.remove(value) }
                            else { record.shelves.insert(value) }
                        }
                    } label: {
                        if records[book.id]?.shelves.contains(value) == true {
                            Label(value, systemImage: "checkmark")
                        } else { Text(value) }
                    }
                }
            }
        }
        if !book.hasEPUB, book.manifest.chapters.count > 1 {
            Button("Split into separate books", systemImage: "square.split.2x1") { splitting = book }
        }
        Button("Remove from Library", systemImage: "trash", role: .destructive) { removing = book }
    }

    private func update(_ book: LibraryBook, _ change: (inout BookRecord) -> Void) {
        do {
            var record = try BookRecord.read(from: book.directory)
            change(&record)
            record.updatedAt = Date()
            try record.write(to: book.directory)
            records[book.id] = record
        } catch { self.error = error.localizedDescription }
    }

    private func choose(_ kind: ImportKind) {
        importKind = kind
        pickingFile = true
    }

    private func importFiles(_ urls: [URL], kind: ImportKind) {
        guard !importing, !urls.isEmpty else { return }
        importing = true
        Task {
            defer { importing = false }
            var successful: [LibraryBook] = []
            var failures: [String] = []
            switch kind {
            case .book:
                for url in urls {
                    do {
                        let book = if url.pathExtension.lowercased() == "epub" {
                            try await library.importEPUB(from: url)
                        } else {
                            try await library.importBook(from: url)
                        }
                        successful.append(book)
                    } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
                }
            case .audiobook, .folder:
                do {
                    let book = try await library.importAudio(from: urls)
                    successful.append(book)
                    if kind == .folder, let folder = urls.first {
                        try await library.rememberAudioFolder(folder, book: book)
                    }
                }
                catch { failures.append(error.localizedDescription) }
            }
            await reload()
            if !failures.isEmpty { error = failures.joined(separator: "\n") }
            if successful.count == 1, failures.isEmpty, let book = successful.first {
                section = book.hasEPUB ? .books : .audio
                selected = book
            }
        }
    }

    private func reload() async {
        do {
            books = try await library.books()
            records = Dictionary(uniqueKeysWithValues: books.compactMap { book in
                (try? BookRecord.read(from: book.directory)).map { (book.id, $0) }
            })
        } catch { self.error = error.localizedDescription }
    }
}

struct LibraryCover: View {
    let book: LibraryBook
    @State private var loaded: UIImage?

    var body: some View {
        Color.accentColor.opacity(0.10)
            .overlay {
                if let loaded {
                    Image(uiImage: loaded).resizable().scaledToFit()
                } else {
                    Image(systemName: book.hasEPUB ? "book.closed.fill" : "headphones")
                        .font(.title2).foregroundStyle(.tint)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .task(id: book.id) { loaded = UIImage(contentsOfFile: book.cover.path) }
            .accessibilityHidden(true)
    }
}
