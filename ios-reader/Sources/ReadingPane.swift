import ReadiumNavigator
import ReadiumShared
import ReadiumStreamer
import SwiftUI

@MainActor
final class BookReader {
    let navigator: EPUBNavigatorViewController
    private let publication: Publication
    private var requested: FolioBook.Cue?
    private var displayed: FolioBook.Cue?
    private var followingTask: Task<Void, Never>?

    static func open(_ book: LibraryBook, passage: FolioBook.Cue?) async throws -> BookReader {
        guard let url = book.epub.anyURL.absoluteURL else {
            throw FolioImportError.invalid("The saved EPUB could not be opened.")
        }
        let client = DefaultHTTPClient()
        let retriever = AssetRetriever(httpClient: client)
        let parser = DefaultPublicationParser(httpClient: client, assetRetriever: retriever,
                                              pdfFactory: DefaultPDFDocumentFactory())
        let opener = PublicationOpener(parser: parser)
        let asset = try await retriever.retrieve(url: url).get()
        let publication = try await opener.open(asset: asset, allowUserInteraction: false).get()
        guard publication.conforms(to: .epub), !publication.readingOrder.isEmpty else {
            throw FolioImportError.invalid("The FolioBook does not contain a readable EPUB.")
        }
        return try BookReader(publication: publication, passage: passage)
    }

    private init(publication: Publication, passage: FolioBook.Cue?) throws {
        self.publication = publication
        let location = passage.flatMap { Self.locator(for: $0, in: publication) }
        navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: location)
    }

    func follow(_ passage: FolioBook.Cue?) {
        requested = passage
        guard let passage else {
            displayed = nil
            navigator.apply(decorations: [], in: "narration")
            return
        }
        guard followingTask == nil, displayed != passage else { return }
        followingTask = Task { [weak self] in await self?.moveToLatestPassage() }
    }

    private func moveToLatestPassage() async {
        defer { followingTask = nil }
        while let cue = requested, cue != displayed {
            guard let location = Self.locator(for: cue, in: publication) else {
                displayed = cue
                navigator.apply(decorations: [], in: "narration")
                continue
            }
            for attempt in 0..<4 {
                guard requested == cue else { break }
                if await navigator.go(to: location, options: .init(animated: false)) { break }
                if attempt < 3 { try? await Task.sleep(for: .milliseconds(150)) }
            }
            guard requested == cue else { continue }
            displayed = cue
            navigator.apply(decorations: [
                Decoration(id: "current", locator: location, style: .highlight(tint: .systemOrange))
            ], in: "narration")
        }
    }

    private static func locator(for cue: FolioBook.Cue, in publication: Publication) -> Locator? {
        func path(_ href: String) -> String? {
            href.components(separatedBy: "#").first.map { $0.removingPercentEncoding ?? $0 }
                .map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 }
        }
        let wanted = path(cue.href)
        guard let link = publication.readingOrder.first(where: { path($0.href) == wanted }),
              let mediaType = link.mediaType else { return nil }
        let fragment = cue.fragment.flatMap { $0.isEmpty ? nil : $0 }
        var alternatives: [String: Any] = [:]
        if let selector = cue.cssSelector, !selector.isEmpty { alternatives["cssSelector"] = selector }
        return Locator(href: link.url(), mediaType: mediaType,
                       locations: .init(fragments: fragment.map { [$0] } ?? [],
                                        progression: cue.progression, otherLocations: alternatives),
                       text: .init(after: cue.after, before: cue.before, highlight: cue.text))
    }
}

struct ReadingPane: UIViewControllerRepresentable {
    let reader: BookReader

    func makeUIViewController(context: Context) -> EPUBNavigatorViewController { reader.navigator }
    func updateUIViewController(_ controller: EPUBNavigatorViewController, context: Context) {}
}
