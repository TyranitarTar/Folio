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
        for path in CommandLine.arguments.dropFirst() {
            let manifest = try Data(contentsOf: URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)))
            _ = try FolioBook.decode(manifest)
        }
        print("FolioBook manifest and passage checks passed.")
    }
}
