import AVKit
import Combine
import ReadiumShared
import SwiftUI

@main
struct FolioApp: App {
    @AppStorage("appAppearance") private var appearance: AppAppearance = .system

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .tint(FolioColors.accent)
                .preferredColorScheme(appearance.scheme)
        }
    }
}

@MainActor
struct BookScreen: View {
    private enum Panel: String, Identifiable {
        case chapters, playerControls, passageAppearance, contents, search, marks, notebook, style, settings, sleep, history, speech, guide, statistics, dictionary
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("audioPassageFontSize") private var passageFontSize = AudioPassageText.defaultSize
    @AppStorage("audioPassageTypeface") private var passageTypeface: AudioPassageTypeface = .serif
    @AppStorage("audioPassageLineSpacing") private var passageLineSpacing = AudioPassageText.defaultLineSpacing
    @StateObject private var playback: BookPlayback
    @StateObject private var data: BookData
    @State private var reader: BookReader?
    @State private var readerError: String?
    @State private var following = true
    @State private var controlsVisible = true
    @State private var readingMode: Bool
    @State private var panel: Panel?
    @State private var noteLocation: Locator?
    @State private var dictionaryTerm = ""
    @State private var enteringNote = false
    @State private var draftNote = ""
    @StateObject private var activity = ReadingActivity()
    @State private var scrubbing = false
    @State private var scrubPosition = 0.0
    @State private var chapterDraft: Double?
    @State private var awakeTask: Task<Void, Never>?
    private let book: LibraryBook
    private let initialAnnotation: BookAnnotation?

    init(book: LibraryBook, preferListening: Bool, annotation: BookAnnotation? = nil) {
        self.book = book
        initialAnnotation = annotation
        let data = BookData(book: book)
        _data = StateObject(wrappedValue: data)
        _playback = StateObject(wrappedValue: BookPlayback(book: book, data: data))
        _readingMode = State(initialValue: book.hasEPUB && !preferListening)
    }

    var body: some View {
        NavigationStack { bookPresentation }
    }

    private var bookPresentation: some View {
        bookUpdates
            .onChange(of: scenePhase) { _, phase in handleScenePhase(phase) }
            .onDisappear { closeBook() }
            .sheet(item: $panel) { panelView($0) }
            .alert("Add note", isPresented: $enteringNote) {
                TextField("Note", text: $draftNote)
                Button("Save") {
                    if let reader, let noteLocation, !draftNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        reader.addAnnotation(.note, at: noteLocation, note: draftNote)
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .errorAlert($playback.error)
            .errorAlert($data.error)
            .errorAlert($activity.error)
    }

    private var bookUpdates: some View {
        bookNavigation
            .task { await openBook() }
            .onChange(of: playback.passage) { _, _ in updateFollow() }
            .onChange(of: playback.chapterNumber) { _, _ in chapterDraft = nil }
            .onChange(of: playback.track) { _, _ in chapterDraft = nil }
            .onChange(of: data.record.style) { _, style in
                reader?.apply(style)
                refreshAwake()
            }
            .onChange(of: data.record.page) { _, _ in
                if !playback.playing { refreshAwake() }
            }
            .onChange(of: data.record.passageOffset) { _, _ in playback.updatePassage() }
            .onChange(of: [data.record.skipBack, data.record.skipForward]) { _, _ in playback.updateRemoteIntervals() }
            .onChange(of: data.record.annotations.count) { _, _ in reader?.updateAnnotations() }
            .onChange(of: following) { _, _ in updateFollow() }
            .onChange(of: activity.modes?.running) { _, _ in refreshAwake() }
    }

    private var bookNavigation: some View {
        bookContent
            .background(FolioColors.surface.ignoresSafeArea())
            .navigationTitle(book.manifest.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(controlsVisible ? .visible : .hidden, for: .navigationBar)
            .toolbarBackground(FolioColors.surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Library", systemImage: "chevron.backward") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if reader != nil, readingMode {
                        Button("Search book", systemImage: "magnifyingglass") { panel = .search }
                            .labelStyle(.iconOnly)
                        Button("Aa") { panel = .style }
                            .accessibilityLabel("Reading appearance")
                    } else if !readingMode && book.hasEPUB {
                        Button("Aa") { panel = .passageAppearance }
                            .accessibilityLabel("Passage appearance")
                    }
                    toolsMenu
                }
            }
    }

    private var bookContent: some View {
        VStack(spacing: 0) {
            mainContent
            if controlsVisible, readingMode, let reader { readingControls(reader) }
            if let modes = activity.modes { ReadingModeBar(modes: modes) }
            if readingMode, book.hasAudio, activity.modes?.isActive != true {
                Divider()
                transport
            }
        }
    }

    private func openBook() async {
        data.change(immediate: true) {
            $0.lastOpened = Date()
            if $0.status == .new { $0.status = .reading }
        }
        if book.hasAudio {
            playback.open()
            if let track = initialAnnotation?.track, let position = initialAnnotation?.position {
                playback.selectTrack(track, at: position)
            }
        }
        if book.hasEPUB {
            do {
                let opened = try await BookReader.open(book, data: data, passage: playback.passage,
                                                       initialLocator: initialAnnotation?.locator)
                reader = opened
                let modes = ReadingModes(reader: opened) {
                    if book.hasAudio { playback.suspendForReadingMode() }
                }
                activity.modes = modes
                opened.onToggleControls = { controlsVisible.toggle() }
                opened.onManualTurn = { [weak modes] in
                    modes?.pauseForNavigation()
                    if book.hasAudio, following, playback.playing { playback.pause() }
                    refreshAwake()
                }
                playback.beforePlay = { [weak modes] in modes?.stop() }
                refreshAwake()
            } catch { readerError = error.localizedDescription }
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            updateFollow()
            refreshAwake()
        } else {
            activity.modes?.pauseGuided()
            data.flush()
            playback.checkpoint()
            refreshAwake()
        }
    }

    private func closeBook() {
        awakeTask?.cancel()
        UIApplication.shared.isIdleTimerDisabled = false
        reader?.onToggleControls = nil
        reader?.onManualTurn = nil
        activity.modes?.stop()
        playback.close()
        data.flush()
    }

    @ViewBuilder private var mainContent: some View {
        if readingMode {
            if let reader {
                ReadingPane(reader: reader)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let readerError {
                ContentUnavailableView("Unable to open the EPUB", systemImage: "book.closed",
                                       description: Text(readerError))
            } else {
                ProgressView("Opening book")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            listeningPage
        }
    }

    private func readingControls(_ reader: BookReader) -> some View {
        VStack(spacing: 0) {
            ReadingNavigation(reader: reader, openContents: { panel = .contents }, saveBookmark: {
                if let location = reader.currentLocator() { reader.addAnnotation(.bookmark, at: location) }
            }, openStatistics: { panel = .statistics })
            HStack(spacing: 12) {
                Button("Guided reading", systemImage: "play") { panel = .guide }
                if book.hasAudio {
                    Button("Listen", systemImage: "headphones") { showReading(false) }
                }
                Button("Read aloud", systemImage: "speaker.wave.2") { panel = .speech }
            }
            .font(.caption.weight(.medium))
            .lineLimit(1).minimumScaleFactor(0.75)
            .frame(minHeight: 44)
            .padding(.horizontal, 10)
        }
        .background(FolioColors.surface)
    }

    @ViewBuilder private var listeningPage: some View {
        if book.hasEPUB { readAlongPlayer }
        else { audioOnlyPlayer }
    }

    private var readAlongPlayer: some View {
        GeometryReader { geometry in
            if geometry.size.height >= 480 && !dynamicTypeSize.isAccessibilitySize {
                readAlongLayout(expandsPassage: true)
            } else {
                ScrollView { readAlongLayout(expandsPassage: false) }
            }
        }
        .frame(maxWidth: 580)
        .frame(maxWidth: .infinity)
        .foregroundStyle(FolioColors.ink)
    }

    private func readAlongLayout(expandsPassage: Bool) -> some View {
        VStack(spacing: 10) {
            readAlongHeader
            compactBookProgress
            currentPassage(expands: expandsPassage)
            playbackButtons(playHeight: 52, skipHeight: 48)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var readAlongHeader: some View {
        HStack(spacing: 10) {
            LibraryCover(book: book, fillsFrame: true).frame(width: 42, height: 56)
            Button { panel = .playerControls } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let author = book.manifest.author, !author.isEmpty {
                            Text(author).font(.subheadline.weight(.semibold)).lineLimit(1)
                        }
                        Text("Chapter \(playback.chapterNumber)")
                            .font(.footnote.weight(.semibold)).foregroundStyle(FolioColors.accent)
                        if book.manifest.preview == true || book.manifest.incomplete == true {
                            Text(book.manifest.preview == true ? "Preview recording" : "Partial recording")
                                .font(.caption).foregroundStyle(FolioColors.muted)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "slider.horizontal.3").foregroundStyle(FolioColors.accent)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Player controls")
            .accessibilityValue("Chapter \(playback.chapterNumber)")
            .accessibilityHint("Opens chapter, playback and listening controls")

            Button { showReading(true) } label: {
                Image(systemName: "book")
                    .frame(width: 44, height: 44)
                    .foregroundStyle(FolioColors.accentInk)
                    .background(FolioColors.accentFill, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Read FolioBook")
        }
    }

    private var compactBookProgress: some View {
        VStack(spacing: 4) {
            ProgressView(value: playback.bookPosition, total: max(1, playback.bookDuration))
                .accessibilityLabel(book.manifest.incomplete == true ? "Available audio progress" : "Audiobook progress")
            HStack {
                Text("\(FolioTime.label(playback.bookPosition)) / \(FolioTime.label(playback.bookDuration))")
                Spacer(minLength: 6)
                Text("\(FolioTime.label((playback.bookDuration - playback.bookPosition) / Double(playback.speed))) left at \(speedLabel(playback.speed))")
                    .foregroundStyle(FolioColors.muted)
            }
            .font(.caption.monospacedDigit())
        }
    }

    private func currentPassage(expands: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Current passage")
                .font(.caption.weight(.semibold)).foregroundStyle(FolioColors.accent)
                .accessibilityAddTraits(.isHeader)
            if expands {
                ViewThatFits(in: .vertical) {
                    passageText
                    ScrollView { passageText }
                        .id(playback.passage?.startMs)
                        .id(playback.track)
                }
            } else {
                passageText
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: expands ? .infinity : nil, alignment: .topLeading)
        .background(FolioColors.raised, in: RoundedRectangle(cornerRadius: 14))
    }

    private var passageText: some View {
        AudioPassageText(text: playback.passage?.text ?? "Timed passages appear during playback.",
                         size: passageFontSize, typeface: passageTypeface, lineSpacing: passageLineSpacing)
    }

    private var passageAppearanceForm: some View {
        AudioPassageAppearanceForm(size: $passageFontSize, typeface: $passageTypeface, lineSpacing: $passageLineSpacing)
    }

    private var audioOnlyPlayer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                audioOnlyHeader
                bookProgress
                VStack(spacing: 4) {
                    playbackButtons(playHeight: 78, skipHeight: 68)
                    listeningOptions
                }
                chapterScrubber
                listeningLinks
            }
            .padding(14)
            .frame(maxWidth: 580, alignment: .leading)
            .frame(maxWidth: .infinity)
            .foregroundStyle(FolioColors.ink)
        }
    }

    private var audioOnlyHeader: some View {
        HStack(spacing: 17) {
            LibraryCover(book: book, fillsFrame: true).frame(width: 104, height: 140)
            VStack(alignment: .leading, spacing: 7) {
                if let author = book.manifest.author, !author.isEmpty {
                    Text(author).font(.headline).lineLimit(2)
                }
                Text("Chapter \(playback.chapterNumber)").font(.subheadline.weight(.semibold))
                    .foregroundStyle(FolioColors.accent)
                if book.manifest.preview == true || book.manifest.incomplete == true {
                    Text(book.manifest.preview == true ? "Preview recording" : "Partial recording")
                        .font(.caption).foregroundStyle(FolioColors.muted)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var bookProgress: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(book.manifest.incomplete == true ? "Available audio" : "Book").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(FolioTime.label((playback.bookDuration - playback.bookPosition) / Double(playback.speed))) left at \(speedLabel(playback.speed))")
                    .font(.caption.monospacedDigit()).foregroundStyle(FolioColors.muted)
            }
            ProgressView(value: playback.bookPosition, total: max(1, playback.bookDuration))
                .accessibilityLabel("Audiobook progress")
            Text("\(FolioTime.label(playback.bookPosition)) / \(FolioTime.label(playback.bookDuration))")
                .font(.headline.monospacedDigit())
        }
    }

    private func playbackButtons(playHeight: CGFloat, skipHeight: CGFloat) -> some View {
        HStack(spacing: 6) {
            skipButton(-60, height: skipHeight)
            skipButton(-data.record.skipBack, height: skipHeight)
            Button(action: togglePlayback) {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(FolioColors.onAccent)
                    .frame(maxWidth: .infinity, minHeight: playHeight)
                    .background(FolioColors.accent, in: RoundedRectangle(cornerRadius: 28))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playback.playing ? "Pause" : "Play")
            skipButton(data.record.skipForward, height: skipHeight)
            skipButton(60, height: skipHeight)
        }
    }

    private var listeningOptions: some View {
        HStack(spacing: 18) {
            speedMenu
            Button("Stop", systemImage: "stop") { playback.suspendForReadingMode(); playback.clearSleep() }
            Button("Sleep timer", systemImage: "moon") { panel = .sleep }
                .labelStyle(.iconOnly)
            AirPlayPicker().frame(width: 44, height: 44)
        }
        .font(.subheadline)
    }

    private func skipButton(_ seconds: Double, height: CGFloat) -> some View {
        let label = (seconds < 0 ? "−" : "+") + (abs(seconds) == 60 ? "1m" : "\(Int(abs(seconds)))s")
        return Button { playback.skip(by: seconds) } label: {
            VStack(spacing: 2) {
                Image(systemName: seconds < 0 ? "gobackward" : "goforward").font(.title3)
                Text(label).font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(FolioColors.accentInk)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(FolioColors.accentFill, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(seconds < 0 ? "Back" : "Forward") \(Int(abs(seconds))) seconds")
    }

    private var playerControls: some View {
        FolioPanel(title: "Player controls") {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    chapterScrubber
                    Divider()
                    listeningOptions
                    listeningLinks
                    NavigationLink {
                        passageAppearanceForm
                            .navigationTitle("Passage appearance")
                            .navigationBarTitleDisplayMode(.inline)
                    } label: {
                        Label("Passage appearance", systemImage: "textformat.size")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
                .padding(16)
                .frame(maxWidth: 580, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(FolioColors.surface.ignoresSafeArea())
        }
        .onDisappear { chapterDraft = nil }
    }

    private var chapterScrubber: some View {
        let bounds = playback.chapterBounds
        let position = min(bounds.upperBound, max(bounds.lowerBound, chapterDraft ?? playback.position))
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(playback.marker?.title ?? playback.chapter.title).font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer()
                Button(data.record.protectedChapterSeeking ? "Unlock chapter seeking" : "Lock chapter seeking",
                       systemImage: data.record.protectedChapterSeeking ? "lock.fill" : "lock.open") {
                    chapterDraft = nil
                    data.set(\.protectedChapterSeeking, to: !data.record.protectedChapterSeeking, immediate: true)
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
            }
            Text("\(FolioTime.label(position - bounds.lowerBound)) / \(FolioTime.label(bounds.upperBound - bounds.lowerBound))")
                .font(.caption.monospacedDigit()).foregroundStyle(FolioColors.muted)
            Slider(value: Binding(get: { position }, set: { chapterDraft = $0 }), in: bounds)
                .accessibilityLabel("Chapter position")
                .disabled(data.record.protectedChapterSeeking)
            if let chapterDraft {
                HStack {
                    Spacer()
                    Button("Cancel") { self.chapterDraft = nil }
                    Button("Apply") { playback.seek(to: chapterDraft); self.chapterDraft = nil }
                }
                .font(.subheadline)
            }
        }
    }

    private var listeningLinks: some View {
        HStack(spacing: 16) {
            Button("Chapters", systemImage: "list.bullet") { panel = .chapters }
            Button("Bookmarks", systemImage: "bookmark") { panel = .marks }
            Button("Notes", systemImage: "note.text") { panel = .notebook }
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1).minimumScaleFactor(0.75)
    }

    private var toolsMenu: some View {
        Menu {
            if book.hasAudio, book.hasEPUB {
                Button(readingMode ? "Show player" : "Read book", systemImage: readingMode ? "headphones" : "book") {
                    showReading(!readingMode)
                }
                Toggle("Follow recorded narration", isOn: $following)
            }
            if let reader, readingMode {
                Button("Contents", systemImage: "list.bullet") { panel = .contents }
                Button("Find in book", systemImage: "magnifyingglass") { panel = .search }
                Button("Appearance", systemImage: "textformat.size") { panel = .style }
                Button("Bookmark page", systemImage: "bookmark") {
                    if let location = reader.currentLocator() { reader.addAnnotation(.bookmark, at: location) }
                }
                Button("Highlight selection", systemImage: "highlighter") {
                    if let location = reader.navigator.currentSelection?.locator { reader.addAnnotation(.highlight, at: location) }
                }
                Button("Add reading note", systemImage: "note.text") {
                    noteLocation = reader.currentLocator(preferSelection: true)
                    draftNote = ""
                    enteringNote = noteLocation != nil
                }
                if let selection = reader.navigator.currentSelection?.locator.text.highlight, !selection.isEmpty {
                    Button("Look up selection", systemImage: "text.magnifyingglass") {
                        dictionaryTerm = selection
                        panel = .dictionary
                    }
                    Button("Translate selection to English", systemImage: "character.book.closed") {
                        var url = URLComponents(string: "https://translate.google.com/")!
                        url.queryItems = [URLQueryItem(name: "sl", value: "auto"), URLQueryItem(name: "tl", value: "en"),
                                          URLQueryItem(name: "text", value: String(selection.prefix(2_000)))]
                        if let destination = url.url { openURL(destination) }
                    }
                }
                Button("Read aloud", systemImage: "speaker.wave.2") { panel = .speech }
                Button("Guided reading", systemImage: "text.line.first.and.arrowtriangle.forward") { panel = .guide }
            }
            if book.hasAudio {
                if book.hasEPUB && !readingMode {
                    Button("Player controls", systemImage: "slider.horizontal.3") { panel = .playerControls }
                }
                Button("Sleep timer", systemImage: "moon") { panel = .sleep }
                Button("Listening history", systemImage: "clock") { panel = .history }
                Button("Playback settings", systemImage: "slider.horizontal.3") { panel = .settings }
                Button("Bookmark playback", systemImage: "bookmark") { addAudioAnnotation(.bookmark) }
                if playback.passage != nil {
                    Button("Save current passage", systemImage: "quote.opening") { addAudioAnnotation(.quote) }
                }
            }
            Button("Bookmarks and highlights", systemImage: "bookmark.square") { panel = .marks }
            Button("Notebook", systemImage: "note.text") { panel = .notebook }
        } label: {
            Label("Book options", systemImage: "ellipsis.circle")
        }
    }

    @ViewBuilder private func panelView(_ selection: Panel) -> some View {
        switch selection {
        case .chapters: AudioChaptersPanel(playback: playback, data: data)
        case .playerControls: playerControls
        case .passageAppearance: FolioPanel(title: "Passage appearance") { passageAppearanceForm }
        case .contents: if let reader { ReaderContentsPanel(reader: reader) }
        case .search: if let reader { ReaderSearchPanel(reader: reader) }
        case .style: ReadingStylePanel(data: data)
        case .marks: BookAnnotationsPanel(data: data, open: openAnnotation)
        case .notebook: NotebookPanel(book: book, data: data, timestamp: book.hasAudio ? audioTimestamp : nil)
        case .settings: AudioSettingsPanel(data: data)
        case .sleep: AudioSleepPanel(playback: playback)
        case .history: ListeningHistoryPanel(data: data) { playback.selectTrack($0.track, at: $0.seconds) }
        case .speech: if let modes = activity.modes { SpeechPanel(modes: modes) }
        case .guide: if let modes = activity.modes { GuidePanel(modes: modes, data: data) }
        case .statistics: if let reader { ReadingStatsPanel(reader: reader) }
        case .dictionary: FolioPanel(title: "Dictionary") { BookDictionary(term: dictionaryTerm) }
        }
    }

    private var audioTimestamp: String {
        "[C\(playback.chapterNumber) \(FolioTime.label(playback.position))]"
    }

    private func addAudioAnnotation(_ kind: BookAnnotation.Kind) {
        let annotation = BookAnnotation(kind: kind, track: playback.track, position: playback.position,
                                        quote: kind == .quote ? playback.passage?.text ?? "" : "")
        data.change(immediate: true) { $0.annotations.append(annotation) }
    }

    private func openAnnotation(_ annotation: BookAnnotation) {
        if let track = annotation.track, let position = annotation.position, book.hasAudio {
            playback.selectTrack(track, at: position)
        } else if let json = annotation.locator, let location = try? Locator(jsonString: json), let reader {
            readingMode = true
            playback.pause()
            Task { await reader.move(to: location) }
        }
    }

    private func refreshAwake() {
        awakeTask?.cancel()
        let minutes = data.record.style.awakeMinutes
        let guiding = activity.modes?.mode == .guided && activity.modes?.running == true
        UIApplication.shared.isIdleTimerDisabled = readingMode && scenePhase == .active && (minutes != 0 || guiding)
        if readingMode && scenePhase == .active && minutes > 0 && !guiding {
            awakeTask = Task {
                try? await Task.sleep(for: .seconds(minutes * 60))
                if !Task.isCancelled { UIApplication.shared.isIdleTimerDisabled = false }
            }
        }
    }

    private func showReading(_ value: Bool) {
        readingMode = value
        controlsVisible = true
        if value { updateFollow() }
        refreshAwake()
    }

    private func togglePlayback() {
        if playback.playing { playback.pause() }
        else { playback.play() }
    }

    private var transport: some View {
        VStack(spacing: 8) {
            if book.hasEPUB {
                ScrollView {
                    Text(playback.passage?.text ?? "")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 42)
                .accessibilityLabel("Current passage: \(playback.passage?.text ?? "")")
            }
            Slider(value: Binding(
                get: { scrubbing ? scrubPosition : playback.position },
                set: { scrubPosition = $0 }
            ), in: 0...playback.chapter.duration, onEditingChanged: { editing in
                if editing {
                    scrubPosition = playback.position
                } else {
                    playback.seek(to: scrubPosition)
                }
                scrubbing = editing
            })
            .accessibilityLabel("Playback position")
            .accessibilityValue(FolioTime.label(scrubbing ? scrubPosition : playback.position))
            .disabled(data.record.protectedChapterSeeking)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: playback.skip(by: data.record.skipForward)
                case .decrement: playback.skip(by: -data.record.skipBack)
                @unknown default: break
                }
            }
            HStack {
                Text(FolioTime.label(scrubbing ? scrubPosition : playback.position))
                Spacer()
                Text(playback.marker?.title ?? playback.chapter.title).lineLimit(1)
                Spacer()
                Text(FolioTime.label(playback.chapter.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button {
                    panel = .chapters
                } label: {
                    Image(systemName: "list.bullet").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Audio tracks")
                Spacer(minLength: 0)
                transportButton("gobackward", label: "Back \(Int(data.record.skipBack)) seconds") { playback.skip(by: -data.record.skipBack) }
                Button(action: togglePlayback) {
                    Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 48, height: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel(playback.playing ? "Pause" : "Play")
                transportButton("goforward", label: "Forward \(Int(data.record.skipForward)) seconds") { playback.skip(by: data.record.skipForward) }
                Spacer(minLength: 0)
                speedMenu
                AirPlayPicker().frame(width: 32, height: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(FolioColors.surface)
    }

    private var speedMenu: some View {
        Menu {
            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2, 2.5, 3], id: \.self) { value in
                Button(speedLabel(value)) { playback.setSpeed(value) }
            }
        } label: {
            Text(speedLabel(playback.speed)).font(.subheadline.monospacedDigit())
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Playback speed")
        .accessibilityValue(speedLabel(playback.speed))
    }

    private func transportButton(_ image: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }

    private func updateFollow() {
        guard scenePhase == .active, readingMode, activity.modes?.isActive != true else { return }
        reader?.follow(following ? playback.passage : nil)
    }

    private func speedLabel(_ value: Float) -> String { value.formatted() + "×" }

}

private struct BookDictionary: UIViewControllerRepresentable {
    let term: String
    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }
    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}

@MainActor
private final class ReadingActivity: ObservableObject {
    @Published var modes: ReadingModes? {
        didSet {
            forwarding = modes?.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            failures = modes?.$error.compactMap { $0 }.sink { [weak self] value in
                self?.error = value
            }
        }
    }
    @Published var error: String?
    private var forwarding: AnyCancellable?
    private var failures: AnyCancellable?
}

enum FolioTime {
    static func label(_ interval: Double) -> String {
        guard interval.isFinite else { return "0:00" }
        let seconds = Int(max(0, interval.rounded(.down)))
        let hours = seconds / 3_600
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct AirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView { AVRoutePickerView() }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

extension View {
    func errorAlert(_ message: Binding<String?>) -> some View {
        alert("Folio", isPresented: Binding(get: { message.wrappedValue != nil },
                                            set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK") { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
