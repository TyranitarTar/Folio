import SwiftUI

@MainActor
struct BookDownloadsPanel: View {
    let library: FolioLibrary
    let books: [LibraryBook]
    let onChange: () async -> Void
    let onOpen: (LibraryBook, Bool) -> Void

    @State private var catalogue: [FolioDownloadAsset] = []
    @State private var imported: [String: LibraryBook] = [:]
    @State private var activeID: String?
    @State private var progress = 0.0
    @State private var task: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 13) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("FolioBook downloads").font(.title3.weight(.semibold))
                    Text("Each FolioBook includes the eBook and its synchronized audiobook.")
                        .font(.subheadline).foregroundStyle(FolioColors.muted)
                }
                ForEach(catalogue) { asset in
                    bookCard(asset)
                }
            }
            .padding(16)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            do { catalogue = try FolioBookDownloads.catalogue() }
            catch { self.error = error.localizedDescription }
        }
        .onDisappear { task?.cancel() }
        .errorAlert($error)
    }

    private func bookCard(_ asset: FolioDownloadAsset) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                Image(systemName: "book.closed")
                    .foregroundStyle(FolioColors.accentInk)
                    .frame(width: 40, height: 40)
                    .background(FolioColors.accentFill, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                Text(asset.title).font(.headline).foregroundStyle(FolioColors.ink)
            }
            if let book = imported[asset.id] ?? asset.installedBook(in: books) {
                HStack {
                    Button("Read", systemImage: "book") { onOpen(book, false) }
                    Button("Listen", systemImage: "headphones") { onOpen(book, true) }
                }
                .buttonStyle(.bordered)
            } else if activeID == asset.id {
                if progress < 1 { ProgressView(value: progress).accessibilityLabel("Download progress") }
                else { ProgressView("Verifying and importing") }
                Button("Cancel download", role: .cancel) { task?.cancel() }
            } else {
                let size = ByteCountFormatter.string(fromByteCount: Int64(asset.bytes), countStyle: .file)
                Button("Download \(size)", systemImage: "arrow.down.circle") { download(asset) }
                    .buttonStyle(.bordered)
                    .disabled(activeID != nil)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FolioColors.raised, in: RoundedRectangle(cornerRadius: 13))
    }

    private func download(_ asset: FolioDownloadAsset) {
        guard activeID == nil else { return }
        activeID = asset.id
        progress = 0
        task = Task {
            defer { activeID = nil; task = nil }
            do {
                let book = try await FolioBookDownloads.download(asset, into: library) { value in
                    Task { @MainActor in
                        if activeID == asset.id { progress = max(progress, value) }
                    }
                }
                imported[asset.id] = book
                await onChange()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
