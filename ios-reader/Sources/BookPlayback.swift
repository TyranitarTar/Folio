import AVFoundation
import MediaPlayer
import SwiftUI

@MainActor
final class BookPlayback: ObservableObject {
    let book: LibraryBook
    @Published private(set) var track = 0
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var seeking = false
    @Published private(set) var speed: Float = 1
    @Published private(set) var passage: FolioBook.Cue?
    @Published var error: String?

    var chapter: FolioBook.Chapter { book.manifest.chapters[track] }
    let player = AVPlayer()

    private struct Cursor: Codable {
        let track: Int
        let seconds: Double
        let speed: Float
    }

    private var cursorURL: URL { book.directory.appendingPathComponent("cursor.json") }
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var itemObserver: NSKeyValueObservation?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private var generation = 0
    private var lastSave = Date.distantPast

    init(book: LibraryBook) {
        self.book = book
        player.allowsExternalPlayback = true
    }

    func open() {
        guard timeObserver == nil else { return }
        let cursor = (try? Data(contentsOf: cursorURL)).flatMap { try? JSONDecoder().decode(Cursor.self, from: $0) }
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
        generation += 1
        pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        for observer in [endObserver, interruptionObserver, routeObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        endObserver = nil
        interruptionObserver = nil
        routeObserver = nil
        itemObserver = nil
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets.removeAll()
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func play() {
        guard player.currentItem != nil else { return }
        if position >= chapter.duration, !seeking {
            requestSeek(to: 0, resume: false)
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
            try session.setActive(true)
            playing = true
            if !seeking { player.playImmediately(atRate: speed) }
            updateNowPlaying()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func pause() {
        player.pause()
        playing = false
        tick()
        checkpoint()
        updateNowPlaying()
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func seek(to seconds: Double) {
        requestSeek(to: seconds, resume: playing)
    }

    func selectTrack(_ index: Int) {
        guard book.manifest.chapters.indices.contains(index), index != track else { return }
        load(track: index, at: 0, autoplay: playing)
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
            let data = try JSONEncoder().encode(Cursor(track: track, seconds: position, speed: speed))
            try data.write(to: cursorURL, options: .atomic)
        } catch {
            self.error = "Unable to save listening position. \(error.localizedDescription)"
        }
    }

    private func load(track index: Int, at seconds: Double, autoplay: Bool) {
        player.pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        track = index
        let item = AVPlayerItem(url: book.audio(at: index))
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self, weak item] _ in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, self.playing, !self.seeking else { return }
                if self.book.manifest.chapters.indices.contains(self.track + 1) {
                    self.load(track: self.track + 1, at: 0, autoplay: true)
                } else {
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
        if playing, Date().timeIntervalSince(lastSave) >= 2 { checkpoint() }
    }

    private func updatePassage() {
        let current = chapter.passage(at: position)
        if passage != current { passage = current }
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: chapter.title,
            MPMediaItemPropertyAlbumTitle: book.manifest.title,
            MPMediaItemPropertyArtist: book.manifest.author ?? "",
            MPMediaItemPropertyPlaybackDuration: chapter.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing && !seeking ? speed : 0
        ]
    }

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [10]
        center.skipForwardCommand.preferredIntervals = [30]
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
        add(center.skipBackwardCommand) { $0.skip(by: -10) }
        add(center.skipForwardCommand) { $0.skip(by: 30) }
        let change = center.changePlaybackPositionCommand
        let target = change.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }
        remoteTargets.append((change, target))
    }
}
