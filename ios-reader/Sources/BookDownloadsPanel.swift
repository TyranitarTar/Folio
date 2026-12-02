import SwiftUI

@MainActor
struct BookDownloadsPanel: View {
    let library: FolioLibrary
    let books: [LibraryBook]
    let onChange: () async -> Void

    @State private var enteredToken = ""
    @State private var connected = false
    @State private var checking = false
    @State private var assets: [FolioDownloadAsset] = []
    @State private var completed: Set<Int> = []
    @State private var activeID: Int?
    @State private var progress = 0.0
    @State private var task: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        FolioPanel(title: "Private downloads") {
            Form {
                if connected {
                    Section("FolioBooks") {
                        if assets.isEmpty && !checking {
                            Text("The download list is unavailable.").foregroundStyle(.secondary)
                        }
                        ForEach(assets) { asset in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(asset.title).font(.headline)
                                if completed.contains(asset.id) || asset.isInstalled(in: books) {
                                    Label("Available offline", systemImage: "checkmark.circle")
                                        .foregroundStyle(.secondary)
                                } else if activeID == asset.id {
                                    if progress < 1 { ProgressView(value: progress) }
                                    else { ProgressView("Verifying and importing") }
                                    Button("Cancel download", role: .cancel) { task?.cancel() }
                                } else {
                                    Button("Download \(ByteCountFormatter.string(fromByteCount: Int64(asset.size), countStyle: .file))",
                                           systemImage: "arrow.down.circle") { download(asset) }
                                        .disabled(activeID != nil || checking)
                                }
                            }
                        }
                    }
                    Section("GitHub access") {
                        Button("Refresh download list", systemImage: "arrow.clockwise") { startCheck() }
                        Button("Forget saved token", role: .destructive) { forget() }
                    }
                    .disabled(activeID != nil || checking)
                } else {
                    Section("GitHub access") {
                        Text("Use a fine-grained GitHub token for Folio-Internal-Books with Contents set to read-only.")
                        Link("Create a GitHub access token", destination: Self.tokenPage)
                        SecureField("GitHub access token", text: $enteredToken)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Connect to GitHub") { startCheck(token: enteredToken) }
                            .disabled(enteredToken.isEmpty || checking)
                    }
                }
                if checking { ProgressView("Loading download list") }
            }
            .task { await loadCatalogue() }
            .onDisappear { task?.cancel() }
            .errorAlert($error)
        }
    }

    private static let tokenPage = URL(string: "https://github.com/settings/personal-access-tokens/new?name=Folio%20downloads&target_name=TyranitarTar&contents=read")!

    private func startCheck(token: String? = nil) {
        task = Task { await loadCatalogue(newToken: token) }
    }

    private func loadCatalogue(newToken: String? = nil) async {
        checking = true
        defer { checking = false }
        do {
            let token: String
            if let newToken {
                token = newToken.trimmingCharacters(in: .whitespacesAndNewlines)
                guard token.hasPrefix("github_pat_"), token.utf8.count <= 512,
                      token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }) else {
                    throw FolioImportError.invalid("Enter a fine-grained GitHub access token.")
                }
            } else {
                guard let stored = try FolioDownloadCredential.load() else { return }
                token = stored
                connected = true
            }
            let list = try await FolioBookDownloads.catalogue(using: token)
            try Task.checkCancellation()
            if newToken != nil { try FolioDownloadCredential.save(token) }
            enteredToken = ""
            connected = true
            assets = list
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func download(_ asset: FolioDownloadAsset) {
        guard activeID == nil else { return }
        activeID = asset.id
        progress = 0
        task = Task {
            defer { activeID = nil; task = nil }
            do {
                guard let token = try FolioDownloadCredential.load() else {
                    connected = false
                    return
                }
                try await FolioBookDownloads.download(asset, token: token, into: library) { value in
                    Task { @MainActor in
                        if activeID == asset.id { progress = max(progress, value) }
                    }
                }
                completed.insert(asset.id)
                await onChange()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func forget() {
        do {
            try FolioDownloadCredential.forget()
            enteredToken = ""
            connected = false
            assets = []
        } catch { self.error = error.localizedDescription }
    }
}
