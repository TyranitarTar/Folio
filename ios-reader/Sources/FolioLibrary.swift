import CryptoKit
import Foundation
import ReadiumZIPFoundation

struct LibraryBook: Identifiable, Sendable {
    let id: String
    let directory: URL
    let manifest: FolioBook

    var epub: URL { directory.appendingPathComponent("book.epub") }

    func audio(at index: Int) -> URL {
        let ext = (manifest.chapters[index].file as NSString).pathExtension.lowercased()
        return directory.appendingPathComponent("track-\(index).\(ext)")
    }
}

actor FolioLibrary {
    private let fileManager = FileManager.default
    private let manifestLimit: UInt64 = 16 * 1024 * 1024
    private let epubLimit: UInt64 = 200 * 1024 * 1024
    private let bookLimit: UInt64 = 4 * 1024 * 1024 * 1024

    private var root: URL {
        get throws {
            let support = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
            let root = support.appendingPathComponent("FolioBooks", isDirectory: true)
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            return root
        }
    }

    func books() throws -> [LibraryBook] {
        try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .compactMap { directory in
                let manifestURL = directory.appendingPathComponent("manifest.json")
                guard let data = try? Data(contentsOf: manifestURL),
                      let manifest = try? FolioBook.decode(data),
                      fileManager.fileExists(atPath: directory.appendingPathComponent("book.epub").path) else { return nil }
                return LibraryBook(id: directory.lastPathComponent, directory: directory, manifest: manifest)
            }
            .sorted { $0.manifest.title.localizedStandardCompare($1.manifest.title) == .orderedAscending }
    }

    func importBook(from source: URL) async throws -> LibraryBook {
        let secured = source.startAccessingSecurityScopedResource()
        defer { if secured { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0, UInt64(size) <= bookLimit else {
            throw FolioImportError.invalid("Choose a FolioBook smaller than 4 GB.")
        }

        let libraryRoot = try root
        let stage = libraryRoot.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: stage) }

        let archive = try await Archive(url: source, accessMode: .read)
        let entries = try await archive.entries()
        guard entries.count <= 1_024,
              let manifestEntry = entries.first, manifestEntry.path == "manifest.json", manifestEntry.type == .file else {
            throw FolioImportError.invalid("The FolioBook must begin with manifest.json.")
        }
        let manifestURL = stage.appendingPathComponent("manifest.json")
        try await unpack(manifestEntry, from: archive, at: manifestURL, limit: manifestLimit)
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try FolioBook.decode(manifestData)
        let id = try await checksum(of: source)
        let destination = libraryRoot.appendingPathComponent(id, isDirectory: true)
        let book = LibraryBook(id: id, directory: destination, manifest: manifest)
        if fileManager.fileExists(atPath: destination.path) { return book }

        let preview = LibraryBook(id: id, directory: stage, manifest: manifest)
        let tracks = Dictionary(uniqueKeysWithValues: manifest.chapters.enumerated().map { chapter in
            (chapter.element.file, chapter.offset)
        })
        let required = Set(tracks.keys).union(["manifest.json", manifest.epub])
        var directories = Set<String>()
        for path in tracks.keys {
            let components = path.split(separator: "/")
            for count in 1..<components.count {
                directories.insert(components.prefix(count).joined(separator: "/") + "/")
            }
        }
        var seen: Set<String> = ["manifest.json"]
        var expanded = manifestEntry.uncompressedSize

        for entry in entries.dropFirst() {
            try Task.checkCancellation()
            guard seen.insert(entry.path).inserted else {
                throw FolioImportError.invalid("The FolioBook contains a duplicate file.")
            }
            if entry.type == .directory, directories.contains(entry.path), entry.uncompressedSize == 0 { continue }
            guard entry.type == .file, required.contains(entry.path), entry.uncompressedSize <= bookLimit - expanded else {
                throw FolioImportError.invalid("The FolioBook contains an unexpected file or exceeds 4 GB.")
            }
            expanded += entry.uncompressedSize
            if entry.path == manifest.epub {
                try await unpack(entry, from: archive, at: preview.epub, limit: epubLimit)
                guard try await checksum(of: preview.epub) == manifest.sourceSha256 else {
                    throw FolioImportError.invalid("The original EPUB checksum does not match.")
                }
                try await validateEPUB(at: preview.epub)
            } else if let index = tracks[entry.path] {
                let audio = preview.audio(at: index)
                try await unpack(entry, from: archive, at: audio, limit: bookLimit)
                if let expected = manifest.chapters[index].audioSha256 {
                    guard try await checksum(of: audio) == expected else {
                        throw FolioImportError.invalid("An audio track checksum does not match.")
                    }
                }
            }
        }
        guard required.isSubset(of: seen) else {
            throw FolioImportError.invalid("The FolioBook is missing its original EPUB or audio.")
        }

        try Task.checkCancellation()
        if !fileManager.fileExists(atPath: destination.path) {
            try fileManager.moveItem(at: stage, to: destination)
        }
        return book
    }

    private func unpack(_ entry: Entry, from archive: Archive, at destination: URL, limit: UInt64) async throws {
        guard entry.uncompressedSize > 0, entry.uncompressedSize <= limit,
              fileManager.createFile(atPath: destination.path, contents: nil) else {
            throw FolioImportError.invalid("A FolioBook file is empty, oversized, or could not be copied.")
        }
        let output = try BoundedOutput(url: destination, limit: entry.uncompressedSize)
        let crc = try await archive.extract(entry) { chunk in
            try await output.write(chunk)
        }
        let written = try await output.finish()
        guard crc == entry.checksum, written == entry.uncompressedSize else {
            throw FolioImportError.invalid("A FolioBook file failed ZIP verification.")
        }
    }

    private func validateEPUB(at url: URL) async throws {
        let archive = try await Archive(url: url, accessMode: .read)
        let entries = try await archive.entries()
        guard entries.count <= 20_000 else {
            throw FolioImportError.invalid("The original EPUB contains too many files.")
        }
        var paths = Set<String>()
        var expanded: UInt64 = 0
        for entry in entries {
            let path = entry.type == .directory && entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            guard entry.type != .symlink, FolioBook.isRelativePath(path), paths.insert(entry.path).inserted,
                  entry.uncompressedSize <= epubLimit, entry.uncompressedSize <= 512 * 1024 * 1024 - expanded else {
                throw FolioImportError.invalid("The original EPUB contains an unsafe or oversized entry.")
            }
            expanded += entry.uncompressedSize
        }
        guard paths.contains("META-INF/container.xml") else {
            throw FolioImportError.invalid("The original EPUB is missing its publication container.")
        }
    }

    private func checksum(of url: URL) async throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

private actor BoundedOutput {
    let file: FileHandle
    let limit: UInt64
    var count: UInt64 = 0

    init(url: URL, limit: UInt64) throws {
        self.file = try FileHandle(forWritingTo: url)
        self.limit = limit
    }

    func write(_ data: Data) throws {
        try Task.checkCancellation()
        guard UInt64(data.count) <= limit - count else {
            throw FolioImportError.invalid("A FolioBook file expands beyond its declared size.")
        }
        try file.write(contentsOf: data)
        count += UInt64(data.count)
    }

    func finish() throws -> UInt64 {
        try file.close()
        return count
    }
}
