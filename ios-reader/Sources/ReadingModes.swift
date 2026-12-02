import AVFoundation
import MediaPlayer
import NaturalLanguage
import ReadiumNavigator
import ReadiumShared
import SwiftUI

@MainActor
final class ReadingModes: ObservableObject, PublicationSpeechSynthesizerDelegate {
    enum Mode { case idle, speech, guided }

    let reader: BookReader
    let data: BookData
    @Published private(set) var mode: Mode = .idle
    @Published private(set) var running = false
    @Published private(set) var passage = ""
    @Published private(set) var practice: String?
    @Published var error: String?

    var isActive: Bool { mode != .idle }
    var voices: [TTSVoice] {
        appleEngine.availableVoices.filter {
            let code = $0.language.code.bcp47.lowercased().split(separator: "-").first
            return code == "en" || code == "da"
        }
        .sorted { ($0.language.code.bcp47, $0.name) < ($1.language.code.bcp47, $1.name) }
    }

    private let beforeStart: () -> Void
    private let utteranceSettings = SpeechUtteranceSettings()
    private lazy var appleEngine = AVTTSEngine(delegate: utteranceSettings)
    private let sample = AVSpeechSynthesizer()
    private var synthesizer: PublicationSpeechSynthesizer?
    private var loadingTask: Task<Void, Never>?
    private var followTask: Task<Void, Never>?
    private var guideTask: Task<Void, Never>?
    private var speechTimer: Task<Void, Never>?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var lastSpeechFollow = Date.distantPast
    private var speechSleepResource: String?
    private var stopAfterSpeechChapter = false
    private var guideIterator: ContentIterator?
    private var guideBlocks: [GuideBlock] = []
    private var guideIndex = 0
    private var guideOffset = 0
    private var guideRead = 0
    private var guideElapsed = 0.0
    private var finishedPractice: UUID?
    private var measuredBlock: (locator: Locator, width: CGFloat, ends: [Int])?

    init(reader: BookReader, beforeStart: @escaping () -> Void) {
        self.reader = reader
        data = reader.data
        self.beforeStart = beforeStart
        useAppleSpeech()
        updateSpeechSettings()
    }

    private func useAppleSpeech() {
        let engine = appleEngine
        synthesizer = PublicationSpeechSynthesizer(publication: reader.publication,
                                                   engineFactory: { engine })
        synthesizer?.delegate = self
    }

    func setVoice(_ id: String?) {
        data.set(\.voice, to: id)
        updateSpeechSettings()
    }

    func setNeuralVoice(_ selection: NeuralSelection?) {
        guard selection != data.record.neuralVoice else { return }
        data.change {
            $0.neuralVoice = selection
            $0.neuralCheckpoint = nil
        }
    }

    private func selectedEngine() async throws -> (pack: FolioVoicePack, voice: FolioVoicePack.Voice, root: URL)? {
        guard let selection = data.record.neuralVoice else { return nil }
        guard let pack = FolioVoiceCatalog.pack(selection.packID),
              let voice = pack.voices.first(where: { $0.id == selection.speaker && $0.language == selection.language }),
              let root = try await FolioVoiceStore.shared.installed(pack) else {
            throw FolioImportError.invalid("Install the selected voice pack before using read aloud.")
        }
        return (pack, voice, root)
    }

    func benchmarkSelectedVoice() async throws -> String {
        guard let engine = try await selectedEngine() else {
            throw FolioImportError.invalid("Choose an installed neural voice for the performance test.")
        }
        let result = try await FolioNeuralEngine.benchmark(pack: engine.pack, voice: engine.voice, root: engine.root,
                                                          threads: data.record.inferenceThreads)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2))
        return "\(result.elapsed.formatted(format)) s to prepare \(result.audio.formatted(format)) s of audio"
    }

    func setSpeechRate(_ value: Float) {
        data.set(\.speechRate, to: value)
        updateSpeechSettings()
    }

    private func updateSpeechSettings() {
        utteranceSettings.setRate(data.record.speechRate)
        let voice = data.record.voice.flatMap { appleEngine.voiceWithIdentifier($0) }
        synthesizer?.config = .init(defaultLanguage: voice?.language, voiceIdentifier: voice?.identifier)
    }

    func voiceSample() {
        if mode == .speech { synthesizer?.pause() }
        if mode == .guided { pauseGuided() }
        beforeStart()
        sample.stopSpeaking(at: .immediate)
        let voice = data.record.voice.flatMap(AVSpeechSynthesisVoice.init(identifier:))
        let danish = voice?.language.hasPrefix("da") == true
        let utterance = AVSpeechUtterance(string: danish ? "En stille morgen åbner vi bogen og læser videre." :
                                         "On a quiet morning, we open the book and read a little further.")
        utterance.voice = voice
        utterance.rate = SpeechUtteranceSettings.rate(for: data.record.speechRate)
        sample.speak(utterance)
    }

    func startSpeech(resume: Bool, selected: Locator? = nil) {
        stop()
        beforeStart()
        if !resume { data.set(\.neuralCheckpoint, to: nil, immediate: true) }
        mode = .speech
        running = true
        passage = "Preparing speech"
        lastSpeechFollow = .distantPast
        installSpeechControls()
        let saved = resume ? data.record.speechPage.flatMap { try? Locator(jsonString: $0) } : nil
        loadingTask = Task { [weak self] in
            guard let self else { return }
            do {
                if let engine = try await selectedEngine() {
                    try Task.checkCancellation()
                    let neural = FolioNeuralEngine(pack: engine.pack, voice: engine.voice, root: engine.root,
                                                   speed: data.record.speechRate, threads: data.record.inferenceThreads,
                                                   data: data)
                    let config = PublicationSpeechSynthesizer.Configuration(
                        defaultLanguage: Language(code: .bcp47(engine.voice.language)), voiceIdentifier: engine.voice.key
                    )
                    synthesizer = PublicationSpeechSynthesizer(publication: reader.publication, config: config,
                                                              engineFactory: { neural })
                    synthesizer?.delegate = self
                } else {
                    useAppleSpeech()
                    updateSpeechSettings()
                }
                guard let synthesizer else { throw FolioImportError.invalid("Read aloud is unavailable for this EPUB.") }
                let locator: Locator?
                if let explicit = selected ?? saved { locator = explicit }
                else { locator = await reader.navigator.firstVisibleElementLocator() }
                guard !Task.isCancelled, self.mode == .speech else { return }
                synthesizer.start(from: locator ?? reader.currentLocator())
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
                stop()
            }
        }
    }

    func speechSleep(minutes: Int) {
        speechTimer?.cancel()
        stopAfterSpeechChapter = false
        speechSleepResource = nil
        guard minutes > 0 else { return }
        speechTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60))
            if !Task.isCancelled, self?.mode == .speech { self?.stop() }
        }
    }

    func speechSleepAtChapterEnd() {
        speechTimer?.cancel()
        stopAfterSpeechChapter = true
        speechSleepResource = reader.currentLocator()?.href.string
    }

    func startGuided(resume: Bool) {
        stop()
        beforeStart()
        mode = .guided
        running = true
        practice = nil
        finishedPractice = nil
        guideRead = 0
        guideElapsed = 0
        let saved = resume ? data.record.guidedPage.flatMap { try? Locator(jsonString: $0) } : nil
        let offset = saved == nil ? 0 : data.record.guidedOffset
        passage = "Preparing guided reading"
        loadingTask = Task { [weak self] in
            guard let self else { return }
            let locator: Locator?
            if let saved { locator = saved }
            else { locator = await reader.navigator.firstVisibleElementLocator() }
            guard !Task.isCancelled, mode == .guided else { return }
            guideIterator = reader.publication.content(from: locator ?? reader.currentLocator())?.iterator()
            guideBlocks.removeAll()
            guideIndex = 0
            guideOffset = offset
            await runGuide()
        }
    }

    func pauseGuided() {
        guard mode == .guided else { return }
        running = false
        guideTask?.cancel()
        data.flush()
    }

    func reflectOnPractice(_ reflection: String) {
        guard let id = finishedPractice else { return }
        data.change(immediate: true) { record in
            if let index = record.practices.firstIndex(where: { $0.id == id }) {
                record.practices[index].reflection = reflection
            }
        }
    }

    func pauseForNavigation() {
        if mode == .guided { pauseGuided() }
        if mode == .speech { synthesizer?.pause() }
    }

    func toggle() {
        switch mode {
        case .idle: break
        case .speech: synthesizer?.pauseOrResume()
        case .guided:
            if running { pauseGuided() }
            else {
                if finishedPractice != nil {
                    guideRead = 0
                    guideElapsed = 0
                    finishedPractice = nil
                    practice = nil
                }
                running = true
                Task { await runGuide() }
            }
        }
    }

    func skip(forward: Bool) {
        switch mode {
        case .idle: break
        case .speech:
            if forward { synthesizer?.next() } else { synthesizer?.previous() }
        case .guided:
            guideTask?.cancel()
            guideTask = Task { [weak self] in
                guard let self else { return }
                do {
                    if data.record.guide.paragraphNavigation {
                        if forward { guideIndex += 1 }
                        else { guideIndex = max(0, guideIndex - 1) }
                        guideOffset = 0
                    } else if let block = try await currentBlock() {
                        let boundaries = block.sentenceBoundaries
                        let destination = forward ? boundaries.first { $0 > self.guideOffset } :
                            boundaries.last { $0 < self.guideOffset }
                        if let destination { guideOffset = destination }
                        else if forward { guideIndex += 1; guideOffset = 0 }
                        else if guideIndex > 0 { guideIndex -= 1; guideOffset = 0 }
                    }
                    try Task.checkCancellation()
                    if running { await runGuide() }
                    else if let block = try await currentBlock() { _ = await showGuide(block) }
                } catch is CancellationError {
                    return
                } catch { self.error = error.localizedDescription }
            }
        }
    }

    func stop() {
        let wasSpeech = mode == .speech
        mode = .idle
        running = false
        loadingTask?.cancel()
        followTask?.cancel()
        guideTask?.cancel()
        speechTimer?.cancel()
        speechSleepResource = nil
        stopAfterSpeechChapter = false
        if wasSpeech {
            synthesizer?.stop()
            clearSpeechControls()
        }
        sample.stopSpeaking(at: .immediate)
        guideIterator = nil
        guideBlocks.removeAll()
        measuredBlock = nil
        reader.navigator.apply(decorations: [], in: "active-reading")
        data.flush()
    }

    private func runGuide() async {
        guideTask = Task { [weak self] in
            guard let self else { return }
            do {
                while !Task.isCancelled && running && mode == .guided {
                    let cycleStarted = ProcessInfo.processInfo.systemUptime
                    guard let block = try await currentBlock() else {
                        if running { stop() }
                        break
                    }
                    let focusedWords = await showGuide(block)
                    try Task.checkCancellation()
                    let settings = data.record.guide
                    let available = block.words.count - guideOffset
                    let step = settings.focus == .window ? 1 : min(focusedWords, available)
                    let words = block.words[guideOffset..<(guideOffset + step)].map { block.text[$0] }
                    let delay = guideDelay(words: words, settings: settings, paragraphEnd: step == available)
                    try await Task.sleep(for: .seconds(delay))
                    guideOffset += step
                    guideRead += step
                    guideElapsed += ProcessInfo.processInfo.systemUptime - cycleStarted
                    if guideOffset >= block.words.count { guideIndex += 1; guideOffset = 0 }
                    if settings.practiceMinutes > 0 && guideElapsed >= Double(settings.practiceMinutes) * 60 {
                        let wpm = Int(Double(guideRead) * 60 / guideElapsed)
                        practice = "\(guideRead) words in \(FolioTime.label(guideElapsed)) · \(wpm) WPM"
                        let result = ReadingPractice(id: UUID(), date: Date(), words: guideRead, seconds: guideElapsed)
                        finishedPractice = result.id
                        data.change(immediate: true) { $0.practices.append(result) }
                        pauseGuided()
                        break
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
                pauseGuided()
            }
        }
    }

    private func guideDelay(words: [Substring], settings: GuideSettings, paragraphEnd: Bool) -> Double {
        let increase = settings.rampPractice && settings.practiceMinutes > 0 ? floor(guideElapsed / 60) * 25 : 0
        let wpm = min(1_200, settings.wordsPerMinute + increase)
        var delay = words.reduce(0.0) { total, word in
            let characters = Double(word.unicodeScalars.count)
            if settings.unit == .charactersPerSecond {
                return total + (characters + 1) / settings.charactersPerSecond
            }
            let weight = settings.longWordWeight ? min(2, max(1, characters / 6)) : 1
            return total + 60 / wpm * weight
        }
        if settings.paragraphPause && paragraphEnd {
            delay += 0.3
        } else if settings.punctuationPause,
                  let last = words.last?.last(where: { !"\"'”’)]".contains($0) }) {
            if ".!?".contains(last) { delay += 0.2 }
            else if ",;:".contains(last) { delay += 0.1 }
        }
        return max(0.02, delay)
    }

    private func currentBlock() async throws -> GuideBlock? {
        if guideIndex < guideBlocks.count { return guideBlocks[guideIndex] }
        while let element = try await guideIterator?.next() {
            try Task.checkCancellation()
            if let text = (element as? TextContentElement)?.text, let block = GuideBlock(text: text, locator: element.locator) {
                guideBlocks.append(block)
                if guideBlocks.count > 100 {
                    guideBlocks.removeFirst()
                    guideIndex -= 1
                }
                return block
            }
            if element is ImageContentElement, running {
                reader.navigator.apply(decorations: [], in: "active-reading")
                passage = "Illustration"
                await reader.navigator.go(to: element.locator, options: .none)
                pauseGuided()
                return nil
            }
        }
        return nil
    }

    private func showGuide(_ block: GuideBlock) async -> Int {
        let settings = data.record.guide
        guideOffset = min(max(0, guideOffset), block.words.count - 1)
        var count = settings.focus == .paragraph ? block.words.count :
            min(block.words.count - guideOffset, max(1, settings.wordsPerFocus))
        if settings.focus == .line {
            let width = reader.navigator.view.bounds.width
            if measuredBlock?.locator != block.locator || measuredBlock?.width != width {
                let ends = await reader.lineEnds(at: block.locator, text: block.text, words: block.words)
                measuredBlock = (block.locator, width, ends)
            }
            if let end = measuredBlock?.ends.first(where: { $0 > guideOffset }) {
                count = end - guideOffset
            }
        }
        let first = settings.focus == .paragraph ? 0 : guideOffset
        let range = block.words[first].lowerBound..<block.words[first + count - 1].upperBound
        let locator = block.locator.copy(text: {
            $0 = Locator.Text(after: String(block.text[range.upperBound...].prefix(80)),
                              before: String(block.text[..<range.lowerBound].suffix(80)),
                              highlight: String(block.text[range]))
        })
        passage = locator.text.highlight ?? ""
        if let page = block.locator.jsonString {
            data.change {
                $0.guidedPage = page
                $0.guidedOffset = guideOffset
            }
        }
        reader.navigator.apply(decorations: [
            Decoration(id: "current", locator: locator, style: .highlight(tint: .systemTeal))
        ], in: "active-reading")
        await reader.navigator.go(to: locator, options: .none)
        return count
    }

    func publicationSpeechSynthesizer(_ synthesizer: PublicationSpeechSynthesizer,
                                      stateDidChange state: PublicationSpeechSynthesizer.State) {
        guard mode == .speech, synthesizer.state == state else { return }
        switch state {
        case .stopped:
            mode = .idle
            running = false
            clearSpeechControls()
            reader.navigator.apply(decorations: [], in: "active-reading")
        case .paused(let utterance):
            running = false
            passage = utterance.text
            data.flush()
        case .playing(let utterance, let word):
            let href = utterance.locator.href.string
            if stopAfterSpeechChapter {
                if let original = speechSleepResource, href != original { stop(); return }
                speechSleepResource = href
            }
            running = true
            passage = utterance.text
            let locator = word ?? utterance.locator
            if let json = locator.jsonString, json != data.record.speechPage {
                data.set(\.speechPage, to: json)
            }
            reader.navigator.apply(decorations: [
                Decoration(id: "current", locator: locator, style: .highlight(tint: .systemOrange))
            ], in: "active-reading")
            if Date().timeIntervalSince(lastSpeechFollow) >= 0.75,
               UIApplication.shared.applicationState == .active {
                lastSpeechFollow = Date()
                followTask?.cancel()
                followTask = Task { [weak self] in
                    if let self, !Task.isCancelled, self.mode == .speech {
                        await self.reader.navigator.go(to: locator, options: .none)
                    }
                }
            }
        }
    }

    func publicationSpeechSynthesizer(_ synthesizer: PublicationSpeechSynthesizer,
                                      utterance: PublicationSpeechSynthesizer.Utterance,
                                      didFailWithError error: PublicationSpeechSynthesizer.Error) {
        self.error = error.localizedDescription
    }

    private func installSpeechControls() {
        let center = MPRemoteCommandCenter.shared()
        let targets: [(MPRemoteCommand, @MainActor (ReadingModes) -> Void)] = [
            (center.playCommand, { $0.synthesizer?.resume() }),
            (center.pauseCommand, { $0.synthesizer?.pause() }),
            (center.togglePlayPauseCommand, { $0.toggle() }),
            (center.skipBackwardCommand, { $0.skip(forward: false) }),
            (center.skipForwardCommand, { $0.skip(forward: true) })
        ]
        for (command, perform) in targets {
            let target = command.addTarget { [weak self] _ in
                Task { @MainActor in
                    if let self, self.mode == .speech { perform(self) }
                }
                return .success
            }
            remoteTargets.append((command, target))
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: reader.publication.metadata.title ?? "Read aloud",
            MPMediaItemPropertyArtist: reader.publication.metadata.authors.map(\.name).joined(separator: ", ")
        ]
    }

    private func clearSpeechControls() {
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

private final class SpeechUtteranceSettings: AVTTSEngineDelegate {
    private let lock = NSLock()
    private var multiplier: Float = 1

    func setRate(_ value: Float) { lock.withLock { multiplier = value } }

    func avTTSEngine(_ engine: AVTTSEngine, didCreateUtterance utterance: AVSpeechUtterance) {
        utterance.rate = Self.rate(for: lock.withLock { multiplier })
    }

    static func rate(for multiplier: Float) -> Float {
        if multiplier <= 1 { return max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * multiplier) }
        let scale = min(1, (multiplier - 1) / 2)
        return AVSpeechUtteranceDefaultSpeechRate + (AVSpeechUtteranceMaximumSpeechRate - AVSpeechUtteranceDefaultSpeechRate) * scale
    }
}

private struct GuideBlock {
    let text: String
    let locator: Locator
    let words: [Range<String.Index>]
    let sentenceBoundaries: [Int]

    init?(text: String, locator: Locator) {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        let words = tokenizer.tokens(for: text.startIndex..<text.endIndex)
        guard !words.isEmpty else { return nil }
        self.text = text
        self.locator = locator
        self.words = words
        let sentences = NLTokenizer(unit: .sentence)
        sentences.string = text
        var index = 0
        sentenceBoundaries = sentences.tokens(for: text.startIndex..<text.endIndex).compactMap { sentence in
            while index < words.count && words[index].lowerBound < sentence.lowerBound { index += 1 }
            return index < words.count ? index : nil
        }
    }
}
