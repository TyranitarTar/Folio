import AVFoundation
import MediaPlayer
import SwiftUI

struct AudioCursor: Codable {
    let track: Int
    let seconds: Double
    let speed: Float
    var updatedAt: Date? = nil

    static func url(in directory: URL) -> URL { directory.appendingPathComponent("cursor.json") }
}

@MainActor
final class BookPlayback: ObservableObject {
    let book: LibraryBook
    @Published private(set) var track = 0
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var seeking = false
    @Published private(set) var speed: Float = 1
    @Published private(set) var passage: FolioBook.Cue?
    @Published private(set) var markers: [FolioBook.ChapterMarker] = []
    @Published private(set) var sleepDeadline: Date?
    @Published private(set) var sleepBoundary: Double?
    @Published var error: String?

    var chapter: FolioBook.Chapter { book.manifest.chapters[track] }
    var marker: FolioBook.ChapterMarker? { markers.last { $0.start <= position } }
    var chapterBounds: ClosedRange<Double> {
        let start = marker?.start ?? 0
        return start...(markers.first { $0.start > start }?.start ?? chapter.duration)
    }
    var chapterNumber: Int {
        let before = book.manifest.chapters.prefix(track).reduce(0) { $0 + max(1, $1.markers?.count ?? 1) }
        let current = markers.lastIndex { $0.start <= position }.map { $0 + 1 } ?? 1
        return before + current
    }
    var bookDuration: Double { book.manifest.chapters.reduce(0) { $0 + $1.duration } }
    var bookPosition: Double { book.manifest.chapters.prefix(track).reduce(position) { $0 + $1.duration } }
    let player = AVPlayer()
    var beforePlay: (() -> Void)?
    private let data: BookData
    private var cursorURL: URL { AudioCursor.url(in: book.directory) }
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var itemObserver: NSKeyValueObservation?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var generation = 0
    private var lastSave = Date.distantPast
    private var activeSession: ListeningSession?
    private var tickTimestamp: Date?
    private var lastPause: Date?
    private var timerTask: Task<Void, Never>?
    private var useSleepFade = false
    private var markersTask: Task<Void, Never>?

    init(book: LibraryBook, data: BookData) {
        self.book = book
        self.data = data
        player.allowsExternalPlayback = true
    }

    func open() {
        guard timeObserver == nil else { return }
        let cursor = (try? Data(contentsOf: cursorURL)).flatMap { try? JSONDecoder().decode(AudioCursor.self, from: $0) }
        lastPause = cursor?.updatedAt
        if let cursor, (0.5...3).contains(cursor.speed) { speed = cursor.speed }
        let startingTrack = cursor.flatMap { book.manifest.chapters.indices.contains($0.track) ? $0.track : nil } ?? 0
        load(track: startingTrack, at: cursor?.seconds ?? 0, autoplay: false)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 1_000), queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] event in
            guard event.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor in self?.pause() }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] event in
            guard event.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in self?.pause() }
        }
        installRemoteCommands()
        updateNowPlaying()
    }

    func close() {
        guard player.currentItem != nil else { return }
        generation += 1
        pause()
        clearSleep()
        markersTask?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        for observer in [endObserver, interruptionObserver, routeObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        endObserver = nil
        interruptionObserver = nil
        routeObserver = nil
        itemObserver = nil
        clearRemoteCommands()
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func play() {
        guard player.currentItem != nil else { return }
        beforePlay?()
        if remoteTargets.isEmpty { installRemoteCommands() }
        if position >= chapter.duration, !seeking {
            requestSeek(to: 0, resume: false)
        } else if let lastPause, data.record.resumeRewind > 0,
                  Date().timeIntervalSince(lastPause) >= data.record.resumeAfter, !seeking {
            requestSeek(to: position - data.record.resumeRewind, resume: false)
        }
        lastPause = nil
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
            try session.setActive(true)
            if activeSession == nil { activeSession = ListeningSession(track: track, seconds: position) }
            playing = true
            if !seeking { player.playImmediately(atRate: speed) }
            updateNowPlaying()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func suspendForReadingMode() {
        pause()
        clearRemoteCommands()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func pause() {
        guard player.currentItem != nil else { return }
        if playing { lastPause = Date() }
        player.pause()
        playing = false
        tick()
        checkpoint()
        activeSession = nil
        tickTimestamp = nil
        updateNowPlaying()
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func seek(to seconds: Double) {
        lastPause = nil
        requestSeek(to: seconds, resume: playing)
    }

    func selectTrack(_ index: Int, at seconds: Double = 0) {
        guard book.manifest.chapters.indices.contains(index) else { return }
        lastPause = nil
        sleepBoundary = nil
        if index == track { seek(to: seconds) }
        else { load(track: index, at: seconds, autoplay: playing) }
    }

    func setSleep(minutes: Int, fade: Bool = false) {
        clearSleep()
        sleepDeadline = Date().addingTimeInterval(Double(minutes) * 60)
        useSleepFade = fade
        startSleepTask()
    }

    func extendSleep(by minutes: Int) {
        guard let deadline = sleepDeadline else { return }
        sleepDeadline = deadline.addingTimeInterval(Double(minutes) * 60)
        player.volume = 1
    }

    func sleepAfterChapter() {
        clearSleep()
        sleepBoundary = markers.first { $0.start > position + 0.1 }?.start ?? chapter.duration
    }

    func sleepAfterPassage() {
        clearSleep()
        guard let cue = chapter.cues.first(where: { Double($0.endMs) / 1_000 > position }) else { return }
        sleepBoundary = Double(cue.endMs) / 1_000
    }

    func clearSleep() {
        timerTask?.cancel()
        timerTask = nil
        sleepDeadline = nil
        sleepBoundary = nil
        useSleepFade = false
        player.volume = 1
    }

    private func startSleepTask() {
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, let deadline = self.sleepDeadline else { break }
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 {
                    self.stopForSleep()
                    break
                }
                if self.useSleepFade && remaining <= 15 { self.player.volume = Float(remaining / 15) }
            }
        }
    }

    private func stopForSleep() {
        pause()
        clearSleep()
    }

    func setSpeed(_ value: Float) {
        speed = value
        if playing, !seeking { player.rate = speed }
        checkpoint()
        updateNowPlaying()
    }

    func checkpoint() {
        guard player.currentItem != nil else { return }
        lastSave = Date()
        do {
            let cursor = AudioCursor(track: track, seconds: position, speed: speed, updatedAt: Date())
            try JSONEncoder().encode(cursor).write(to: cursorURL, options: .atomic)
            if var entry = activeSession {
                entry.updated = Date()
                entry.track = track
                entry.seconds = position
                data.change(immediate: true) {
                    if let index = $0.listeningSessions.firstIndex(where: { $0.id == entry.id }) {
                        $0.listeningSessions[index] = entry
                    } else { $0.listeningSessions.append(entry) }
                }
            }
        } catch {
            self.error = "Unable to save listening position. \(error.localizedDescription)"
        }
    }

    private func load(track index: Int, at seconds: Double, autoplay: Bool) {
        player.pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        track = index
        let item = AVPlayerItem(url: book.audio(at: index))
        markers = chapter.markers ?? []
        markersTask?.cancel()
        if chapter.markers == nil {
            let duration = chapter.durationMs
            let asset = item.asset
            markersTask = Task { [weak self] in
                let found = await FolioLibrary.markers(in: asset, durationMs: duration)
                guard let self, !Task.isCancelled, self.track == index else { return }
                self.markers = found
            }
        }
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, self.playing, !self.seeking else { return }
                if self.sleepBoundary != nil {
                    self.stopForSleep()
                } else if self.book.manifest.chapters.indices.contains(self.track + 1) {
                    self.load(track: self.track + 1, at: 0, autoplay: true)
                } else {
                    if self.book.manifest.preview != true, self.book.manifest.incomplete != true {
                        self.data.set(\.status, to: .finished, immediate: true)
                    }
                    self.pause()
                }
            }
        }
        itemObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.pause()
                self.error = item.error?.localizedDescription ?? "The audio track could not be played."
            }
        }
        requestSeek(to: seconds, resume: autoplay)
    }

    private func requestSeek(to seconds: Double, resume: Bool) {
        guard let item = player.currentItem, seconds.isFinite else { return }
        player.pause()
        item.cancelPendingSeeks()
        generation += 1
        let request = generation
        position = min(max(0, seconds), chapter.duration)
        playing = resume
        seeking = true
        updatePassage()
        checkpoint()
        updateNowPlaying()
        let target = CMTime(seconds: position, preferredTimescale: 1_000)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, request == self.generation else { return }
                self.seeking = false
                if finished, self.playing {
                    self.player.playImmediately(atRate: self.speed)
                } else if !finished {
                    self.playing = false
                }
                self.updateNowPlaying()
            }
        }
    }

    private func tick() {
        guard player.currentItem != nil, !seeking else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        position = min(max(0, seconds), chapter.duration)
        updatePassage()
        let now = Date()
        if playing, player.timeControlStatus == .playing, let previous = tickTimestamp {
            activeSession?.listened += min(1.0, now.timeIntervalSince(previous))
        }
        tickTimestamp = now
        if playing, let boundary = sleepBoundary, position >= boundary {
            stopForSleep()
            return
        }
        if playing, Date().timeIntervalSince(lastSave) >= 2 { checkpoint() }
    }

    func updatePassage() {
        guard player.currentItem != nil else { return }
        let current = chapter.passage(at: position - data.record.passageOffset)
        if passage != current { passage = current }
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: marker?.title ?? chapter.title,
            MPMediaItemPropertyAlbumTitle: book.manifest.title,
            MPMediaItemPropertyArtist: book.manifest.author ?? "",
            MPMediaItemPropertyPlaybackDuration: chapter.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing && !seeking ? speed : 0
        ]
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        updateRemoteIntervals()
        func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (BookPlayback) -> Void) {
            let target = command.addTarget { [weak self] _ in
                Task { @MainActor in
                    if let self { action(self) }
                }
                return .success
            }
            remoteTargets.append((command, target))
        }
        add(center.playCommand) { $0.play() }
        add(center.pauseCommand) { $0.pause() }
        add(center.togglePlayPauseCommand) { player in
            if player.playing { player.pause() } else { player.play() }
        }
        add(center.skipBackwardCommand) { $0.skip(by: -$0.data.record.skipBack) }
        add(center.skipForwardCommand) { $0.skip(by: $0.data.record.skipForward) }
        let change = center.changePlaybackPositionCommand
        let target = change.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }
        remoteTargets.append((change, target))
    }

    private func clearRemoteCommands() {
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets.removeAll()
    }

    func updateRemoteIntervals() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: data.record.skipBack)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: data.record.skipForward)]
    }
}
