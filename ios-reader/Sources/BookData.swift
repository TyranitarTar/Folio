import Foundation
import SwiftUI

enum ReadingStatus: String, Codable, CaseIterable {
    case new, reading, finished
    var title: String { rawValue.capitalized }
}

struct ReadingStyle: Codable, Equatable {
    enum Palette: String, Codable, CaseIterable { case paper, sepia, night }
    enum Direction: String, Codable, CaseIterable { case automatic, leftToRight, rightToLeft }

    var palette: Palette = .paper
    var font = "Publisher"
    var fontSize = 1.0
    var lineHeight = 1.5
    var margins = 1.0
    var scrolling = false
    var publisherStyles = true
    var direction: Direction = .automatic
    var animatedTurns = true
    var awakeMinutes = 10
    var tapLayout: ReaderTapLayout = .standard
    var tapInversion: ReaderTapLayout.Inversion = .none
}

struct BookAnnotation: Codable, Identifiable {
    enum Kind: String, Codable { case bookmark, highlight, note, quote }

    var id: UUID
    let kind: Kind
    let date: Date
    let locator: String?
    var track: Int?
    var position: Double?
    let quote: String
    var note: String

    init(kind: Kind, locator: String? = nil, track: Int? = nil, position: Double? = nil,
         quote: String = "", note: String = "") {
        id = UUID()
        date = Date()
        self.kind = kind
        self.locator = locator
        self.track = track
        self.position = position
        self.quote = quote
        self.note = note
    }

    var title: String {
        if !quote.isEmpty { return quote }
        if !note.isEmpty { return note }
        return kind.rawValue.capitalized
    }
}

struct ListeningSession: Codable, Identifiable {
    let id: UUID
    let started: Date
    var updated: Date
    var track: Int
    var seconds: Double
    var listened: Double

    init(track: Int, seconds: Double, started: Date = Date()) {
        id = UUID()
        self.started = started
        updated = started
        self.track = track
        self.seconds = seconds
        listened = 0
    }
}

struct GuideSettings: Codable, Equatable {
    enum Unit: String, Codable, CaseIterable { case wordsPerMinute = "WPM", charactersPerSecond = "CPS" }
    enum Focus: String, Codable, CaseIterable {
        case window = "Moving window"
        case groups = "Word groups"
        case line = "Rendered lines"
        case paragraph = "Paragraph"
    }

    var unit: Unit = .wordsPerMinute
    var focus: Focus = .window
    var wordsPerMinute = 250.0
    var charactersPerSecond = 20.0
    var wordsPerFocus = 4
    var punctuationPause = true
    var paragraphPause = true
    var longWordWeight = false
    var paragraphNavigation = false
    var practiceMinutes = 0
    var rampPractice = false
}

struct ReadingPractice: Codable, Identifiable {
    let id: UUID
    let date: Date
    let words: Int
    let seconds: Double
    var reflection: String? = nil
}

struct BookRecord: Codable {
    var status: ReadingStatus = .new
    var shelves: Set<String> = []
    var lastOpened: Date?
    var page: String?
    var progress: Double = 0
    var updatedAt = Date.distantPast
    var style = ReadingStyle()
    var annotations: [BookAnnotation] = []
    var notebook = ""
    var notebookUpdated: Date?
    var listeningSessions: [ListeningSession] = []
    var guide = GuideSettings()
    var practices: [ReadingPractice] = []
    var guidedPage: String?
    var guidedOffset = 0
    var speechPage: String?
    var speechOffset = 0
    var voice: String?
    var speechRate: Float = 1
    var neuralVoice: NeuralSelection?
    var neuralCheckpoint: NeuralCheckpoint?
    var inferenceThreads = 2
    var passageOffset = 0.0
    var skipBack = 10.0
    var skipForward = 30.0
    var resumeRewind = 0.0
    var resumeAfter = 60.0
    var protectedChapterSeeking = false
    var renderedCounts: [String: Int] = [:]

    static func url(in directory: URL) -> URL { directory.appendingPathComponent("reading.json") }

    static func read(from directory: URL) throws -> Self {
        let url = url(in: directory)
        guard FileManager.default.fileExists(atPath: url.path) else {
            var fresh = Self()
            if let stored = UserDefaults.standard.data(forKey: "defaultReadingStyle"),
               let style = try? JSONDecoder().decode(ReadingStyle.self, from: stored) { fresh.style = style }
            return fresh
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)).bounded()
    }

    func write(to directory: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.url(in: directory), options: .atomic)
    }

    func bounded() -> Self {
        var value = self
        value.progress = min(1, max(0, progress))
        value.style.fontSize = min(2.4, max(0.6, style.fontSize))
        value.style.lineHeight = min(2.5, max(1, style.lineHeight))
        value.style.margins = min(2, max(0.5, style.margins))
        value.style.awakeMinutes = min(30, max(-1, style.awakeMinutes))
        value.guide.wordsPerMinute = min(1_200, max(30, guide.wordsPerMinute))
        value.guide.charactersPerSecond = min(200, max(1, guide.charactersPerSecond))
        value.guide.wordsPerFocus = min(8, max(1, guide.wordsPerFocus))
        value.guide.practiceMinutes = min(30, max(0, guide.practiceMinutes))
        value.speechRate = min(3, max(0.5, speechRate))
        value.inferenceThreads = min(8, max(1, inferenceThreads))
        value.passageOffset = min(30, max(-30, passageOffset))
        value.skipBack = min(60, max(5, skipBack))
        value.skipForward = min(60, max(5, skipForward))
        value.resumeRewind = min(30, max(0, resumeRewind))
        value.resumeAfter = min(600, max(0, resumeAfter))
        return value
    }
}

@MainActor
final class BookData: ObservableObject {
    @Published private(set) var record: BookRecord
    @Published var error: String?
    private let directory: URL
    private var saveTask: Task<Void, Never>?
    private var writable = true

    init(book: LibraryBook) {
        directory = book.directory
        do {
            record = try BookRecord.read(from: directory)
        } catch {
            record = BookRecord()
            writable = false
            self.error = "Saved reading data could not be opened."
        }
    }

    func set<Value>(_ key: WritableKeyPath<BookRecord, Value>, to value: Value, immediate: Bool = false) {
        change(immediate: immediate) { $0[keyPath: key] = value }
    }

    func change(immediate: Bool = false, _ update: (inout BookRecord) -> Void) {
        guard writable else { return }
        update(&record)
        record.updatedAt = Date()
        if immediate {
            flush()
        } else {
            saveTask?.cancel()
            saveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { self?.flush() }
            }
        }
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard writable else { return }
        do {
            try record.write(to: directory)
        } catch {
            self.error = "Could not save reading data. \(error.localizedDescription)"
        }
    }
}
