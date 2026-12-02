import Foundation

struct FolioBook: Codable, Sendable {
    let format: String
    let version: Int
    let title: String
    let author: String?
    let sourceSha256: String
    let epub: String
    let preview: Bool?
    let incomplete: Bool?
    let chapters: [Chapter]
    var editionId: String? = nil
    var revision: Int? = nil
    var revisionId: String? = nil

    struct Chapter: Codable, Sendable {
        let file: String
        let title: String
        let durationMs: Int
        let audioSha256: String?
        let cues: [Cue]
        var chapterId: String? = nil
        var markers: [ChapterMarker]? = nil

        var duration: Double { Double(durationMs) / 1_000 }

        /// Preserve the last passage through quiet gaps, as on Android.
        func passage(at seconds: Double) -> Cue? {
            guard seconds.isFinite, seconds >= 0 else { return nil }
            var lower = 0
            var upper = cues.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if Double(cues[middle].startMs) / 1_000 <= seconds {
                    lower = middle + 1
                } else {
                    upper = middle
                }
            }
            return lower == 0 ? nil : cues[lower - 1]
        }
    }

    struct ChapterMarker: Codable, Equatable, Identifiable, Sendable {
        let title: String
        let startMs: Int
        var id: Int { startMs }
        var start: Double { Double(startMs) / 1_000 }
    }

    struct Cue: Codable, Equatable, Sendable {
        let startMs: Int
        let endMs: Int
        let href: String
        let fragment: String?
        let text: String
        let before: String?
        let after: String?
        let progression: Double?
        let cssSelector: String?
    }

    static func decode(_ data: Data) throws -> Self {
        let book = try JSONDecoder().decode(Self.self, from: data)
        guard book.format == "folio-audiobook", book.version == 1, book.epub == "book.epub",
              Self.isDigest(book.sourceSha256), (1...256).contains(book.chapters.count) else {
            throw FolioImportError.invalid("This FolioBook manifest or version is unsupported.")
        }
        if let editionId = book.editionId {
            guard editionId.hasPrefix("folio-"), isDigest(String(editionId.dropFirst(6))),
                  let revision = book.revision, revision > 0,
                  let revisionId = book.revisionId, isDigest(revisionId), book.incomplete != nil else {
                throw FolioImportError.invalid("The Studio snapshot identity is invalid.")
            }
            let identities = book.chapters.compactMap(\.chapterId)
            guard identities.count == book.chapters.count, Set(identities).count == identities.count,
                  book.chapters.allSatisfy({ $0.audioSha256 != nil }) else {
                throw FolioImportError.invalid("The Studio snapshot track identities are invalid.")
            }
        } else if book.revision != nil || book.revisionId != nil {
            throw FolioImportError.invalid("The Studio snapshot identity is incomplete.")
        }

        var audioPaths = Set<String>()
        var totalCues = 0
        for chapter in book.chapters {
            guard Self.isRelativePath(chapter.file), chapter.file.hasPrefix("audio/"),
                  ["mp3", "m4a", "m4b", "aac", "wav", "flac"].contains((chapter.file as NSString).pathExtension.lowercased()),
                  audioPaths.insert(chapter.file).inserted, (1...604_800_000).contains(chapter.durationMs),
                  chapter.audioSha256.map(Self.isDigest) ?? true else {
                throw FolioImportError.invalid("The FolioBook contains an invalid audio track.")
            }
            totalCues += chapter.cues.count
            guard totalCues <= 300_000 else {
                throw FolioImportError.invalid("The FolioBook contains too many passages.")
            }
            var previousStart = -1
            for cue in chapter.cues {
                guard cue.startMs >= 0, cue.startMs >= previousStart, cue.endMs > cue.startMs,
                      cue.endMs <= chapter.durationMs, Self.isRelativePath(cue.href),
                      !cue.href.contains("#"), !cue.text.isEmpty,
                      cue.progression.map({ (0...1).contains($0) }) ?? true else {
                    throw FolioImportError.invalid("The FolioBook contains an invalid passage.")
                }
                previousStart = cue.startMs
            }
        }
        return book
    }

    static func local(title: String, author: String?, source: String, hasEPUB: Bool, tracks: [Chapter]) -> Self {
        Self(format: "folio-local-media", version: 1, title: title, author: author,
             sourceSha256: source, epub: hasEPUB ? "book.epub" : "", preview: nil, incomplete: nil, chapters: tracks)
    }

    static func isRelativePath(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("\\") && !value.contains(":") &&
            !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
            value.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

enum FolioImportError: LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        }
    }
}
