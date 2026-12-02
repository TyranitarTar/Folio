import AVFoundation
import CryptoKit
import Foundation
import ReadiumNavigator
import ReadiumShared
import SherpaOnnx

struct NeuralSelection: Codable, Equatable, Sendable {
    let packID: String
    let speaker: String
    let language: String
}

struct NeuralCheckpoint: Codable, Sendable {
    let fingerprint: String
    let seconds: Double
}

final class FolioNeuralEngine: TTSEngine {
    let availableVoices: [TTSVoice]
    private let worker: VoiceSynthesisWorker
    private let playback: NeuralClipPlayback
    private let pack: FolioVoicePack
    private let voice: FolioVoicePack.Voice
    private let speed: Float

    @MainActor
    init(pack: FolioVoicePack, voice: FolioVoicePack.Voice, root: URL, speed: Float, threads: Int, data: BookData) {
        self.pack = pack
        self.voice = voice
        self.speed = speed
        worker = VoiceSynthesisWorker(pack: pack, root: root, threads: threads)
        playback = NeuralClipPlayback(data: data)
        availableVoices = pack.voices.map {
            TTSVoice(identifier: $0.key, language: Language(code: .bcp47($0.language)),
                     name: $0.label, gender: .unspecified, quality: nil)
        }
    }

    func speak(_ utterance: TTSUtterance, onSpeakRange: @escaping (Range<String.Index>) -> Void) async -> Result<Void, TTSError> {
        let flag = SpeechCancellation()
        return await withTaskCancellationHandler {
            do {
                if utterance.delay > 0 { try await Task.sleep(for: .seconds(utterance.delay)) }
                let clip = try await worker.voice(utterance.text, speaker: voice, speed: speed, flag: flag)
                try Task.checkCancellation()
                let rate: Float = pack.backend == "kokoro" ? 1 : speed
                try await playback.play(clip, rate: rate)
                return .success(())
            } catch is CancellationError {
                return .success(())
            } catch {
                return .failure(.other(error))
            }
        } onCancel: {
            flag.stop()
        }
    }

    static func benchmark(pack: FolioVoicePack, voice: FolioVoicePack.Voice, root: URL, threads: Int)
        async throws -> (elapsed: Double, audio: Double) {
        let worker = VoiceSynthesisWorker(pack: pack, root: root, threads: threads)
        let text = voice.language == "da" ? "En stille morgen åbner vi bogen og læser videre." :
            "On a quiet morning, we open the book and read a little further."
        let flag = SpeechCancellation()
        let started = Date()
        let clip = try await withTaskCancellationHandler {
            try await worker.voice(text, speaker: voice, speed: 1, flag: flag)
        } onCancel: { flag.stop() }
        return (Date().timeIntervalSince(started), clip.duration)
    }
}

private final class SpeechCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var cancelled: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
}

private struct NeuralClip: Sendable {
    let wav: Data
    let fingerprint: String
    let duration: Double
}

private actor VoiceSynthesisWorker {
    private enum Model {
        case sherpa(SherpaOnnxOfflineTtsWrapper)
        case pico(PicoVoiceModel)
    }

    private let pack: FolioVoicePack
    private let root: URL
    private let threads: Int
    private var model: Model?
    private var cached: (key: String, clip: NeuralClip)?

    init(pack: FolioVoicePack, root: URL, threads: Int) {
        self.pack = pack
        self.root = root
        self.threads = min(8, max(1, threads))
    }

    func voice(_ text: String, speaker: FolioVoicePack.Voice, speed: Float, flag: SpeechCancellation) throws -> NeuralClip {
        let generatedRate = pack.backend == "kokoro" ? speed : 1
        let key = "\(speaker.key)\u{0}\(generatedRate)\u{0}\(text)"
        if let cached, cached.key == key { return cached.clip }
        guard !flag.cancelled else { throw CancellationError() }
        guard text.utf16.count <= 8_000, let voiceID = Int(speaker.id), voiceID >= 0 else {
            throw FolioImportError.invalid("This passage or voice selection is invalid.")
        }
        if model == nil { model = try makeModel() }
        guard let model else { throw FolioImportError.invalid("The voice model could not be loaded.") }
        let pieces = Self.split(text)
        let context = Unmanaged.passUnretained(flag).toOpaque()
        var samples: [Float] = []
        var rate = 24_000
        for piece in pieces {
            guard !flag.cancelled else { throw CancellationError() }
            switch model {
            case .pico(let model):
                samples += try model.synthesize(piece, speaker: voiceID, cancellation: flag)
            case .sherpa(let model):
                var language = speaker.language
                if pack.backend == "kokoro" { language = voiceID == 21 ? "en-gb" : "en-us" }
                let config = SherpaOnnxGenerationConfigSwift(
                    speed: generatedRate, sid: voiceID, numSteps: pack.backend == "supertonic" ? 8 : 1,
                    extra: ["lang": language, "seed": "42"]
                )
                let audio = model.generateWithConfig(text: piece, config: config, callback: { _, _, _, raw in
                    guard let raw else { return 0 }
                    return Unmanaged<SpeechCancellation>.fromOpaque(raw).takeUnretainedValue().cancelled ? 0 : 1
                }, arg: context)
                guard let _ = audio.audio else { throw FolioImportError.invalid("The voice model did not generate audio.") }
                rate = Int(audio.sampleRate)
                samples += audio.samples
            }
            guard (8_000...48_000).contains(rate), samples.count <= rate * 120 else {
                throw FolioImportError.invalid("This utterance produced an unsupported audio stream.")
            }
        }
        guard !flag.cancelled else { throw CancellationError() }
        guard samples.count >= rate / 20, samples.allSatisfy(\.isFinite),
              samples.contains(where: { abs($0) > 0.0005 }) else {
            throw FolioImportError.invalid("The voice model returned silent or invalid audio.")
        }
        let wav = Self.wave(samples, rate: rate)
        let digest = SHA256.hash(data: wav).map { String(format: "%02x", $0) }.joined()
        let clip = NeuralClip(wav: wav, fingerprint: digest, duration: Double(samples.count) / Double(rate))
        cached = (key, clip)
        return clip
    }

    private func makeModel() throws -> Model {
        func path(_ file: String) -> String { root.appendingPathComponent(file).path }
        if pack.backend == "pico" || pack.backend == "plapre3" {
            return .pico(try PicoVoiceModel(directory: root, larger: pack.backend == "plapre3", threads: threads))
        }
        let config: SherpaOnnxOfflineTtsWrapper
        if pack.backend == "kokoro" {
            let model = sherpaOnnxOfflineTtsKokoroModelConfig(
                model: path("model.onnx"), voices: path("voices.bin"), tokens: path("tokens.txt"),
                dataDir: path("espeak-ng-data"), lang: "en"
            )
            var options = sherpaOnnxOfflineTtsConfig(model: sherpaOnnxOfflineTtsModelConfig(
                kokoro: model, numThreads: min(threads, 4), debug: 0, provider: "cpu"
            ), maxNumSentences: 1)
            config = SherpaOnnxOfflineTtsWrapper(config: &options)
        } else if pack.backend == "supertonic" {
            let model = sherpaOnnxOfflineTtsSupertonicModelConfig(
                durationPredictor: path("duration_predictor.int8.onnx"), textEncoder: path("text_encoder.int8.onnx"),
                vectorEstimator: path("vector_estimator.int8.onnx"), vocoder: path("vocoder.int8.onnx"),
                ttsJson: path("tts.json"), unicodeIndexer: path("unicode_indexer.bin"), voiceStyle: path("voice.bin")
            )
            var options = sherpaOnnxOfflineTtsConfig(model: sherpaOnnxOfflineTtsModelConfig(
                numThreads: min(threads, 4), debug: 0, provider: "cpu", supertonic: model
            ), maxNumSentences: 1)
            config = SherpaOnnxOfflineTtsWrapper(config: &options)
        } else {
            throw FolioImportError.invalid("This voice model is unsupported.")
        }
        guard config.tts != nil, (8_000...48_000).contains(config.sampleRate) else {
            throw FolioImportError.invalid("The installed voice model could not be prepared.")
        }
        return .sherpa(config)
    }

    private static func split(_ text: String) -> [String] {
        var result: [String] = []
        var pending = ""
        for word in text.split(whereSeparator: \.isWhitespace) {
            if pending.count + word.count + 1 <= 260 {
                if !pending.isEmpty { pending += " " }
                pending += word
            } else {
                if !pending.isEmpty { result.append(pending) }
                var part = word
                while part.count > 260 {
                    result.append(String(part.prefix(260)))
                    part = part.dropFirst(260)
                }
                pending = String(part)
            }
        }
        if !pending.isEmpty { result.append(pending) }
        return result
    }

    private static func wave(_ samples: [Float], rate: Int) -> Data {
        var data = Data()
        let payload = samples.count * MemoryLayout<Int16>.size
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func number<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        text("RIFF")
        number(UInt32(36 + payload))
        text("WAVEfmt ")
        number(UInt32(16))
        number(UInt16(1))
        number(UInt16(1))
        number(UInt32(rate))
        number(UInt32(rate * 2))
        number(UInt16(2))
        number(UInt16(16))
        text("data")
        number(UInt32(payload))
        let pcm = samples.map { Int16(max(-1, min(1, $0)) * Float(Int16.max)).littleEndian }
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

private final class PicoVoiceModel {
    private struct Style: Decodable { let id: Int; let prefix: [Float]; let embedding: [Float] }

    private let engine: UnsafeMutableRawPointer
    private let tokenizer: PicoTokenizer
    private let styles: [Style]

    init(directory: URL, larger: Bool, threads: Int) throws {
        tokenizer = try PicoTokenizer(Data(contentsOf: directory.appendingPathComponent("tokenizer.json")))
        guard !larger || tokenizer.audioEnd == 21223 else {
            throw FolioImportError.invalid("The Plapre 3 tokenizer does not match these weights.")
        }
        styles = try JSONDecoder().decode([Style].self, from: Data(contentsOf: directory.appendingPathComponent("voices.json")))
        guard styles.count == 5, styles.enumerated().allSatisfy({ entry in
            entry.element.id == entry.offset && entry.element.prefix.count == (larger ? 960 : 576) &&
                entry.element.embedding.count == 128 && entry.element.prefix.allSatisfy(\.isFinite) &&
                entry.element.embedding.allSatisfy(\.isFinite)
        }) else { throw FolioImportError.invalid("The Danish voice styles are invalid.") }
        let capacity = 512
        var message = [CChar](repeating: 0, count: capacity)
        guard let engine = folio_pico_open(directory.path, Int32(threads), larger, &message, capacity) else {
            throw FolioImportError.invalid(String(cString: message))
        }
        self.engine = engine
    }

    deinit { folio_pico_close(engine) }

    func synthesize(_ text: String, speaker: Int, cancellation: SpeechCancellation) throws -> [Float] {
        guard styles.indices.contains(speaker) else { throw FolioImportError.invalid("Choose an installed Danish voice.") }
        let voice = styles[speaker]
        let prompt = try tokenizer.prompt(PicoTokenizer.normalize(text))
        let capacity = 512
        var message = [CChar](repeating: 0, count: capacity)
        var count = 0
        let context = Unmanaged.passUnretained(cancellation).toOpaque()
        let result = folio_pico_generate(engine, prompt, prompt.count, voice.prefix, voice.prefix.count,
                                         voice.embedding, voice.embedding.count, { raw in
            guard let raw else { return true }
            return Unmanaged<SpeechCancellation>.fromOpaque(raw).takeUnretainedValue().cancelled
        }, context, &count, &message, capacity)
        guard let result else {
            if cancellation.cancelled { throw CancellationError() }
            throw FolioImportError.invalid(String(cString: message))
        }
        defer { folio_pico_free(result) }
        return PicoPadding.trim(Array(UnsafeBufferPointer(start: result, count: count)), rate: 24_000)
    }
}

@MainActor
private final class NeuralClipPlayback: NSObject, AVAudioPlayerDelegate {
    private weak var data: BookData?
    private var player: AVAudioPlayer?
    private var continuation: CheckedContinuation<Void, Error>?
    private var clock: Task<Void, Never>?
    private var activeID: UUID?
    private var fingerprint: String?

    init(data: BookData) { self.data = data }

    func play(_ clip: NeuralClip, rate: Float) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                do {
                    try Task.checkCancellation()
                    if let activeID { finish(activeID, success: false) }
                    let player = try AVAudioPlayer(data: clip.wav)
                    player.delegate = self
                    player.enableRate = true
                    player.rate = max(0.5, min(3, rate))
                    if let previous = data?.record.neuralCheckpoint, previous.fingerprint == clip.fingerprint,
                       previous.seconds.isFinite, previous.seconds >= 0, previous.seconds < player.duration {
                        player.currentTime = previous.seconds
                    }
                    self.player = player
                    self.continuation = continuation
                    fingerprint = clip.fingerprint
                    activeID = id
                    if !player.play() {
                        finish(id, success: false, error: FolioImportError.invalid("Unable to play synthesized speech."))
                        return
                    }
                    clock = Task { [weak self] in
                        while !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(750))
                            guard !Task.isCancelled, self?.activeID == id else { break }
                            self?.checkpoint()
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(id, success: false) }
        }
    }

    private func checkpoint() {
        if let fingerprint, let player {
            data?.set(\.neuralCheckpoint, to: NeuralCheckpoint(fingerprint: fingerprint, seconds: player.currentTime))
        }
    }

    private func finish(_ id: UUID, success: Bool, error: Error? = nil) {
        guard activeID == id else { return }
        if success { data?.set(\.neuralCheckpoint, to: nil) }
        else { checkpoint() }
        clock?.cancel()
        clock = nil
        player?.stop()
        player = nil
        fingerprint = nil
        activeID = nil
        let previous = continuation
        continuation = nil
        if success { previous?.resume() }
        else { previous?.resume(throwing: error ?? CancellationError()) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            if self.player === player, let id = self.activeID { self.finish(id, success: flag) }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            if self.player === player, let id = self.activeID {
                self.finish(id, success: false, error: error ?? FolioImportError.invalid("Generated audio could not be decoded."))
            }
        }
    }
}
