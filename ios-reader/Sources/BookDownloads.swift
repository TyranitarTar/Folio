import Foundation

struct FolioDownloadAsset: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let url: URL
    let bytes: UInt64
    let sha256: String
    let editionId: String?
    let revision: Int?

    func installedBook(in books: [LibraryBook]) -> LibraryBook? {
        books.first { book in
            if let editionId, let revision {
                return book.manifest.editionId == editionId && (book.manifest.revision ?? 0) >= revision
            }
            return book.id == sha256
        }
    }

    fileprivate var valid: Bool {
        guard !id.isEmpty, !title.isEmpty, (1...2_147_483_647).contains(bytes),
              url.scheme == "https", url.host() == "github.com", url.user() == nil, url.port == nil,
              url.query == nil, url.fragment == nil,
              url.deletingLastPathComponent().path == "/TyranitarTar/Folio/releases/download/foliobooks-v1",
              url.pathExtension == "foliobook", Self.isDigest(sha256) else { return false }
        if let editionId {
            return editionId.hasPrefix("folio-") && Self.isDigest(String(editionId.dropFirst(6))) && (revision ?? 0) > 0
        }
        return revision == nil
    }

    private static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

enum FolioBookDownloads {
    private struct Catalogue: Decodable {
        let schema: Int
        let books: [FolioDownloadAsset]
    }

    static func catalogue() throws -> [FolioDownloadAsset] {
        guard let url = Bundle.main.url(forResource: "foliobook-catalogue", withExtension: "json") else {
            throw FolioImportError.invalid("The FolioBook catalogue is unavailable.")
        }
        let catalogue = try JSONDecoder().decode(Catalogue.self, from: Data(contentsOf: url))
        guard catalogue.schema == 1, (1...20).contains(catalogue.books.count),
              Set(catalogue.books.map(\.id)).count == catalogue.books.count,
              catalogue.books.allSatisfy(\.valid) else {
            throw FolioImportError.invalid("The FolioBook catalogue is invalid.")
        }
        return catalogue.books
    }

    static func download(_ asset: FolioDownloadAsset, into library: FolioLibrary,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> LibraryBook {
        guard asset.valid else { throw FolioImportError.invalid("This book is unavailable.") }
        let observer = FolioReleaseTransfer(maxBytes: asset.bytes, update: progress)
        let session = URLSession(configuration: .ephemeral, delegate: observer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (location, response) = try await session.download(from: asset.url, delegate: observer)
        defer { try? FileManager.default.removeItem(at: location) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw FolioImportError.invalid("GitHub could not deliver this book. Try again in a moment.")
        }
        guard let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0,
              UInt64(size) == asset.bytes, try await library.checksum(of: location) == asset.sha256 else {
            throw FolioImportError.invalid("The FolioBook download did not match its saved checksum or size.")
        }
        try Task.checkCancellation()
        return try await library.importBook(from: location)
    }
}
