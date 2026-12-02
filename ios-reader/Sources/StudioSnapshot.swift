import Foundation

enum StudioSnapshot {
    static func transfer(from previous: LibraryBook, to candidate: LibraryBook) throws {
        let old = previous.manifest
        let replacement = candidate.manifest
        guard old.sourceSha256 == replacement.sourceSha256,
              replacement.chapters.count >= old.chapters.count else {
            throw FolioImportError.invalid("This snapshot changes the original book or removes audio tracks.")
        }
        var changed: [Int: SnapshotTrackMapping] = [:]
        for index in old.chapters.indices {
            let before = old.chapters[index]
            let after = replacement.chapters[index]
            guard before.chapterId == after.chapterId else {
                throw FolioImportError.invalid("This snapshot changes the order of the existing tracks.")
            }
            if before.audioSha256 != after.audioSha256 {
                changed[index] = SnapshotTrackMapping(old: before, replacement: after)
            }
        }

        func remap(track: Int, seconds: Double) throws -> Double {
            guard old.chapters.indices.contains(track), seconds.isFinite, seconds >= 0 else {
                throw FolioImportError.invalid("A saved listening position is invalid.")
            }
            guard let mapping = changed[track] else { return seconds }
            guard let position = mapping.remap(seconds: seconds) else {
                throw FolioImportError.invalid("A saved listening position could not be matched to the new audio.")
            }
            return position
        }

        let cursorURL = AudioCursor.url(in: previous.directory)
        if FileManager.default.fileExists(atPath: cursorURL.path) {
            let cursor = try JSONDecoder().decode(AudioCursor.self, from: Data(contentsOf: cursorURL))
            let position = try remap(track: cursor.track, seconds: cursor.seconds)
            let updated = AudioCursor(track: cursor.track, seconds: position, speed: cursor.speed, updatedAt: cursor.updatedAt)
            try JSONEncoder().encode(updated).write(to: AudioCursor.url(in: candidate.directory), options: .atomic)
        }

        var record = try BookRecord.read(from: previous.directory)
        for index in record.annotations.indices {
            if let track = record.annotations[index].track, let position = record.annotations[index].position {
                record.annotations[index].position = try remap(track: track, seconds: position)
            }
        }
        for index in record.listeningSessions.indices {
            let entry = record.listeningSessions[index]
            record.listeningSessions[index].seconds = try remap(track: entry.track, seconds: entry.seconds)
        }
        try record.write(to: candidate.directory)
    }
}
