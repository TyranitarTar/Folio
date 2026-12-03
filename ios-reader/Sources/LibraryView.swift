import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct LibraryView: View {
    private enum LibrarySection: String {
        case books = "eBooks", audio = "Audiobooks", browse = "Browse", history = "History", more = "More"

        var symbol: String {
            switch self {
            case .books: "books.vertical"
            case .audio: "headphones"
            case .browse: "globe"
            case .history: "clock"
            case .more: "ellipsis"
            }
        }
    }

    private struct BookDestination: Identifiable {
        let book: LibraryBook
        let listening: Bool
        var mark: BookAnnotation? = nil
        var id: String { book.id }
    }
    private enum Layout: String, CaseIterable { case list = "List", comfortable = "Comfortable grid", compact = "Compact grid" }
    private enum Sort: String, CaseIterable { case title = "Title", author = "Author", recent = "Last opened" }
    private enum ImportKind: String, Identifiable {
        case book, audiobook, folder
        var id: String { rawValue }
        var types: [UTType] {
            switch self {
            // Some file providers only identify FolioBooks as generic data.
            case .book: [.data]
            case .audiobook: [.audio, UTType(filenameExtension: "m4b") ?? .audio]
            case .folder: [.folder]
            }
        }
    }

    private enum BookFile: String {
        case epub, foliobook, zip
    }

    @State private var section: LibrarySection = .books
    @State private var books: [LibraryBook] = []
    @State private var records: [String: BookRecord] = [:]
    @State private var selected: BookDestination?
    @State private var pendingOpen: BookDestination?
    @State private var details: LibraryBook?
    @State private var importKind: ImportKind = .book
    @State private var pickingFile = false
    @State private var importing = false
    @State private var error: String?
    @State private var search = ""
    @State private var searching = false
    @FocusState private var searchFocused: Bool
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
    @State private var showingVoicePacks = false
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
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
            let matchesSearch = search.isEmpty || book.manifest.title.localizedCaseInsensitiveContains(search) ||
                (book.manifest.author ?? "").localizedCaseInsensitiveContains(search)
            if section == .history { return record.lastOpened != nil && matchesSearch }
            let inSection = switch section {
            case .books: book.hasEPUB
            case .audio: book.hasAudio
            case .browse, .history, .more: false
            }
            return inSection && (status == nil || status == record.status) &&
                (shelf.map { record.shelves.contains($0) } ?? true) &&
                (!onlyAnnotated || !record.annotations.isEmpty || !record.notebook.isEmpty) && matchesSearch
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
        NavigationStack { libraryAlerts }
    }

    private var libraryAlerts: some View {
        libraryPresentation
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

    private var libraryPresentation: some View {
        libraryImport
            .fullScreenCover(item: $selected, onDismiss: { Task { await reload() } }) { destination in
                BookScreen(book: destination.book, preferListening: destination.listening, annotation: destination.mark)
            }
            .sheet(item: $details, onDismiss: presentPendingBook) { book in
                bookDetails(book)
            }
            .sheet(isPresented: $showingSettings) {
                LibrarySettings(library: library, books: books) { await reload() }
            }
            .sheet(isPresented: $showingVoicePacks) {
                FolioPanel(title: "Voice packs") { VoicePacksPanel() }
            }
            .sheet(isPresented: $showingSaved, onDismiss: presentPendingBook) {
                FolioPanel(title: "Saved highlights and quotes") {
                    List {
                        ForEach(books) { book in
                            let marks = (records[book.id]?.annotations ?? []).filter { $0.kind != .bookmark }
                            if !marks.isEmpty {
                                Section(book.manifest.title) {
                                    ForEach(marks) { mark in
                                        Button(mark.title) {
                                            pendingOpen = BookDestination(book: book, listening: mark.track != nil, mark: mark)
                                            showingSaved = false
                                        }
                                        .lineLimit(4)
                                    }
                                }
                            }
                        }
                    }
                }
            }
    }

    private var libraryImport: some View {
        libraryContent
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom, spacing: 0) { libraryTabs }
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
                if url.isFileURL, BookFile(rawValue: url.pathExtension.lowercased()) != nil {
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
    }

    private var libraryContent: some View {
        VStack(spacing: 0) {
            libraryHeader
            if section == .books || section == .audio { statusTabs }
            switch section {
            case .more: morePage
            case .browse:
                BookDownloadsPanel(library: library, books: books, onChange: { await reload() }) { book, listening in
                    selected = BookDestination(book: book, listening: listening)
                }
            case .books, .audio, .history: entries
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FolioColors.surface.ignoresSafeArea())
        .foregroundStyle(FolioColors.ink)
        .overlay(alignment: .bottomTrailing) {
            if !selecting && (section == .books || section == .audio) {
                importMenu
                    .padding(.trailing, 16)
                    .padding(.bottom, 14)
            }
        }
    }

    private var libraryHeader: some View {
        HStack(spacing: 0) {
            if selecting {
                headerButton("Close selection", symbol: "xmark") { selecting = false; selection.removeAll() }
                Spacer()
                selectionMenu
            } else if searching {
                headerButton("Close search", symbol: "arrow.backward") { closeSearch() }
                TextField("Search title or author", text: $search)
                    .focused($searchFocused)
                    .submitLabel(.search)
                if !search.isEmpty {
                    headerButton("Clear search", symbol: "xmark") { search = "" }
                }
            } else {
                if section == .history {
                    headerButton("Back to More", symbol: "arrow.backward") { switchSection(.more) }
                }
                if section == .books || section == .audio {
                    shelfMenu
                    if section == .books {
                        Text(visibleBooks.count.formatted())
                            .font(.subheadline.monospacedDigit())
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(FolioColors.raised, in: Capsule())
                            .accessibilityLabel("\(visibleBooks.count) books")
                            .padding(.leading, 7)
                    }
                } else { Text(section.rawValue).font(.title2) }
                Spacer(minLength: 4)
                if section == .books || section == .audio || section == .history {
                    headerButton("Search library", symbol: "magnifyingglass") { searching = true; searchFocused = true }
                }
                if section == .books || section == .audio {
                    libraryMenu
                    overflowMenu
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
    }

    private var shelfMenu: some View {
        Menu {
            Picker("Shelf", selection: $shelf) {
                Text("All books").tag(nil as String?)
                ForEach(shelves, id: \.self) { Text($0).tag(Optional($0)) }
            }
            Button("Manage shelves", systemImage: "folder") { showingSettings = true }
        } label: {
            HStack(spacing: 5) {
                Text(shelf ?? section.rawValue).font(.title2).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .foregroundStyle(FolioColors.ink)
            .frame(minHeight: 44)
        }
        .accessibilityLabel("Shelf")
        .accessibilityValue(shelf ?? section.rawValue)
    }

    private var statusTabs: some View {
        HStack(spacing: 0) {
            statusButton("All", value: nil)
            ForEach(ReadingStatus.allCases, id: \.self) { value in
                statusButton(value.title, value: value)
            }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(FolioColors.border).frame(height: 1).allowsHitTesting(false) }
        .disabled(selecting)
    }

    private func statusButton(_ title: String, value: ReadingStatus?) -> some View {
        Button { status = value } label: {
            Text(title)
                .font(.subheadline.weight(status == value ? .semibold : .regular))
                .foregroundStyle(status == value ? FolioColors.accent : FolioColors.muted)
                .lineLimit(1).minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: 45)
                .overlay(alignment: .bottom) {
                    Capsule().fill(status == value ? FolioColors.accent : .clear)
                        .frame(height: 3).padding(.horizontal, 9)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(status == value ? .isSelected : [])
    }

    private var libraryTabs: some View {
        HStack(spacing: 0) {
            libraryTab(.books)
            libraryTab(.audio)
            libraryTab(.browse)
            libraryTab(.more)
        }
        .padding(.top, 5)
        .padding(.bottom, 3)
        .background(FolioColors.raised.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(FolioColors.border).frame(height: 1).allowsHitTesting(false) }
    }

    private func libraryTab(_ destination: LibrarySection) -> some View {
        let active = section == destination || (destination == .more && section == .history)
        return Button { switchSection(destination) } label: {
            VStack(spacing: 3) {
                Image(systemName: destination.symbol)
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 60, height: 28)
                    .background(active ? FolioColors.selected : .clear, in: Capsule())
                Text(destination.rawValue).font(.caption.weight(active ? .semibold : .regular))
            }
            .foregroundStyle(active ? FolioColors.ink : FolioColors.muted)
            .frame(maxWidth: .infinity, minHeight: 47)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func switchSection(_ destination: LibrarySection) {
        guard section != destination else { return }
        section = destination
        selecting = false
        selection.removeAll()
        closeSearch()
    }

    private func closeSearch() {
        searchFocused = false
        searching = false
        search = ""
    }

    private func headerButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19))
                .foregroundStyle(FolioColors.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var morePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                moreAction("Reading history", detail: "Your recently opened books", symbol: "clock") { switchSection(.history) }
                moreAction("Saved highlights and quotes", detail: "Passages saved from your books", symbol: "quote.opening") { showingSaved = true }
                moreAction("FolioBook downloads", detail: "eBooks with synchronized audiobooks", symbol: "arrow.down.circle") { switchSection(.browse) }
                moreAction("Voice packs", detail: "Listen to samples and download offline voices", symbol: "waveform") { showingVoicePacks = true }
                moreAction("Settings and storage", detail: "Shelves, backups and app updates", symbol: "gearshape") { showingSettings = true }
                Divider().padding(.vertical, 12)
                Text("App theme").font(.subheadline.weight(.semibold)).padding(.bottom, 8)
                    .accessibilityAddTraits(.isHeader)
                Picker("App theme", selection: $appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            .padding(16)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func moreAction(_ title: String, detail: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .foregroundStyle(FolioColors.accent)
                    .frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(FolioColors.ink)
                    Text(detail).font(.subheadline).foregroundStyle(FolioColors.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 11)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var entries: some View {
        if visibleBooks.isEmpty {
            emptyLibrary
        } else if layout == .list || section == .history {
            List(visibleBooks) { book in
                entry(book, compact: true)
                    .contextMenu { bookMenu(book) }
                    .listRowBackground(FolioColors.surface)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: layout == .compact ? 76 : 105), spacing: 9)],
                          alignment: .leading, spacing: 14) {
                    ForEach(visibleBooks) { book in
                        entry(book, compact: false)
                            .contextMenu { bookMenu(book) }
                    }
                }
                .padding(12)
            }
        }
    }

    private var emptyLibrary: some View {
        let empty = section == .books ? !books.contains(where: \.hasEPUB) : !books.contains(where: \.hasAudio)
        return ContentUnavailableView {
            Label(section == .history ? "No reading history" : empty ? "Your library is empty" : "No matching books",
                  systemImage: section.symbol)
        } description: {
            Text(section == .history ? "Books you open will appear here." :
                    empty ? "Add books from Files to begin." : "Try changing the shelf, search, or status filter.")
        } actions: {
            if empty && section != .history {
                Button("Import from Files") { choose(section == .audio ? .audiobook : .book) }
                    .buttonStyle(.bordered)
                    .disabled(importing)
            }
        }
    }

    private func entry(_ book: LibraryBook, compact: Bool) -> some View {
        Group {
            if compact { libraryRow(book) }
            else { coverTile(book) }
        }
        .disabled(importing)
    }

    private func libraryRow(_ book: LibraryBook) -> some View {
        HStack(spacing: 12) {
            Button { selectEntry(book) } label: {
                HStack(spacing: 13) {
                    LibraryCover(book: book, fillsFrame: true).frame(width: 54, height: 78)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(book.manifest.title).font(.headline).lineLimit(2)
                        if let author = book.manifest.author, !author.isEmpty {
                            Text(author).font(.caption).foregroundStyle(FolioColors.muted).lineLimit(1)
                        }
                        if section == .history, let lastOpened = records[book.id]?.lastOpened {
                            Text(lastOpened, style: .date).font(.caption).foregroundStyle(FolioColors.muted)
                        } else if let label = progressLabel(for: book) {
                            Text(label).font(.caption).foregroundStyle(FolioColors.accent)
                        }
                    }
                    Spacer(minLength: 0)
                    if book.hasAudio && book.hasEPUB {
                        Image(systemName: "headphones").foregroundStyle(FolioColors.accent)
                            .accessibilityLabel("FolioBook with audio")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selection.contains(book.id) ? .isSelected : [])
            if selecting {
                Image(systemName: selection.contains(book.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(FolioColors.accent)
            } else {
                quickOpen(book)
            }
        }
        .padding(.vertical, 3)
    }

    private func coverTile(_ book: LibraryBook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { selectEntry(book) } label: {
                LibraryCover(book: book, fillsFrame: true)
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 3) {
                            if let label = progressLabel(for: book) {
                                Text(label).font(.caption2.weight(.semibold)).lineLimit(1)
                                    .padding(.horizontal, 6).padding(.vertical, 3)
                                    .background(FolioColors.selected, in: RoundedRectangle(cornerRadius: 4))
                                    .padding(.leading, 5)
                            }
                            if let progress = records[book.id]?.progress, progress > 0, section == .books {
                                ProgressView(value: progress).progressViewStyle(.linear)
                                    .accessibilityLabel("Reading progress")
                            }
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if book.hasEPUB && book.hasAudio {
                            Image(systemName: "headphones")
                                .font(.caption.weight(.semibold)).padding(5)
                                .background(FolioColors.selected, in: RoundedRectangle(cornerRadius: 5))
                                .padding(4)
                                .accessibilityLabel("FolioBook with audio")
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(book.manifest.title)
            .accessibilityAddTraits(selection.contains(book.id) ? .isSelected : [])
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: selection.contains(book.id) ? "checkmark.circle.fill" : "circle")
                        .padding(8).background(FolioColors.accentFill, in: Circle()).padding(5)
                        .allowsHitTesting(false)
                } else {
                    quickOpen(book).padding(5)
                }
            }
            if layout == .comfortable {
                Text(book.manifest.title)
                    .font(.caption.weight(.medium)).lineLimit(2, reservesSpace: true)
                    .accessibilityHidden(true)
            }
        }
    }

    private func quickOpen(_ book: LibraryBook) -> some View {
        let listening = section == .audio || !book.hasEPUB
        return Button {
            selected = BookDestination(book: book, listening: listening)
        } label: {
            Image(systemName: listening ? "play.fill" : "book")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(FolioColors.accentInk)
                .frame(width: 44, height: 44)
                .background(FolioColors.accentFill, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(listening ? "Listen to" : "Read") \(book.manifest.title)")
    }

    private func selectEntry(_ book: LibraryBook) {
        if selecting {
            if !selection.insert(book.id).inserted { selection.remove(book.id) }
        } else if section == .audio || !book.hasEPUB {
            selected = BookDestination(book: book, listening: true)
        } else {
            details = book
        }
    }

    private func progressLabel(for book: LibraryBook) -> String? {
        if book.manifest.incomplete == true || book.manifest.preview == true { return "Partial recording" }
        guard let record = records[book.id] else { return nil }
        if record.status == .finished { return "Finished" }
        if record.progress > 0 { return record.progress.formatted(.percent.precision(.fractionLength(0))) }
        return record.status == .reading ? "Reading" : nil
    }

    private func bookDetails(_ book: LibraryBook) -> some View {
        FolioPanel(title: book.manifest.title) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 18) {
                        LibraryCover(book: book).frame(width: 105, height: 146)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(book.manifest.title).font(.title2.weight(.semibold))
                            if let author = book.manifest.author, !author.isEmpty { Text(author).foregroundStyle(FolioColors.muted) }
                            if let label = progressLabel(for: book) { Text(label).font(.subheadline).foregroundStyle(FolioColors.accent) }
                        }
                    }
                    Button("Read", systemImage: "book") { openFromDetails(book, listening: false) }
                        .buttonStyle(.borderedProminent)
                    if book.hasAudio {
                        Button("Listen", systemImage: "headphones") { openFromDetails(book, listening: true) }
                            .buttonStyle(.bordered)
                    }
                    Menu("Book options", systemImage: "ellipsis.circle") { bookMenu(book) }
                }
                .padding(18)
                .frame(maxWidth: 620, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(FolioColors.surface.ignoresSafeArea())
        }
    }

    private func openFromDetails(_ book: LibraryBook, listening: Bool) {
        pendingOpen = BookDestination(book: book, listening: listening)
        details = nil
    }

    private func presentPendingBook() {
        guard let pendingOpen else { return }
        self.pendingOpen = nil
        selected = pendingOpen
    }

    private var importMenu: some View {
        Menu { importActions } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.medium))
                .foregroundStyle(FolioColors.accentInk)
                .frame(width: 56, height: 56)
                .background(FolioColors.accentFill, in: RoundedRectangle(cornerRadius: 17))
                .shadow(color: .black.opacity(0.14), radius: 5, y: 3)
        }
        .disabled(importing)
        .accessibilityLabel("Add to library")
    }

    @ViewBuilder private var importActions: some View {
        Button("EPUB or FolioBook", systemImage: "book") { choose(.book) }
        Button("Audiobook files", systemImage: "waveform") { choose(.audiobook) }
        Button("Audiobook folder", systemImage: "folder") { choose(.folder) }
        Button("FolioBook downloads", systemImage: "arrow.down.circle") { switchSection(.browse) }
        if let sample = Bundle.main.url(forResource: "sample", withExtension: "epub") {
            Button("Open Folio sample", systemImage: "text.book.closed") { importFiles([sample], kind: .book) }
        }
    }

    private var overflowMenu: some View {
        Menu {
            importActions
            Button("Manage shelves", systemImage: "folder") { showingSettings = true }
            Button("Settings and storage", systemImage: "gearshape") { showingSettings = true }
        } label: {
            headerIcon("ellipsis")
        }
        .accessibilityLabel("Library menu")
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
            Button("Clear filters") { status = nil; shelf = nil; onlyAnnotated = false }
        } label: {
            headerIcon("line.3.horizontal.decrease")
        }
        .accessibilityLabel("Library options")
    }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 19))
            .foregroundStyle(FolioColors.ink)
            .frame(width: 44, height: 44)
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
                        guard let type = BookFile(rawValue: url.pathExtension.lowercased()) else {
                            throw FolioImportError.invalid("Choose an EPUB or FolioBook. If the file came from a browser, check its filename in Files.")
                        }
                        let book = switch type {
                        case .epub: try await library.importEPUB(from: url)
                        case .foliobook, .zip: try await library.importBook(from: url)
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
                switchSection(book.hasEPUB ? .books : .audio)
                if book.hasEPUB { details = book }
                else { selected = BookDestination(book: book, listening: true) }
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
    var fillsFrame = false
    @State private var loaded: UIImage?

    var body: some View {
        FolioColors.accentFill
            .overlay {
                if let loaded {
                    GeometryReader { proxy in
                        Image(uiImage: loaded).resizable()
                            .aspectRatio(contentMode: fillsFrame ? .fill : .fit)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                } else {
                    GeometryReader { proxy in
                        if proxy.size.width >= 76 {
                            Text(book.manifest.title).font(.caption.weight(.semibold))
                                .lineLimit(4).multilineTextAlignment(.center)
                                .padding(9).frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            Image(systemName: book.hasEPUB ? "book.closed" : "headphones")
                                .font(.title3).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .foregroundStyle(FolioColors.accentInk)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: book.id) { loaded = UIImage(contentsOfFile: book.cover.path) }
            .accessibilityHidden(true)
    }
}
