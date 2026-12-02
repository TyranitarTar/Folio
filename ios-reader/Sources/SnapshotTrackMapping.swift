import Foundation

/// Resolves playback locations through an unambiguous source passage in both revisions.
struct SnapshotTrackMapping {
    private struct Key: Hashable {
        let href: String
        let fragment: String
        let selector: String
        let quote: String
        let before: String
        let after: String

        init(_ cue: FolioBook.Cue) {
            func clean(_ value: String?) -> String {
                (value ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            href = cue.href
            fragment = cue.fragment ?? ""
            selector = cue.cssSelector ?? ""
            quote = clean(cue.text)
            before = clean(cue.before)
            after = clean(cue.after)
        }
    }

    private let ordered: [FolioBook.Cue]
    private let old: [Key: [FolioBook.Cue]]
    private let replacement: [Key: [FolioBook.Cue]]
    private let maxEnds: [Int]

    init(old: FolioBook.Chapter, replacement: FolioBook.Chapter) {
        ordered = old.cues
        self.old = Dictionary(grouping: old.cues, by: Key.init)
        self.replacement = Dictionary(grouping: replacement.cues, by: Key.init)
        var maximum = 0
        maxEnds = old.cues.map {
            maximum = max(maximum, $0.endMs)
            return maximum
        }
    }

    func remap(seconds: Double) -> Double? {
        guard seconds.isFinite, (0...604_800).contains(seconds) else { return nil }
        let position = Int((seconds * 1_000).rounded())
        var lower = 0
        var upper = ordered.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if ordered[middle].startMs <= position { lower = middle + 1 }
            else { upper = middle }
        }
        var index = lower - 1
        var overlap: FolioBook.Cue?
        while index >= 0 && maxEnds[index] > position {
            if ordered[index].endMs > position {
                guard overlap == nil else { return nil }
                overlap = ordered[index]
            }
            index -= 1
        }
        guard let found = overlap else { return nil }
        let key = Key(found)
        guard !key.quote.isEmpty, old[key]?.count == 1, let matches = replacement[key], matches.count == 1,
              let next = matches.first else { return nil }
        let withinPassage = min(position - found.startMs, next.endMs - next.startMs - 1)
        return Double(next.startMs + withinPassage) / 1_000
    }
}
