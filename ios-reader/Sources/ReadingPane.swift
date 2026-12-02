import ReadiumNavigator
import ReadiumShared
import ReadiumStreamer
import SwiftUI
import WebKit

enum EPUBAccess {
    static func open(_ path: URL) async throws -> Publication {
        guard let url = path.anyURL.absoluteURL else {
            throw FolioImportError.invalid("The saved EPUB could not be opened.")
        }
        let client = EPUBOfflineClient()
        let retriever = AssetRetriever(httpClient: client)
        let parser = DefaultPublicationParser(httpClient: client, assetRetriever: retriever,
                                              pdfFactory: DefaultPDFDocumentFactory())
        let opener = PublicationOpener(parser: parser)
        let asset = try await retriever.retrieve(url: url).get()
        let publication = try await opener.open(asset: asset, allowUserInteraction: false).get()
        guard publication.conforms(to: .epub), !publication.isRestricted, !publication.readingOrder.isEmpty else {
            throw FolioImportError.invalid("This file is not a readable, unprotected EPUB.")
        }
        return publication
    }
}

private struct EPUBOfflineClient: HTTPClient {
    func stream(request: HTTPRequestConvertible,
                consume: @escaping (Data, Double?) -> HTTPResult<Void>) async -> HTTPResult<HTTPResponse> {
        .failure(.offline(nil))
    }
}

@MainActor
final class BookReader: NSObject, ObservableObject, EPUBNavigatorDelegate {
    let navigator: EPUBNavigatorViewController
    let publication: Publication
    let data: BookData
    @Published private(set) var progress = 0.0
    @Published private(set) var section = ""
    @Published private(set) var renderedPage: String?
    @Published var error: String?
    var onToggleControls: (() -> Void)?
    var onManualTurn: (() -> Void)?
    private let offlineRules: WKContentRuleList
    private var measurement: Task<Void, Never>?
    private var requested: FolioBook.Cue?
    private var displayed: FolioBook.Cue?
    private var followingTask: Task<Void, Never>?

    static func open(_ book: LibraryBook, data: BookData, passage: FolioBook.Cue?, initialLocator: String? = nil) async throws -> BookReader {
        let publication = try await EPUBAccess.open(book.epub)
        guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "FolioOfflineEPUB",
            encodedContentRuleList: #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
        ) else { throw FolioImportError.invalid("The EPUB offline rules could not be prepared.") }
        return try BookReader(publication: publication, data: data, passage: passage, rules: rules, initialLocator: initialLocator)
    }

    private init(publication: Publication, data: BookData, passage: FolioBook.Cue?, rules: WKContentRuleList,
                 initialLocator: String?) throws {
        self.publication = publication
        self.data = data
        offlineRules = rules
        let saved = (initialLocator ?? data.record.page).flatMap { try? Locator(jsonString: $0) }
        let location = saved ?? passage.flatMap { Self.locator(for: $0, in: publication) }
        let config = EPUBNavigatorViewController.Configuration(preferences: Self.preferences(data.record.style))
        navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: location, config: config)
        super.init()
        navigator.delegate = self
        updateAnnotations()
    }

    func navigator(_ navigator: EPUBNavigatorViewController, setupUserScripts controller: WKUserContentController) {
        controller.add(offlineRules)
    }

    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        section = locator.title ?? ""
        progress = locator.locations.totalProgression ?? progress
        if let page = locator.jsonString, page != data.record.page {
            data.change {
                $0.page = page
                $0.progress = progress
                if progress >= 0.99 { $0.status = .finished }
            }
        }
    }

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {
        self.error = error.localizedDescription
    }

    func navigator(_ navigator: VisualNavigator, didTapAt point: CGPoint) {
        let size = self.navigator.view.bounds.size
        guard size.width > 0, size.height > 0, self.navigator.currentSelection == nil else { return }
        let style = data.record.style
        let rtl = style.direction == .rightToLeft ||
            (style.direction == .automatic && publication.metadata.readingProgression == .rtl)
        switch style.tapLayout.action(x: Double(point.x / size.width), y: Double(point.y / size.height),
                                     rtl: rtl, inversion: style.tapInversion) {
        case .menu: onToggleControls?()
        case .next: Task { await move(forward: true) }
        case .previous: Task { await move(forward: false) }
        }
    }

    func navigator(_ navigator: EPUBNavigatorViewController, viewportDidChange viewport: EPUBNavigatorViewController.Viewport?) {
        measurement?.cancel()
        guard let viewport, viewport.readingOrder.count == 1, let href = viewport.readingOrder.first else { return }
        let size = navigator.view.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let style = data.record.style
        let styleKey = [style.font, String(style.fontSize), String(style.margins), String(style.lineHeight),
                        String(style.publisherStyles), style.direction.rawValue, String(style.scrolling),
                        String(Int(size.width)), String(Int(size.height))].joined(separator: "|")
        let layoutKey = href.string + "|" + styleKey
        if let count = data.record.renderedCounts[layoutKey] {
            showPage(count: count, progression: viewport.progressions[href]?.lowerBound ?? 0)
            return
        }
        measurement = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            let script = """
            (() => {
                const root = document.scrollingElement;
                const vertically = \(style.scrolling);
                const extent = vertically ? root?.scrollHeight : root?.scrollWidth;
                const page = vertically ? window.innerHeight : window.innerWidth;
                return page > 0 && extent > 0 ? Math.max(1, Math.ceil(extent / page - 0.01)) : 0;
            })();
            """
            let result = try? await navigator.evaluateJavaScript(script).get()
            guard !Task.isCancelled, let pages = result as? NSNumber, (1...100_000).contains(pages.intValue) else { return }
            let count = pages.intValue
            data.change {
                if $0.renderedCounts.count >= 4_000 { $0.renderedCounts.removeAll(keepingCapacity: true) }
                $0.renderedCounts[layoutKey] = count
            }
            showPage(count: count, progression: viewport.progressions[href]?.lowerBound ?? 0)
        }
    }

    private func showPage(count: Int, progression: Double) {
        let kind = data.record.style.scrolling ? "Screen" : "Page"
        let bounded = progression.isFinite ? min(1, max(0, progression)) : 0
        let current = min(count, max(1, Int((bounded * Double(count) + 0.01).rounded(.down)) + 1))
        renderedPage = "\(kind) \(current) of \(count)"
    }

    func move(forward: Bool) async {
        onManualTurn?()
        let options = NavigatorGoOptions(animated: data.record.style.animatedTurns)
        if forward { await navigator.goForward(options: options) }
        else { await navigator.goBackward(options: options) }
    }

    func move(to location: Locator) async {
        onManualTurn?()
        await navigator.go(to: location, options: .init(animated: data.record.style.animatedTurns))
    }

    func seek(to progress: Double) async {
        if let locator = await publication.locate(progression: min(max(progress, 0), 1)) { await move(to: locator) }
    }

    func contents() async throws -> [ReadiumShared.Link] {
        try await publication.tableOfContents().get()
    }

    func openContents(_ link: ReadiumShared.Link) async {
        onManualTurn?()
        await navigator.go(to: link, options: .init(animated: false))
    }

    func search(_ query: String) async throws -> [Locator] {
        let iterator = try await publication.search(query: query).get()
        defer { iterator.close() }
        var matches: [Locator] = []
        while let page = try await iterator.next().get() {
            try Task.checkCancellation()
            matches.append(contentsOf: page.locators.prefix(500 - matches.count))
            if matches.count == 500 { break }
        }
        return matches
    }

    func lineEnds(at locator: Locator, text: String, words: [Range<String.Index>]) async -> [Int] {
        guard words.count <= 1000 else { return [] }
        if navigator.currentLocation?.href != locator.href {
            guard await navigator.go(to: locator, options: .none) else { return [] }
        }
        let parameters: [String: Any] = [
            "text": text,
            "selector": locator.locations["cssSelector"] as? String ?? "",
            "starts": words.map { NSRange($0, in: text).location }
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: parameters),
              let encoded = String(data: data, encoding: .utf8) else { return [] }
        let script = """
        (() => {
            const p = \(encoded);
            let node = null;
            if (p.selector) {
                try { node = document.querySelector(p.selector); } catch {}
            }
            if (node?.textContent !== p.text) {
                const candidates = [...document.querySelectorAll("p,li,blockquote,h1,h2,h3,h4,h5,h6,dt,dd,figcaption")];
                const matches = candidates.slice(0, 4000).filter(item => item.textContent === p.text);
                node = matches.length === 1 ? matches[0] : null;
            }
            if (!node) return [];
            const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
            const pieces = [];
            let current;
            let offset = 0;
            while ((current = walker.nextNode())) {
                pieces.push({ node: current, start: offset, end: offset + current.length });
                offset += current.length;
            }
            const vertical = getComputedStyle(node).writingMode.startsWith("vertical");
            let index = 0;
            let previous = null;
            const lines = [];
            for (let word = 0; word < p.starts.length; word++) {
                const start = p.starts[word];
                while (index < pieces.length && pieces[index].end <= start) index++;
                if (index >= pieces.length) return [];
                const piece = pieces[index];
                const range = document.createRange();
                range.setStart(piece.node, start - piece.start);
                range.setEnd(piece.node, Math.min(piece.node.length, start - piece.start + 1));
                const rect = range.getBoundingClientRect();
                const coordinate = vertical ? rect.left : rect.top;
                if (previous !== null && Math.abs(coordinate - previous) > 3) lines.push(word);
                previous = coordinate;
            }
            lines.push(p.starts.length);
            return lines;
        })();
        """
        guard let result = try? await navigator.evaluateJavaScript(script).get(),
              let indices = result as? [NSNumber] else { return [] }
        return indices.map(\.intValue).filter { $0 > 0 && $0 <= words.count }
    }

    func currentLocator(preferSelection: Bool = false) -> Locator? {
        if preferSelection, let original = navigator.currentSelection?.locator { return original }
        return navigator.currentLocation
    }

    func addAnnotation(_ kind: BookAnnotation.Kind, at locator: Locator, note: String = "") {
        let item = BookAnnotation(kind: kind, locator: locator.jsonString, quote: locator.text.highlight ?? "", note: note)
        data.change(immediate: true) { $0.annotations.append(item) }
        navigator.clearSelection()
        updateAnnotations()
    }

    func updateAnnotations() {
        let decorations = data.record.annotations.compactMap { item -> Decoration? in
            guard item.kind == .highlight || item.kind == .note, !item.quote.isEmpty,
                  let json = item.locator, let locator = try? Locator(jsonString: json) else { return nil }
            return Decoration(id: item.id.uuidString, locator: locator, style: .highlight(tint: .systemYellow))
        }
        navigator.apply(decorations: decorations, in: "book-marks")
    }

    func apply(_ style: ReadingStyle) {
        navigator.submitPreferences(Self.preferences(style))
    }

    private static func preferences(_ style: ReadingStyle) -> EPUBPreferences {
        let theme: ReadiumNavigator.Theme = switch style.palette {
        case .paper: .light
        case .sepia: .sepia
        case .night: .dark
        }
        let direction: ReadiumNavigator.ReadingProgression? = switch style.direction {
        case .automatic: nil
        case .leftToRight: .ltr
        case .rightToLeft: .rtl
        }
        return EPUBPreferences(fontFamily: style.font == "Publisher" ? nil : FontFamily(rawValue: style.font),
                               fontSize: style.fontSize, lineHeight: style.lineHeight, pageMargins: style.margins,
                               publisherStyles: style.publisherStyles, readingProgression: direction,
                               scroll: style.scrolling, theme: theme)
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
