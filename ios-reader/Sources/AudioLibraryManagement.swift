import CryptoKit
import Foundation

struct AudioFolder: Codable, Identifiable {
    let id: UUID
    let name: String
    var bookmark: Data
    var bookID: String
}

extension FolioLibrary {
    func audioFolders() throws -> [AudioFolder] {
        let file = try root.appendingPathComponent(".audio-folders.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([AudioFolder].self, from: Data(contentsOf: file))
    }

    func rememberAudioFolder(_ url: URL, book: LibraryBook) throws {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
        var folders = try audioFolders()
        if let index = folders.firstIndex(where: { $0.bookID == book.id && $0.name == url.lastPathComponent }) {
            folders[index].bookmark = bookmark
        } else {
            folders.append(AudioFolder(id: UUID(), name: url.lastPathComponent, bookmark: bookmark, bookID: book.id))
        }
        try saveFolders(folders)
    }

    func forgetAudioFolder(_ id: UUID) throws {
        try saveFolders(audioFolders().filter { $0.id != id })
    }

    func refreshAudioFolder(_ folder: AudioFolder) async throws -> LibraryBook {
        var stale = false
        let url = try URL(resolvingBookmarkData: folder.bookmark, options: [.withoutUI], relativeTo: nil,
                          bookmarkDataIsStale: &stale)
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        let old = try books().first { $0.id == folder.bookID }
        let book = try await importAudio(from: [url])
        if let old, old.id != book.id { try transferAudioData(from: old, to: book, selectedTrack: nil) }
        var folders = try audioFolders()
        if let index = folders.firstIndex(where: { $0.id == folder.id }) {
            folders[index].bookID = book.id
            if stale {
                folders[index].bookmark = try url.bookmarkData(options: [.minimalBookmark],
                                                               includingResourceValuesForKeys: nil, relativeTo: nil)
            }
            try saveFolders(folders)
        }
        return book
    }

    private func saveFolders(_ folders: [AudioFolder]) throws {
        let url = try root.appendingPathComponent(".audio-folders.json")
        try JSONEncoder().encode(folders).write(to: url, options: .atomic)
    }

    func splitAudiobook(_ parent: LibraryBook) async throws -> [LibraryBook] {
        guard parent.hasAudio, !parent.hasEPUB, parent.manifest.chapters.count > 1 else {
            throw FolioImportError.invalid("This audiobook does not contain separate playable files.")
        }
        let base = try root
        let library = try books()
        var children: [LibraryBook] = []
        for (index, track) in parent.manifest.chapters.enumerated() {
            try Task.checkCancellation()
            let source = parent.audio(at: index)
            let hash: String
            if let stored = track.audioSha256 { hash = stored }
            else { hash = try await checksum(of: source) }
            let identity = SHA256.hash(data: Data(hash.utf8)).map { String(format: "%02x", $0) }.joined()
            let id = "audio-\(identity)"
            if let existing = library.first(where: { $0.id == id }) {
                try transferAudioData(from: parent, to: existing, selectedTrack: index)
                children.append(existing)
                continue
            }
            let stage = try makeStage(in: base)
            defer { try? FileManager.default.removeItem(at: stage) }
            let ext = source.pathExtension.lowercased()
            let newTrack = FolioBook.Chapter(file: "audio/track-0.\(ext)", title: track.title, durationMs: track.durationMs,
                                            audioSha256: hash, cues: [], markers: track.markers)
            let manifest = FolioBook.local(title: track.title, author: parent.manifest.author, source: identity,
                                           hasEPUB: false, tracks: [newTrack])
            let candidate = LibraryBook(id: id, directory: stage, manifest: manifest)
            do { try FileManager.default.linkItem(at: source, to: candidate.audio(at: 0)) }
            catch { try FileManager.default.copyItem(at: source, to: candidate.audio(at: 0)) }
            if FileManager.default.fileExists(atPath: parent.cover.path) {
                try FileManager.default.copyItem(at: parent.cover, to: candidate.cover)
            }
            try JSONEncoder().encode(manifest).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
            try transferAudioData(from: parent, to: candidate, selectedTrack: index)
            children.append(try publish(stage: stage, root: base, id: id, manifest: manifest))
        }
        return children
    }

    private func transferAudioData(from old: LibraryBook, to new: LibraryBook, selectedTrack: Int?) throws {
        var mapping: [Int: Int] = [:]
        for (index, media) in old.manifest.chapters.enumerated() {
            if let selectedTrack, index != selectedTrack { continue }
            guard let digest = media.audioSha256 else { continue }
            let matches = new.manifest.chapters.indices.filter { new.manifest.chapters[$0].audioSha256 == digest }
            if matches.count == 1 { mapping[index] = matches[0] }
        }
        let record = try BookRecord.read(from: old.directory)
        var moved = BookRecord()
        moved.shelves = record.shelves
        moved.lastOpened = record.lastOpened
        moved.updatedAt = record.updatedAt
        moved.skipBack = record.skipBack
        moved.skipForward = record.skipForward
        if selectedTrack == nil {
            moved.notebook = record.notebook
            moved.notebookUpdated = record.notebookUpdated
        }
        moved.annotations = record.annotations.compactMap { mark in
            guard let track = mark.track, let mapped = mapping[track] else { return nil }
            var value = mark
            value.track = mapped
            return value
        }
        moved.listeningSessions = record.listeningSessions.compactMap { session in
            guard let mapped = mapping[session.track] else { return nil }
            var value = session
            value.track = mapped
            return value
        }
        let url = AudioCursor.url(in: old.directory)
        let oldCursor = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(AudioCursor.self, from: $0) }
        let cursor = oldCursor.flatMap { value in
            mapping[value.track].map { AudioCursor(track: $0, seconds: value.seconds, speed: value.speed, updatedAt: value.updatedAt) }
        }
        try merge(moved, cursor: cursor, into: new, mergeAudio: true)
    }
}
