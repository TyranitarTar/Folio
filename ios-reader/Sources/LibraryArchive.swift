import Foundation
import ReadiumZIPFoundation

private struct LibraryArchive: Codable {
    struct Media: Codable {
        let name: String
        let size: UInt64
        let sha256: String
    }

    struct Item: Codable {
        let id: String
        let source: String
        let revisionID: String?
        let book: FolioBook?
        let record: BookRecord
        let cursor: AudioCursor?
        let media: [Media]
    }

    let format: String
    let version: Int
    let created: Date
    let shelves: [String]
    let items: [Item]
}

extension FolioLibrary {
    private var backupMetadataLimit: UInt64 { 20 * 1024 * 1024 }
    private var backupTotalLimit: UInt64 { 2 * 1024 * 1024 * 1024 }

    func makeBackup(shelves: [String], includeMedia: Bool) async throws -> URL {
        let books = try books()
        guard books.count <= 5_000 else { throw FolioImportError.invalid("A backup supports at most 5,000 books.") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let backup = folder.appendingPathComponent("Folio Library.zip")
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: folder) } }
        var items: [LibraryArchive.Item] = []
        var locations: [(String, URL)] = []
        var total: UInt64 = 0
        for book in books {
            let record = try BookRecord.read(from: book.directory)
            let cursorURL = AudioCursor.url(in: book.directory)
            let cursor = try FileManager.default.fileExists(atPath: cursorURL.path) ?
                JSONDecoder().decode(AudioCursor.self, from: Data(contentsOf: cursorURL)) : nil
            var files: [LibraryArchive.Media] = []
            if includeMedia {
                var media = book.hasEPUB ? [book.epub] : []
                media += book.manifest.chapters.indices.map { book.audio(at: $0) }
                if FileManager.default.fileExists(atPath: book.cover.path) { media.append(book.cover) }
                for file in media {
                    let values = try file.resourceValues(forKeys: [.fileSizeKey])
                    guard let size = values.fileSize, size > 0, UInt64(size) <= backupTotalLimit - total else {
                        throw FolioImportError.invalid("The backup exceeds 2 GB. Export reading data without media.")
                    }
                    total += UInt64(size)
                    let digest = try await checksum(of: file)
                    files.append(.init(name: file.lastPathComponent, size: UInt64(size), sha256: digest))
                    locations.append(("books/\(book.id)/\(file.lastPathComponent)", file))
                }
            }
            items.append(.init(id: book.id, source: book.manifest.sourceSha256,
                               revisionID: book.manifest.revisionId, book: includeMedia ? book.manifest : nil,
                               record: record, cursor: cursor, media: files))
        }
        let meta = LibraryArchive(format: "folio-apple-library", version: 1, created: Date(), shelves: shelves, items: items)
        let metadata = try JSONEncoder().encode(meta)
        guard UInt64(metadata.count) <= backupMetadataLimit, UInt64(metadata.count) <= backupTotalLimit - total else {
            throw FolioImportError.invalid("The backup metadata exceeds its size limit.")
        }
        let file = folder.appendingPathComponent("manifest.json")
        try metadata.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let archive = try await Archive(url: backup, accessMode: .create)
        try await archive.addEntry(with: "manifest.json", fileURL: file, compressionMethod: .deflate)
        for (path, media) in locations {
            try Task.checkCancellation()
            try await archive.addEntry(with: path, fileURL: media)
        }
        complete = true
        return backup
    }

    func restoreBackup(from source: URL) async throws -> (restored: Int, missing: Int, shelves: [String]) {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, UInt64(size) <= backupTotalLimit else { throw FolioImportError.invalid("Choose a Folio backup under 2 GB.") }
        let base = try root
        let stage = try makeStage(in: base)
        defer { try? FileManager.default.removeItem(at: stage) }
        let archive = try await Archive(url: source, accessMode: .read)
        let entries = try await archive.entries()
        guard entries.count <= 30_000, let first = entries.first, first.path == "manifest.json", first.type == .file else {
            throw FolioImportError.invalid("The archive is missing a Folio backup manifest.")
        }
        let manifestURL = stage.appendingPathComponent("manifest.json")
        try await unpack(first, from: archive, at: manifestURL, limit: backupMetadataLimit)
        let rawManifest = try Data(contentsOf: manifestURL)
        if let android = try? JSONSerialization.jsonObject(with: rawManifest) as? [String: Any],
           android["format"] as? String == "Folio", android["version"] as? Int == 1 {
            return try await restoreAndroid(android, entries: Array(entries.dropFirst()), archive: archive, stage: stage)
        }
        let manifest = try JSONDecoder().decode(LibraryArchive.self, from: rawManifest)
        guard manifest.format == "folio-apple-library", manifest.version == 1, manifest.items.count <= 5_000 else {
            throw FolioImportError.invalid("This Folio backup version is unsupported.")
        }
        var files: [String: LibraryArchive.Media] = [:]
        var itemIDs = Set<String>()
        var total = first.uncompressedSize
        for item in manifest.items {
            guard Self.backupID(item.id), itemIDs.insert(item.id).inserted, Self.backupDigest(item.source) else {
                throw FolioImportError.invalid("The backup has a duplicate or invalid book identity.")
            }
            if let book = item.book {
                try validateBackupBook(book, source: item.source, media: item.media)
            } else if !item.media.isEmpty {
                throw FolioImportError.invalid("Backup media is missing its book metadata.")
            }
            for file in item.media {
                let path = "books/\(item.id)/\(file.name)"
                guard files[path] == nil, !file.name.contains("/"), FolioBook.isRelativePath(file.name),
                      Self.backupDigest(file.sha256), file.size > 0, file.size <= backupTotalLimit - total else {
                    throw FolioImportError.invalid("The backup contains invalid media metadata.")
                }
                files[path] = file
                total += file.size
            }
        }
        for entry in entries.dropFirst() {
            guard let media = files.removeValue(forKey: entry.path), entry.type == .file, entry.uncompressedSize == media.size else {
                throw FolioImportError.invalid("This backup contains an unexpected or duplicate entry.")
            }
            let destination = stage.appendingPathComponent(entry.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await unpack(entry, from: archive, at: destination, limit: media.size)
            guard try await checksum(of: destination) == media.sha256 else {
                throw FolioImportError.invalid("A backup file does not match its saved checksum.")
            }
        }
        guard files.isEmpty else { throw FolioImportError.invalid("This backup is missing files.") }

        for item in manifest.items {
            if let book = item.book, book.epub == "book.epub" {
                let epub = stage.appendingPathComponent("books/\(item.id)/book.epub")
                try await validateEPUB(at: epub)
                guard try await checksum(of: epub) == item.source else {
                    throw FolioImportError.invalid("A backed-up EPUB has the wrong identity.")
                }
            }
        }
        var library = try books()
        var restored = 0
        var missing = 0
        for item in manifest.items {
            var book = library.first { $0.id == item.id }
            if book == nil, let manifest = item.book {
                let directory = stage.appendingPathComponent("books/\(item.id)")
                try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
                let created = try publish(stage: directory, root: base, id: item.id, manifest: manifest)
                library.append(created)
                book = created
            }
            guard let book, book.manifest.sourceSha256 == item.source else {
                missing += 1
                continue
            }
            let canMergeAudio = book.manifest.revisionId == item.revisionID
            try merge(item.record, cursor: canMergeAudio ? item.cursor : nil, into: book, mergeAudio: canMergeAudio)
            restored += 1
        }
        return (restored, missing, manifest.shelves)
    }

    private func validateBackupBook(_ book: FolioBook, source: String, media: [LibraryArchive.Media]) throws {
        guard book.sourceSha256 == source, book.version == 1, book.chapters.count <= 256 else {
            throw FolioImportError.invalid("The backup contains an invalid book.")
        }
        if book.format == "folio-audiobook" {
            _ = try FolioBook.decode(JSONEncoder().encode(book))
        } else {
            guard book.format == "folio-local-media", ["book.epub", ""].contains(book.epub),
                  !book.epub.isEmpty || !book.chapters.isEmpty else {
                throw FolioImportError.invalid("The backup contains an unsupported publication.")
            }
            for track in book.chapters {
                let ext = (track.file as NSString).pathExtension.lowercased()
                guard ["mp3", "m4a", "m4b", "aac", "wav", "flac", "aiff", "aif", "caf"].contains(ext),
                      (1...604_800_000).contains(track.durationMs), track.cues.isEmpty else {
                    throw FolioImportError.invalid("The backup contains an invalid audiobook track.")
                }
            }
        }
        var expected = book.epub.isEmpty ? Set<String>() : ["book.epub"]
        for (index, track) in book.chapters.enumerated() {
            let ext = (track.file as NSString).pathExtension.lowercased()
            expected.insert("track-\(index).\(ext)")
        }
        let names = Set(media.map(\.name))
        guard expected.isSubset(of: names), names.subtracting(expected).isSubset(of: ["cover.jpg"]) else {
            throw FolioImportError.invalid("The backup is missing audio or text.")
        }
    }

    func merge(_ incoming: BookRecord, cursor: AudioCursor?, into book: LibraryBook, mergeAudio: Bool) throws {
        let local = try BookRecord.read(from: book.directory)
        var result = incoming.updatedAt > local.updatedAt ? incoming.bounded() : local
        result.shelves.formUnion(local.shelves)
        result.shelves.formUnion(incoming.shelves)
        if (local.notebookUpdated ?? .distantPast) >= (incoming.notebookUpdated ?? .distantPast) {
            result.notebook = local.notebook
            result.notebookUpdated = local.notebookUpdated
        }
        var marks = Dictionary(local.annotations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for mark in incoming.annotations where mergeAudio || mark.track == nil {
            if marks[mark.id] == nil && (mark.locator != nil || mark.position != nil) { marks[mark.id] = mark }
        }
        result.annotations = marks.values.sorted { $0.date < $1.date }
        var history = Dictionary(local.listeningSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if mergeAudio {
            for session in incoming.listeningSessions where session.updated > (history[session.id]?.updated ?? .distantPast) {
                history[session.id] = session
            }
        }
        result.listeningSessions = history.values.sorted { $0.started < $1.started }
        try result.write(to: book.directory)
        if let cursor, book.manifest.chapters.indices.contains(cursor.track), cursor.seconds.isFinite,
           cursor.seconds >= 0, cursor.seconds <= book.manifest.chapters[cursor.track].duration,
           (0.5...3).contains(cursor.speed) {
            let file = AudioCursor.url(in: book.directory)
            let current = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(AudioCursor.self, from: $0) }
            if current == nil || (cursor.updatedAt ?? .distantPast) > (current?.updatedAt ?? .distantPast) {
                try JSONEncoder().encode(cursor).write(to: file, options: .atomic)
            }
        }
    }

    private func restoreAndroid(_ manifest: [String: Any], entries: [Entry], archive: Archive, stage: URL)
        async throws -> (restored: Int, missing: Int, shelves: [String]) {
        guard let books = manifest["books"] as? [[String: Any]], books.count <= 5_000 else {
            throw FolioImportError.invalid("This Android backup has invalid book metadata.")
        }
        let states = manifest["states"] as? [String: [String: Any]] ?? [:]
        let shelves = manifest["shelves"] as? [String] ?? []
        var entriesByPath: [String: Entry] = [:]
        var total: UInt64 = 0
        for entry in entries {
            let parts = entry.path.split(separator: "/")
            guard parts.count == 2, parts[0] == "books", parts[1].hasSuffix(".epub"),
                  Self.backupDigest(String(parts[1].dropLast(5))), entry.type == .file,
                  entry.uncompressedSize <= 200 * 1024 * 1024, entry.uncompressedSize <= backupTotalLimit - total,
                  entriesByPath.updateValue(entry, forKey: entry.path) == nil else {
                throw FolioImportError.invalid("The Android backup contains an invalid or duplicate book file.")
            }
            total += entry.uncompressedSize
        }
        var restored = 0
        var missing = 0
        var library = try self.books()
        var visited = Set<String>()
        for source in books {
            guard let digest = source["id"] as? String, Self.backupDigest(digest), visited.insert(digest).inserted else {
                throw FolioImportError.invalid("The Android backup contains an invalid book identity.")
            }
            var book = library.first { $0.hasEPUB && $0.manifest.sourceSha256 == digest && !$0.hasAudio }
            if book == nil, let media = entriesByPath["books/\(digest).epub"] {
                let sourceFolder = stage.appendingPathComponent(digest, isDirectory: true)
                try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: false)
                let epub = sourceFolder.appendingPathComponent("book.epub")
                try await unpack(media, from: archive, at: epub, limit: 200 * 1024 * 1024)
                guard try await checksum(of: epub) == digest else {
                    throw FolioImportError.invalid("A backed-up Android EPUB has an invalid checksum.")
                }
                let imported = try await importEPUB(from: epub)
                library.append(imported)
                book = imported
            }
            guard let book else { missing += 1; continue }
            try merge(Self.androidRecord(source, states: states, digest: digest), cursor: nil, into: book, mergeAudio: false)
            restored += 1
        }
        return (restored, missing, shelves)
    }

    private static func androidRecord(_ source: [String: Any], states: [String: [String: Any]], digest: String) -> BookRecord {
        var result = BookRecord()
        if let locator = source["locator"] { result.page = locatorJSON(locator) }
        if let opened = source["lastRead"] as? Double, opened > 0 {
            let date = Date(timeIntervalSince1970: opened / 1_000)
            result.updatedAt = date
            result.lastOpened = date
        }
        if let progress = source["progress"] as? Double, progress.isFinite { result.progress = min(1, max(0, progress)) }
        result.shelves = Set(source["shelves"] as? [String] ?? [])
        if source["readState"] as? String == "Read" || result.progress >= 0.99 { result.status = .finished }
        else if result.lastOpened != nil { result.status = .reading }
        if let locator = (states[digest + "-speech.json"] ?? states[digest + "-ai.json"])?["locator"] {
            result.speechPage = locatorJSON(locator)
        }
        if let locator = states[digest + "-guided.json"]?["locator"] { result.guidedPage = locatorJSON(locator) }
        for kind in ["bookmarks", "highlights"] {
            for mark in source[kind] as? [[String: Any]] ?? [] {
                guard let location = mark["locator"], let locator = locatorJSON(location) else { continue }
                let note = mark["note"] as? String ?? ""
                let quote = mark["label"] as? String ?? ""
                var annotation = BookAnnotation(kind: kind == "bookmarks" ? .bookmark : (note.isEmpty ? .highlight : .note),
                                                locator: locator, quote: quote, note: note)
                if let id = (mark["id"] as? String).flatMap(UUID.init(uuidString:)) { annotation.id = id }
                result.annotations.append(annotation)
            }
        }
        return result
    }

    private static func locatorJSON(_ value: Any) -> String? {
        if let string = value as? String { return string }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func backupDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func backupID(_ value: String) -> Bool {
        if backupDigest(value) { return true }
        return ["epub-", "audio-", "folio-"].contains { prefix in
            value.hasPrefix(prefix) && backupDigest(String(value.dropFirst(prefix.count)))
        }
    }
}
