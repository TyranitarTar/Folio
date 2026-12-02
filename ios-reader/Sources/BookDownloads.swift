import Foundation
import Security

struct FolioDownloadAsset: Decodable, Identifiable, Sendable {
    let id: Int
    let name: String
    let label: String?
    let size: UInt64
    let digest: String?
    let state: String

    var title: String { label ?? name }

    private struct Package: Sendable {
        let bytes: UInt64
        let libraryID: String
        let revisionID: String?
    }

    private static let approved: [String: Package] = [
        "sha256:cfb1ecef05ba6023fee4ee7c980f0679f7ce2291ecf37dc24a58771a27b2b743": .init(
            bytes: 468_962_334,
            libraryID: "folio-f71cc2d1929c646c775f1bb86f51caa2a48f37ab98b2cd7d8504e03fda4827f8",
            revisionID: "2b032f2c93836b617c3619d9bf65d54bb247ab762299abd0de969c41ebed9407"
        ),
        "sha256:d1fb948c7719e0501ebcf914ac97a65721ec0f6e51e798a9ed3b07c44268b0cc": .init(
            bytes: 347_545_835,
            libraryID: "d1fb948c7719e0501ebcf914ac97a65721ec0f6e51e798a9ed3b07c44268b0cc",
            revisionID: nil
        )
    ]

    var approvedSHA256: String? {
        guard id > 0, state == "uploaded", name.hasSuffix(".foliobook"), let digest,
              Self.approved[digest]?.bytes == size else { return nil }
        return String(digest.dropFirst("sha256:".count))
    }

    func isInstalled(in books: [LibraryBook]) -> Bool {
        guard let digest, let package = Self.approved[digest] else { return false }
        return books.contains {
            ($0.id == package.libraryID || $0.manifest.editionId == package.libraryID) &&
                $0.manifest.revisionId == package.revisionID
        }
    }

    static var catalogueSize: Int { approved.count }
}

enum FolioBookDownloads {
    private struct Repository: Decodable {
        let visibility: String
    }

    private struct Release: Decodable {
        let draft: Bool
        let assets: [FolioDownloadAsset]
    }

    private static let repository = URL(string: "https://api.github.com/repos/TyranitarTar/Folio-Internal-Books")!
    private static let tag = "folio-books-v1"

    static func catalogue(using token: String) async throws -> [FolioDownloadAsset] {
        let observer = FolioReleaseTransfer(maxBytes: 0)
        let session = URLSession(configuration: .ephemeral, delegate: observer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let decoder = JSONDecoder()
        let (repositoryData, repositoryResponse) = try await session.data(for: request(repository, token: token))
        try validate(repositoryResponse)
        guard try decoder.decode(Repository.self, from: repositoryData).visibility == "private" else {
            throw FolioImportError.invalid("The download repository must be private.")
        }
        let url = repository.appendingPathComponent("releases/tags/\(tag)")
        let (data, response) = try await session.data(for: request(url, token: token))
        try validate(response)
        let release = try decoder.decode(Release.self, from: data)
        let assets = release.assets.filter { $0.approvedSHA256 != nil }
        let digests = Set(assets.compactMap(\.approvedSHA256))
        guard !release.draft, digests.count == FolioDownloadAsset.catalogueSize, assets.count == digests.count else {
            throw FolioImportError.invalid("The private download list is incomplete or has changed.")
        }
        return assets.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func download(_ asset: FolioDownloadAsset, token: String, into library: FolioLibrary,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let sha256 = asset.approvedSHA256 else { throw FolioImportError.invalid("This book is unavailable.") }
        let url = repository.appendingPathComponent("releases/assets/\(asset.id)")
        let observer = FolioReleaseTransfer(maxBytes: asset.size, update: progress)
        let session = URLSession(configuration: .ephemeral, delegate: observer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (location, response) = try await session.download(
            for: request(url, token: token, accept: "application/octet-stream"), delegate: observer
        )
        defer { try? FileManager.default.removeItem(at: location) }
        try validate(response)
        guard let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize, UInt64(size) == asset.size,
              try await library.checksum(of: location) == sha256 else {
            throw FolioImportError.invalid("The FolioBook download did not match its saved checksum or size.")
        }
        try Task.checkCancellation()
        _ = try await library.importBook(from: location)
    }

    private static func request(_ url: URL, token: String, accept: String = "application/vnd.github+json") -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    private static func validate(_ response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            throw FolioImportError.invalid("GitHub did not return a download response.")
        }
        guard status == 200 else {
            if [401, 403, 404].contains(status) {
                throw FolioImportError.invalid("GitHub denied access. Check that the token is active and has read access to Folio-Internal-Books.")
            }
            throw FolioImportError.invalid("GitHub could not complete the request (HTTP \(status)).")
        }
    }
}

enum FolioDownloadCredential {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.folio.reader.internal-downloads",
         kSecAttrAccount as String: "github-read-only"]
    }

    static func load() throws -> String? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else { throw keychainError }
        return token
    }

    static func save(_ token: String) throws {
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw keychainError }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw keychainError }
    }

    static func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw keychainError }
    }

    private static var keychainError: FolioImportError { .invalid("Folio could not access the download token in Keychain.") }
}
