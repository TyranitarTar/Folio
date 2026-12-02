import AVFoundation
import Foundation
import ReadiumZIPFoundation
import SwiftUI

struct FolioVoicePack: Decodable, Identifiable, Sendable {
    struct Sample: Decodable, Sendable {
        let url: URL
        let bytes: UInt64
        let sha256: String
    }

    struct Voice: Decodable, Identifiable, Sendable {
        let id: String
        let label: String
        let language: String
        let sample: Sample?
        var key: String { "\(language)-\(id)" }
    }

    struct File: Decodable, Sendable {
        let name: String
        let bytes: UInt64
        let sha256: String
        let required: Bool?
    }

    let id: String
    let backend: String
    let runtime: String
    let label: String
    let version: String
    let languages: [String]
    let url: URL
    let bytes: UInt64
    let sha256: String
    let expandedBytes: UInt64
    let voices: [Voice]
    let files: [File]
    let license: String
}

enum FolioVoiceCatalog {
    private struct Container: Decodable { let schema: Int; let packs: [FolioVoicePack] }

    static var packs: [FolioVoicePack] {
        guard let url = Bundle.main.url(forResource: "voice-packs", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let container = try? JSONDecoder().decode(Container.self, from: data), container.schema == 1 else { return [] }
        return container.packs
    }

    static func pack(_ identifier: String?) -> FolioVoicePack? {
        packs.first { $0.id == identifier }
    }
}

actor FolioVoiceStore {
    static let shared = FolioVoiceStore()
    private let verifier = FolioLibrary()
    private var installing = Set<String>()

    private func root() throws -> URL {
        let manager = FileManager.default
        let support = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                      appropriateFor: nil, create: true)
        var root = support.appendingPathComponent("VoicePacks", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try root.setResourceValues(options)
        return root
    }

    func installed(_ pack: FolioVoicePack) throws -> URL? {
        guard FolioBook.isRelativePath(pack.version), !pack.version.contains("/") else { return nil }
        let directory = try root().appendingPathComponent(pack.version, isDirectory: true)
        let receipt = directory.appendingPathComponent(".verified")
        guard (try? String(contentsOf: receipt, encoding: .utf8)) == pack.sha256 else { return nil }
        for file in pack.files where file.required != false {
            guard FolioBook.isRelativePath(file.name) else { return nil }
            let values = try? directory.appendingPathComponent(file.name).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true, let size = values?.fileSize, UInt64(size) == file.bytes else { return nil }
        }
        return directory
    }

    func install(_ pack: FolioVoicePack, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard installing.insert(pack.id).inserted else { return }
        defer { installing.remove(pack.id) }
        if try installed(pack) != nil { return }
        guard Self.releaseURL(pack.url), !pack.version.contains("/"), FolioBook.isRelativePath(pack.version),
              pack.bytes <= 2 * 1024 * 1024 * 1024, pack.expandedBytes <= 3 * 1024 * 1024 * 1024,
              pack.files.count <= 5_000 else { throw FolioImportError.invalid("The voice pack metadata is invalid.") }
        let directory = try root()
        let temporary = directory.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let model = temporary.appendingPathComponent("pack", isDirectory: true)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: false)
        let file = temporary.appendingPathComponent("pack.zip")
        try await fetch(pack.url, bytes: pack.bytes, sha256: pack.sha256, at: file) { progress($0 * 0.65) }
        let archive = try await Archive(url: file, accessMode: .read)
        let entries = try await archive.entries()
        guard entries.count <= 8_000 else { throw FolioImportError.invalid("The voice pack contains too many files.") }
        var expected: [String: FolioVoicePack.File] = [:]
        var folders = Set<String>()
        for entry in pack.files {
            guard FolioBook.isRelativePath(entry.name), expected.updateValue(entry, forKey: entry.name) == nil else {
                throw FolioImportError.invalid("The voice pack lists an unsafe or duplicate file.")
            }
            let pieces = entry.name.split(separator: "/")
            for count in 1..<pieces.count { folders.insert(pieces.prefix(count).joined(separator: "/") + "/") }
        }
        var total: UInt64 = 0
        var paths = Set<String>()
        for entry in entries {
            try Task.checkCancellation()
            guard paths.insert(entry.path).inserted else {
                throw FolioImportError.invalid("The voice pack contains a duplicate file.")
            }
            if entry.type == .directory, folders.contains(entry.path), entry.uncompressedSize == 0 { continue }
            guard let match = expected.removeValue(forKey: entry.path), entry.type == .file,
                  entry.uncompressedSize == match.bytes, match.bytes <= pack.expandedBytes - total else {
                throw FolioImportError.invalid("The voice pack contains an unexpected file.")
            }
            let output = model.appendingPathComponent(match.name)
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            if match.bytes == 0 { try Data().write(to: output) }
            else { try await verifier.unpack(entry, from: archive, at: output, limit: match.bytes) }
            guard try await verifier.checksum(of: output) == match.sha256 else {
                throw FolioImportError.invalid("A voice model file does not match its checksum.")
            }
            total += match.bytes
            progress(0.65 + 0.35 * Double(total) / Double(max(1, pack.expandedBytes)))
        }
        guard !expected.values.contains(where: { $0.required != false }) else {
            throw FolioImportError.invalid("The voice pack is missing a required model file.")
        }
        try pack.sha256.write(to: model.appendingPathComponent(".verified"), atomically: true, encoding: .utf8)
        let destination = directory.appendingPathComponent(pack.version, isDirectory: true)
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: model, backupItemName: nil, options: .usingNewMetadataOnly)
        } else {
            try FileManager.default.moveItem(at: model, to: destination)
        }
        progress(1)
    }

    func remove(_ pack: FolioVoicePack) throws {
        if let directory = try installed(pack) { try FileManager.default.removeItem(at: directory) }
    }

    func sample(_ voice: FolioVoicePack.Voice) async throws -> URL {
        guard let sample = voice.sample, Self.releaseURL(sample.url), sample.bytes <= 2_000_000,
              sample.sha256.utf8.count == 64,
              sample.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw FolioImportError.invalid("This voice sample is unavailable.")
        }
        let folder = try root().appendingPathComponent("Samples", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cached = folder.appendingPathComponent(sample.sha256 + ".m4a")
        if FileManager.default.fileExists(atPath: cached.path) {
            if try await verifier.checksum(of: cached) == sample.sha256 { return cached }
            try FileManager.default.removeItem(at: cached)
        }
        try await fetch(sample.url, bytes: sample.bytes, sha256: sample.sha256, at: cached) { _ in }
        return cached
    }

    private func fetch(_ url: URL, bytes: UInt64, sha256: String, at output: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        let observer = VoiceTransfer(maxBytes: bytes, update: progress)
        let session = URLSession(configuration: .ephemeral, delegate: observer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (temporary, response) = try await session.download(from: url, delegate: observer)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize, UInt64(size) == bytes,
              try await verifier.checksum(of: temporary) == sha256 else {
            throw FolioImportError.invalid("The download size or checksum does not match.")
        }
        if !FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.moveItem(at: temporary, to: output)
        }
    }

    private static func releaseURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host() == "github.com" &&
            url.path.hasPrefix("/TyranitarTar/Folio/releases/download/") &&
            url.query == nil && url.fragment == nil && url.user() == nil
    }
}

private final class VoiceTransfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let maxBytes: UInt64
    private let update: @Sendable (Double) -> Void

    init(maxBytes: UInt64, update: @escaping @Sendable (Double) -> Void) {
        self.maxBytes = maxBytes
        self.update = update
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData written: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesWritten >= 0, UInt64(totalBytesWritten) <= maxBytes else { downloadTask.cancel(); return }
        update(Double(totalBytesWritten) / Double(max(1, maxBytes)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", let host = url.host(),
              host == "github.com" || host.hasSuffix(".githubusercontent.com") else { completionHandler(nil); return }
        completionHandler(request)
    }
}

@MainActor
struct VoicePacksPanel: View {
    @State private var installed: Set<String> = []
    @State private var progress: Double = 0
    @State private var transfer: Task<Void, Never>?
    @State private var activeID: String?
    @State private var player: AVAudioPlayer?
    @State private var error: String?

    var body: some View {
        List {
            ForEach(FolioVoiceCatalog.packs) { pack in
                Section(pack.label) {
                    if installed.contains(pack.id) {
                        Label("Installed for offline use", systemImage: "checkmark.circle")
                        Button("Remove voice pack", role: .destructive) {
                            Task {
                                do {
                                    try await FolioVoiceStore.shared.remove(pack)
                                    installed.remove(pack.id)
                                } catch { self.error = error.localizedDescription }
                            }
                        }
                    } else if activeID == pack.id {
                        ProgressView(value: progress)
                        Button("Cancel download", role: .cancel) { transfer?.cancel() }
                    } else {
                        Button("Download \(ByteCountFormatter.string(fromByteCount: Int64(pack.bytes), countStyle: .file))",
                               systemImage: "arrow.down.circle") { install(pack) }
                            .disabled(activeID != nil)
                    }
                    ForEach(pack.voices.filter { $0.sample != nil }, id: \.key) { voice in
                        Button("Preview \(voice.label) · \(voice.language.uppercased())", systemImage: "play.circle") {
                            preview(voice)
                        }
                    }
                    Text(pack.license).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Voice packs")
        .task {
            for pack in FolioVoiceCatalog.packs {
                if (try? await FolioVoiceStore.shared.installed(pack)) != nil { installed.insert(pack.id) }
            }
        }
        .onDisappear { player?.stop() }
        .errorAlert($error)
    }

    private func install(_ pack: FolioVoicePack) {
        activeID = pack.id
        progress = 0
        transfer = Task {
            defer { activeID = nil; transfer = nil }
            do {
                try await FolioVoiceStore.shared.install(pack) { value in
                    Task { @MainActor in if activeID == pack.id { progress = value } }
                }
                installed.insert(pack.id)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func preview(_ voice: FolioVoicePack.Voice) {
        Task {
            do {
                let url = try await FolioVoiceStore.shared.sample(voice)
                player?.stop()
                let sample = try AVAudioPlayer(contentsOf: url)
                player = sample
                sample.play()
            } catch { self.error = error.localizedDescription }
        }
    }
}
