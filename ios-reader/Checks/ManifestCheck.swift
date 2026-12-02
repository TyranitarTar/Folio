import Foundation

@main
struct ManifestCheck {
    static func main() throws {
        let document = """
        {
          "format": "folio-audiobook", "version": 1, "title": "Sample",
          "sourceSha256": "\(String(repeating: "a", count: 64))",
          "epub": "book.epub", "chapters": [
            {"file": "audio/chapter-0001.mp3", "title": "Chapter 1", "durationMs": 9000,
             "cues": [
               {"startMs": 2000, "endMs": 3000, "href": "EPUB/1.xhtml", "text": "First"},
               {"startMs": 5000, "endMs": 6500, "href": "EPUB/1.xhtml", "text": "Second"}
             ]},
            {"file": "audio/book.m4b", "title": "Chapter 2", "durationMs": 1000, "cues": []}
          ]
        }
        """
        let book = try FolioBook.decode(Data(document.utf8))
        let track = book.chapters[0]
        precondition(track.passage(at: 1.99) == nil)
        precondition(track.passage(at: 2)?.text == "First")
        precondition(track.passage(at: 3.01)?.text == "First")
        precondition(track.passage(at: 5)?.text == "Second")
        precondition(track.passage(at: .infinity) == nil)
        precondition(book.chapters[1].passage(at: 0.1) == nil)

        for malformed in [
            document.replacingOccurrences(of: "audio/book.m4b", with: "../book.m4b"),
            document.replacingOccurrences(of: "audio/book.m4b", with: "audio/chapter-0001.mp3"),
            document.replacingOccurrences(of: "\"startMs\": 5000", with: "\"startMs\": 1000"),
            document.replacingOccurrences(of: "\"endMs\": 6500", with: "\"endMs\": 10000"),
        ] {
            precondition((try? FolioBook.decode(Data(malformed.utf8))) == nil, "Accepted an invalid manifest")
        }
        let shifted = try FolioBook.decode(Data(document.replacingOccurrences(of: "\"startMs\": 2000, \"endMs\": 3000",
                                                                               with: "\"startMs\": 2500, \"endMs\": 3500").utf8))
        let snapshot = SnapshotTrackMapping(old: track, replacement: shifted.chapters[0])
        precondition(snapshot.remap(seconds: 2.4) == 2.9)
        precondition(snapshot.remap(seconds: 3.2) == nil)
        let duplicate = FolioBook.Chapter(file: track.file, title: track.title, durationMs: track.durationMs,
                                         audioSha256: nil, cues: [track.cues[0], track.cues[0], track.cues[1]])
        precondition(SnapshotTrackMapping(old: track, replacement: duplicate).remap(seconds: 2.4) == nil)

        var nero = Data([1, 0, 0, 0, 0, 0, 0, 0, 2])
        appendMarker(ticks: 0, title: "Åbning", to: &nero)
        appendMarker(ticks: 15_000_000, title: "Chapter 2", to: &nero)
        let chapters = try NeroChapters.decode(nero, durationMs: 2_500)
        precondition(chapters.map(\.startMs) == [0, 1_500])
        precondition(chapters.map(\.title) == ["Åbning", "Chapter 2"])
        precondition((try? NeroChapters.decode(Data(nero.dropLast()), durationMs: 2_500)) == nil)
        precondition(ReaderTapLayout.standard.action(x: 0.1, y: 0.6, rtl: false, inversion: .none) == .previous)
        precondition(ReaderTapLayout.standard.action(x: 0.1, y: 0.6, rtl: true, inversion: .none) == .next)
        precondition(ReaderTapLayout.edge.action(x: 0.5, y: 0.1, rtl: false, inversion: .vertical) == .previous)

        for path in CommandLine.arguments.dropFirst() {
            let manifest = try Data(contentsOf: URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)))
            _ = try FolioBook.decode(manifest)
        }
        if let folder = ProcessInfo.processInfo.environment["FOLIO_TOKEN_FIXTURES"] {
            try checkDanishTokens(at: URL(fileURLWithPath: folder, isDirectory: true))
        }
        print("FolioBook manifests, passage timing, Studio snapshot mapping, and Nero chapter checks passed.")
    }

    private static func appendMarker(ticks: UInt64, title: String, to data: inout Data) {
        let name = Data(title.utf8)
        data.append(contentsOf: (0..<8).reversed().map { UInt8(truncatingIfNeeded: ticks >> ($0 * 8)) })
        data.append(UInt8(name.count))
        data.append(name)
    }

    private static func checkDanishTokens(at directory: URL) throws {
        struct Case: Decodable { let text: String; let tokens: [Int32] }
        var checked = 0
        for model in ["pico", "plapre3"] {
            let tokenizer = try PicoTokenizer(Data(contentsOf: directory.appendingPathComponent("\(model)-tokenizer.json")))
            let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: directory.appendingPathComponent("\(model)-tokenizer-cases.json")))
            for entry in cases {
                let result = try tokenizer.encode(entry.text)
                guard result == entry.tokens else { throw FolioImportError.invalid("Token mismatch for \(model) reference case \(checked).") }
                checked += 1
            }
        }
        precondition(PicoTokenizer.normalize("Her er 42,5 ting") == "Her er toogfyrre komma fem ting.")
        print("Pico and Plapre 3 tokenizers passed \(checked) shared Android reference cases.")
    }
}
