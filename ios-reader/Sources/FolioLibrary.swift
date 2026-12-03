import AVFoundation
import CryptoKit
import Foundation
import ReadiumShared
import ReadiumZIPFoundation
import UIKit

struct LibraryBook: Identifiable, Sendable {
    let id: String
    let directory: URL
    let manifest: FolioBook

    var epub: URL { directory.appendingPathComponent("book.epub") }
    var hasEPUB: Bool { manifest.epub == "book.epub" }
    var hasAudio: Bool { !manifest.chapters.isEmpty }
    var cover: URL { directory.appendingPathComponent("cover.jpg") }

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
    private let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "wav", "aiff", "aif", "flac", "caf"]

    var root: URL {
        get throws {
            let support = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
            let root = support.appendingPathComponent("FolioBooks", isDirectory: true)
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            return root
        }
    }

    func books() throws -> [LibraryBook] {
        let base = try root
        try recoverReplacements(in: base)
        return try fileManager.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .compactMap { directory in
                let manifestURL = directory.appendingPathComponent("manifest.json")
                guard let data = try? Data(contentsOf: manifestURL) else { return nil }
                let local = try? JSONDecoder().decode(FolioBook.self, from: data)
                let manifest = local?.format == "folio-local-media" ? local : try? FolioBook.decode(data)
                guard let manifest else { return nil }
                let book = LibraryBook(id: directory.lastPathComponent, directory: directory, manifest: manifest)
                guard (!book.hasEPUB || fileManager.fileExists(atPath: book.epub.path)),
                      book.hasEPUB || book.hasAudio else { return nil }
                return book
            }
            .sorted { $0.manifest.title.localizedStandardCompare($1.manifest.title) == .orderedAscending }
    }

    func importEPUB(from source: URL) async throws -> LibraryBook {
        let libraryRoot = try root
        let stage = try makeStage(in: libraryRoot)
        defer { try? fileManager.removeItem(at: stage) }
        let epub = stage.appendingPathComponent("book.epub")
        let secured = source.startAccessingSecurityScopedResource()
        if secured {
            defer { source.stopAccessingSecurityScopedResource() }
            try copyProviderFile(from: source, to: epub, limit: epubLimit)
        } else {
            _ = try copyMedia(from: source, to: epub, limit: epubLimit)
        }
        try await validateEPUB(at: epub)
        let digest = try await checksum(of: epub)
        let id = "epub-\(digest)"
        if let existing = try books().first(where: { $0.id == id }) { return existing }
        let publication = try await EPUBAccess.open(epub)
        let fallback = source.deletingPathExtension().lastPathComponent
        let title = publication.metadata.title ?? fallback
        let author = publication.metadata.authors.map(\.name).joined(separator: ", ")
        let manifest = FolioBook.local(title: title, author: author, source: digest, hasEPUB: true, tracks: [])
        if let image = try? await publication.coverFitting(maxSize: CGSize(width: 500, height: 750)).get(),
           let cover = image.jpegData(compressionQuality: 0.8) {
            try cover.write(to: stage.appendingPathComponent("cover.jpg"), options: .atomic)
        }
        try JSONEncoder().encode(manifest).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        return try publish(stage: stage, root: libraryRoot, id: id, manifest: manifest)
    }

    func remove(_ book: LibraryBook) throws {
        let base = try root
        guard book.directory.deletingLastPathComponent().standardizedFileURL == base.standardizedFileURL else {
            throw FolioImportError.invalid("This item does not belong to the Folio library.")
        }
        try fileManager.removeItem(at: book.directory)
    }

    func importAudio(from selections: [URL]) async throws -> LibraryBook {
        let scoped = selections.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        guard let first = selections.first else { throw FolioImportError.invalid("Choose an audiobook file or folder.") }
        var files: [URL] = []
        for selection in selections {
            let values = try selection.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                try collectAudio(in: selection, depth: 0, into: &files)
            } else if audioExtensions.contains(selection.pathExtension.lowercased()) {
                files.append(selection)
            }
        }
        guard (1...256).contains(files.count) else {
            throw FolioImportError.invalid("An audiobook needs between 1 and 256 supported audio files.")
        }
        files.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let libraryRoot = try root
        let stage = try makeStage(in: libraryRoot)
        defer { try? fileManager.removeItem(at: stage) }
        var tracks: [FolioBook.Chapter] = []
        var total: UInt64 = 0
        var title: String?
        var author: String?
        var fingerprint = SHA256()
        for (index, source) in files.enumerated() {
            let ext = source.pathExtension.lowercased()
            let audio = stage.appendingPathComponent("track-\(index).\(ext)")
            total += try copyMedia(from: source, to: audio, limit: bookLimit - total)
            let hash = try await checksum(of: audio)
            fingerprint.update(data: Data(hash.utf8))
            let asset = AVURLAsset(url: audio)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, (0.001...604_800).contains(duration),
                  !(try await asset.loadTracks(withMediaType: .audio)).isEmpty else {
                throw FolioImportError.invalid("An imported track has no playable audio or exceeds the supported duration.")
            }
            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            let trackTitle = await Self.metadataString(metadata, .commonIdentifierTitle)
            if index == 0 {
                title = await Self.metadataString(metadata, .commonIdentifierAlbumName)
                if files.count == 1, title == nil { title = trackTitle }
                author = await Self.metadataString(metadata, .commonIdentifierArtist)
                if let artwork = metadata.first(where: { $0.identifier == .commonIdentifierArtwork }),
                   let data = try? await artwork.load(.dataValue), data.count <= 8 * 1024 * 1024 {
                    try data.write(to: stage.appendingPathComponent("cover.jpg"), options: .atomic)
                }
            }
            let durationMs = Int((duration * 1_000).rounded())
            let markers = await Self.markers(in: asset, durationMs: durationMs)
            tracks.append(.init(file: "audio/track-\(index).\(ext)",
                                title: trackTitle ?? source.deletingPathExtension().lastPathComponent,
                                durationMs: durationMs, audioSha256: hash, cues: [], markers: markers))
        }
        let digest = fingerprint.finalize().map { String(format: "%02x", $0) }.joined()
        let id = "audio-\(digest)"
        if let existing = try books().first(where: { $0.id == id }) { return existing }
        let fallback = selections.count > 1 ? first.deletingLastPathComponent().lastPathComponent :
            first.deletingPathExtension().lastPathComponent
        let manifest = FolioBook.local(title: title ?? fallback, author: author, source: digest, hasEPUB: false, tracks: tracks)
        try JSONEncoder().encode(manifest).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        return try publish(stage: stage, root: libraryRoot, id: id, manifest: manifest)
    }

    private func collectAudio(in folder: URL, depth: Int, into files: inout [URL]) throws {
        guard depth < 16, files.count <= 256 else { return }
        var scanned = 0
        for entry in try fileManager.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .skipsHiddenFiles) {
            scanned += 1
            guard scanned <= 8_192, files.count <= 256 else {
                throw FolioImportError.invalid("The audiobook folder contains too many files.")
            }
            let values = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                try collectAudio(in: entry, depth: depth + 1, into: &files)
            } else if audioExtensions.contains(entry.pathExtension.lowercased()) {
                files.append(entry)
            }
        }
    }

    private static func metadataString(_ items: [AVMetadataItem], _ identifier: AVMetadataIdentifier) async -> String? {
        guard let item = items.first(where: { $0.identifier == identifier }),
              let value = try? await item.load(.stringValue), !value.isEmpty else { return nil }
        return value
    }

    static func markers(in asset: AVAsset, durationMs: Int) async -> [FolioBook.ChapterMarker] {
        let locales = (try? await asset.load(.availableChapterLocales)) ?? []
        var groups: [AVTimedMetadataGroup] = []
        if let fallback = locales.first {
            groups = (try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)) ?? []
            if groups.isEmpty {
                groups = (try? await asset.loadChapterMetadataGroups(withTitleLocale: fallback)) ?? []
            }
        }
        var markers: [FolioBook.ChapterMarker] = []
        var positions = Set<Int>()
        for (index, group) in groups.prefix(5_000).enumerated() {
            let seconds = group.timeRange.start.seconds
            guard seconds.isFinite, seconds >= 0, seconds < Double(durationMs) / 1_000 else { continue }
            let startMs = Int((seconds * 1_000).rounded())
            guard startMs < durationMs, positions.insert(startMs).inserted else { continue }
            let title = await metadataString(group.items, .commonIdentifierTitle) ?? "Chapter \(index + 1)"
            markers.append(.init(title: title, startMs: startMs))
        }
        if markers.isEmpty, let url = (asset as? AVURLAsset)?.url,
           ["m4a", "m4b", "mp4"].contains(url.pathExtension.lowercased()) {
            return (try? NeroChapters.read(from: url, durationMs: durationMs)) ?? []
        }
        return markers.sorted { $0.startMs < $1.startMs }
    }

    func makeStage(in root: URL) throws -> URL {
        let stage = root.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: stage, withIntermediateDirectories: false)
        return stage
    }

    func publish(stage: URL, root: URL, id: String, manifest: FolioBook) throws -> LibraryBook {
        try Task.checkCancellation()
        let destination = root.appendingPathComponent(id, isDirectory: true)
        if !fileManager.fileExists(atPath: destination.path) { try fileManager.moveItem(at: stage, to: destination) }
        return LibraryBook(id: id, directory: destination, manifest: manifest)
    }

    private func copyMedia(from source: URL, to destination: URL, limit: UInt64) throws -> UInt64 {
        let attributes = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let size = attributes.fileSize, size > 0, UInt64(size) <= limit,
              fileManager.createFile(atPath: destination.path, contents: nil) else {
            throw FolioImportError.invalid("An imported file is empty, oversized, or unavailable.")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var total: UInt64 = 0
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            guard UInt64(chunk.count) <= limit - total else { throw FolioImportError.invalid("The import exceeds its size limit.") }
            try output.write(contentsOf: chunk)
            total += UInt64(chunk.count)
        }
        guard total == UInt64(size) else { throw FolioImportError.invalid("A file changed before its import finished.") }
        return total
    }

    private func copyProviderFile(from source: URL, to destination: URL, limit: UInt64) throws {
        var coordinationError: NSError?
        var copy: Result<UInt64, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            copy = Result { try self.copyMedia(from: url, to: destination, limit: limit) }
        }
        if let coordinationError { throw coordinationError }
        guard let copy else { throw FolioImportError.invalid("Files could not provide this book. Download it to your iPhone and try again.") }
        _ = try copy.get()
    }

    func importBook(from source: URL) async throws -> LibraryBook {
        let libraryRoot = try root
        var incoming: URL?
        defer { if let incoming { try? fileManager.removeItem(at: incoming) } }
        let sourceURL: URL
        if source.startAccessingSecurityScopedResource() {
            defer { source.stopAccessingSecurityScopedResource() }
            let folder = try makeStage(in: libraryRoot)
            incoming = folder
            sourceURL = folder.appendingPathComponent("source.foliobook")
            try copyProviderFile(from: source, to: sourceURL, limit: bookLimit)
        } else {
            sourceURL = source
        }
        let values = try sourceURL.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0, UInt64(size) <= bookLimit else {
            throw FolioImportError.invalid("Choose a FolioBook smaller than 4 GB.")
        }

        let stage = try makeStage(in: libraryRoot)
        defer { try? fileManager.removeItem(at: stage) }

        let archive = try await Archive(url: sourceURL, accessMode: .read)
        let entries = try await archive.entries()
        guard entries.count <= 1_024,
              let manifestEntry = entries.first, manifestEntry.path == "manifest.json", manifestEntry.type == .file else {
            throw FolioImportError.invalid("The FolioBook must begin with manifest.json.")
        }
        let manifestURL = stage.appendingPathComponent("manifest.json")
        try await unpack(manifestEntry, from: archive, at: manifestURL, limit: manifestLimit)
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try FolioBook.decode(manifestData)
        let id: String
        if let edition = manifest.editionId {
            id = try books().first { $0.manifest.editionId == edition }?.id ?? edition
        } else {
            id = try await checksum(of: sourceURL)
        }
        let destination = libraryRoot.appendingPathComponent(id, isDirectory: true)
        let book = LibraryBook(id: id, directory: destination, manifest: manifest)
        if manifest.editionId == nil && fileManager.fileExists(atPath: destination.path) { return book }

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
                if let publication = try? await EPUBAccess.open(preview.epub),
                   let image = try? await publication.coverFitting(maxSize: CGSize(width: 500, height: 750)).get(),
                   let cover = image.jpegData(compressionQuality: 0.8) {
                    try cover.write(to: preview.cover, options: .atomic)
                }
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

        if let edition = manifest.editionId,
           let previous = try books().first(where: { $0.manifest.editionId == edition }) {
            guard let oldRevision = previous.manifest.revision, let newRevision = manifest.revision else {
                throw FolioImportError.invalid("This snapshot has an invalid revision.")
            }
            guard previous.manifest.sourceSha256 == manifest.sourceSha256 else {
                throw FolioImportError.invalid("This Studio edition contains a different original EPUB.")
            }
            if newRevision < oldRevision { return previous }
            if newRevision == oldRevision {
                guard previous.manifest.revisionId == manifest.revisionId,
                      try Data(contentsOf: previous.directory.appendingPathComponent("manifest.json")) == manifestData else {
                    throw FolioImportError.invalid("This Studio revision conflicts with the installed copy.")
                }
                return previous
            }
            try StudioSnapshot.transfer(from: previous, to: preview)
            try replace(previous, stagedAt: stage)
            return LibraryBook(id: previous.id, directory: previous.directory, manifest: manifest)
        }
        return try publish(stage: stage, root: libraryRoot, id: id, manifest: manifest)
    }

    private func replace(_ previous: LibraryBook, stagedAt stage: URL) throws {
        try Task.checkCancellation()
        let backup = previous.directory.deletingLastPathComponent()
            .appendingPathComponent(".rollback-" + previous.id, isDirectory: true)
        try fileManager.moveItem(at: previous.directory, to: backup)
        do {
            try fileManager.moveItem(at: stage, to: previous.directory)
            try? fileManager.removeItem(at: backup)
        } catch {
            try? fileManager.moveItem(at: backup, to: previous.directory)
            throw error
        }
    }

    private func recoverReplacements(in root: URL) throws {
        let candidates = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
        for backup in candidates where backup.lastPathComponent.hasPrefix(".rollback-") {
            let id = String(backup.lastPathComponent.dropFirst(".rollback-".count))
            guard !id.isEmpty, FolioBook.isRelativePath(id) else { continue }
            let destination = root.appendingPathComponent(id, isDirectory: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: backup)
            } else {
                try fileManager.moveItem(at: backup, to: destination)
            }
        }
    }

    func unpack(_ entry: Entry, from archive: Archive, at destination: URL, limit: UInt64) async throws {
        guard entry.uncompressedSize > 0, entry.uncompressedSize <= limit,
              fileManager.createFile(atPath: destination.path, contents: nil) else {
            throw FolioImportError.invalid("A FolioBook file is empty, oversized, or could not be copied.")
        }
        let output = try BoundedOutput(url: destination, limit: entry.uncompressedSize)
        let crc = try await archive.extract(entry, bufferSize: 1024 * 1024) { chunk in
            try await output.write(chunk)
        }
        let written = try await output.finish()
        guard crc == entry.checksum, written == entry.uncompressedSize else {
            throw FolioImportError.invalid("A FolioBook file failed ZIP verification.")
        }
    }

    func validateEPUB(at url: URL) async throws {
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

    func checksum(of url: URL) async throws -> String {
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
