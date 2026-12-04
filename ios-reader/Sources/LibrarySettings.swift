import SwiftUI
import UniformTypeIdentifiers

enum AppAppearance: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@MainActor
struct LibrarySettings: View {
    let library: FolioLibrary
    let books: [LibraryBook]
    let onChange: () async -> Void
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system
    @AppStorage("folioShelves") private var shelfData = Data()
    @State private var includeMedia = true
    @State private var working = false
    @State private var backup: URL?
    @State private var restoring = false
    @State private var error: String?
    @State private var result: String?
    @State private var checking = false
    @State private var update: FolioUpdate?
    @State private var updateStatus: String?
    @State private var oldShelf: String?
    @State private var replacementShelf = ""
    @State private var renameShelf = false
    @State private var removeShelf = false

    private var shelves: [String] {
        let configured = (try? JSONDecoder().decode([String].self, from: shelfData)) ?? []
        let assigned = books.flatMap { (try? BookRecord.read(from: $0.directory).shelves).map { Array($0) } ?? [] }
        return Set(configured + assigned).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        FolioPanel(title: "Settings and storage") {
            Form {
                Section("Appearance") {
                    Picker("App theme", selection: $appearance) {
                        ForEach(AppAppearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                }
                Section("Narration") {
                    NavigationLink("Voice packs") { VoicePacksPanel() }
                }
                if !shelves.isEmpty {
                    Section("Shelves") {
                        ForEach(shelves, id: \.self) { name in
                            Menu(name) {
                                Button("Rename", systemImage: "pencil") {
                                    oldShelf = name
                                    replacementShelf = name
                                    renameShelf = true
                                }
                                Button("Remove shelf", systemImage: "trash", role: .destructive) {
                                    oldShelf = name
                                    removeShelf = true
                                }
                            }
                        }
                    }
                }
                Section("Backup and restore") {
                    Toggle("Include book and audio files", isOn: $includeMedia)
                    Button("Create library backup", systemImage: "archivebox") { makeBackup() }
                        .disabled(working)
                    if let backup {
                        ShareLink(item: backup) { Label("Save or share backup", systemImage: "square.and.arrow.up") }
                    }
                    Button("Restore backup", systemImage: "arrow.down.doc") { restoring = true }
                        .disabled(working)
                    if working { ProgressView() }
                    if let result { Text(result).foregroundStyle(.secondary) }
                }
                Section("Audiobook folders") {
                    NavigationLink("Saved folders and refresh") {
                        AudioFoldersView(library: library, onChange: onChange)
                    }
                }
                Section("Updates") {
                    Button("Check for iOS updates", systemImage: "arrow.clockwise") { checkUpdates() }
                        .disabled(checking)
                    if checking { ProgressView() }
                    if let update {
                        LabeledContent("Available version", value: update.version)
                        if let url = update.release { Link("Open GitHub release", destination: url) }
                        if let notes = update.notes, !notes.isEmpty { Text(notes).font(.footnote) }
                    }
                    if let updateStatus { Text(updateStatus).foregroundStyle(.secondary) }
                }
                Section("About Folio") {
                    LabeledContent("Version", value: FolioUpdate.currentVersion)
                    NavigationLink("Version history") {
                        List {
                            Section("0.2.3 · Audiobook passage appearance") {
                                Text("Tap Aa in the audiobook player to change the passage text size, typeface, or line spacing. Your choices apply to audiobook passages across your library.")
                            }
                            Section("0.2.2 · Audiobook passage layout") {
                                Text("The current passage fills the audiobook player on small iPhones. Tap the chapter header for seeking, speed, sleep, AirPlay, bookmarks, and notes.")
                            }
                            Section("0.2.1 · Library and player") {
                                Text("Android-style library navigation, reader shortcuts, and audiobook controls. FolioBook downloads work from the library without signing in, and the Files picker supports books labelled as generic data.")
                            }
                            Section("0.2.0 · Apple preview") {
                                Text("Local EPUB and audiobook library, reading controls, marks and notebook, Apple speech and guided reading, sleep timers, listening history, and backups.")
                            }
                            Section("0.1.0 · First device preview") {
                                Text("FolioBook import, recorded narration and synchronized passages.")
                            }
                        }
                        .navigationTitle("Version history")
                    }
                    NavigationLink("Licenses and source") {
                        List {
                            Link("Folio source and license", destination: URL(string: "https://github.com/TyranitarTar/Folio")!)
                            Link("Readium Swift · BSD 3-Clause", destination: URL(string: "https://github.com/readium/swift-toolkit/blob/3.8.0/LICENSE")!)
                            Link("ZIPFoundation · MIT", destination: URL(string: "https://github.com/readium/ZIPFoundation/blob/3.0.1/LICENSE")!)
                        }
                        .navigationTitle("Licenses")
                    }
                }
            }
            .alert("Rename shelf", isPresented: $renameShelf) {
                TextField("Shelf name", text: $replacementShelf)
                Button("Save") {
                    let name = replacementShelf.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { changeShelf(to: name) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Remove this shelf?", isPresented: $removeShelf, titleVisibility: .visible) {
                Button("Remove shelf", role: .destructive) { changeShelf(to: nil) }
                Button("Cancel", role: .cancel) {}
            }
            .fileImporter(isPresented: $restoring, allowedContentTypes: [.zip]) { result in
                switch result {
                case .success(let url): restore(url)
                case .failure(let error): self.error = error.localizedDescription
                }
            }
            .errorAlert($error)
        }
    }

    private func makeBackup() {
        let names = shelves
        let full = includeMedia
        working = true
        result = nil
        Task {
            defer { working = false }
            do { backup = try await library.makeBackup(shelves: names, includeMedia: full) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func restore(_ url: URL) {
        working = true
        result = nil
        Task {
            defer { working = false }
            do {
                let summary = try await library.restoreBackup(from: url)
                shelfData = try JSONEncoder().encode(Array(Set(shelves + summary.shelves)))
                let restored = "Restored \(summary.restored) library items."
                result = summary.missing == 0 ? restored : restored + " \(summary.missing) need their media imported first."
                await onChange()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func changeShelf(to replacement: String?) {
        guard let oldShelf, oldShelf != replacement else { return }
        do {
            var names = Set(shelves)
            names.remove(oldShelf)
            if let replacement { names.insert(replacement) }
            for book in books {
                var record = try BookRecord.read(from: book.directory)
                if record.shelves.remove(oldShelf) != nil {
                    if let replacement { record.shelves.insert(replacement) }
                    record.updatedAt = Date()
                    try record.write(to: book.directory)
                }
            }
            shelfData = try JSONEncoder().encode(Array(names))
            Task { await onChange() }
        } catch { self.error = error.localizedDescription }
    }

    private func checkUpdates() {
        checking = true
        updateStatus = nil
        Task {
            defer { checking = false }
            do {
                update = try await FolioUpdate.latest()
                if update == nil { updateStatus = "No newer iOS release is listed." }
            } catch { self.error = error.localizedDescription }
        }
    }
}

@MainActor
private struct AudioFoldersView: View {
    let library: FolioLibrary
    let onChange: () async -> Void
    @State private var folders: [AudioFolder] = []
    @State private var refreshing = false
    @State private var error: String?

    var body: some View {
        List {
            ForEach(folders) { folder in
                Button {
                    refreshing = true
                    Task {
                        defer { refreshing = false }
                        do {
                            _ = try await library.refreshAudioFolder(folder)
                            folders = try await library.audioFolders()
                            await onChange()
                        } catch { self.error = error.localizedDescription }
                    }
                } label: { Label(folder.name, systemImage: "arrow.clockwise") }
                .disabled(refreshing)
                .swipeActions {
                    Button("Forget", role: .destructive) {
                        Task {
                            do {
                                try await library.forgetAudioFolder(folder.id)
                                folders = try await library.audioFolders()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
            }
        }
        .overlay {
            if refreshing { ProgressView("Refreshing audio files") }
            else if folders.isEmpty { ContentUnavailableView("No saved audio folders", systemImage: "folder") }
        }
        .navigationTitle("Audiobook folders")
        .task {
            do { folders = try await library.audioFolders() }
            catch { self.error = error.localizedDescription }
        }
        .errorAlert($error)
    }
}

private struct FolioUpdate: Decodable {
    let tag_name: String
    let html_url: String
    let body: String?
    let draft: Bool

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.2.3"
    }

    var version: String { String(tag_name.dropFirst("ios-v".count)) }
    var notes: String? { body.map { String($0.prefix(6_000)) } }
    var release: URL? {
        guard let url = URL(string: html_url), url.scheme == "https", url.host() == "github.com",
              url.path.hasPrefix("/TyranitarTar/Folio/releases/tag/") else { return nil }
        return url
    }

    static func latest() async throws -> Self? {
        let url = URL(string: "https://api.github.com/repos/TyranitarTar/Folio/releases?per_page=50")!
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw FolioImportError.invalid("GitHub could not return the iOS update list.")
        }
        let current = versionParts(currentVersion) ?? [0, 0, 0]
        var best: Self?
        var highest = current
        for release in try JSONDecoder().decode([Self].self, from: data)
            where !release.draft && release.tag_name.hasPrefix("ios-v") && release.release != nil {
            guard let parts = versionParts(release.version), highest.lexicographicallyPrecedes(parts) else { continue }
            best = release
            highest = parts
        }
        return best
    }

    private static func versionParts(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        return parts.count == 3 && numbers.count == 3 && numbers.allSatisfy({ $0 >= 0 }) ? numbers : nil
    }
}
