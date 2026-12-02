import AVKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct FolioApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .tint(Color(red: 0.63, green: 0.32, blue: 0.14))
        }
    }
}

struct LibraryView: View {
    @State private var books: [LibraryBook] = []
    @State private var selected: LibraryBook?
    @State private var pickingFile = false
    @State private var importing = false
    @State private var error: String?
    private let library = FolioLibrary()
    private let bundleType = UTType(exportedAs: "app.folio.foliobook", conformingTo: .archive)

    var body: some View {
        NavigationStack {
            Group {
                if books.isEmpty {
                    ContentUnavailableView {
                        Label("Your library is empty", systemImage: "books.vertical")
                    } description: {
                        Text("Import a FolioBook from Files to read and listen offline.")
                    } actions: {
                        Button("Import FolioBook") { pickingFile = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(importing)
                    }
                } else {
                    List(books) { book in
                        Button {
                            selected = book
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "book.closed.fill")
                                    .font(.title2)
                                    .foregroundStyle(.tint)
                                    .frame(width: 44, height: 54)
                                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(book.manifest.title).font(.headline)
                                    if let author = book.manifest.author, !author.isEmpty {
                                        Text(author).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                    if book.manifest.preview == true || book.manifest.incomplete == true {
                                        Text(book.manifest.preview == true ? "Preview recording" : "Partial recording")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .foregroundStyle(.primary)
                        }
                        .disabled(importing)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Folio")
            .toolbar {
                if !books.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Import FolioBook", systemImage: "plus") { pickingFile = true }
                            .labelStyle(.iconOnly)
                            .disabled(importing)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if importing {
                    ProgressView("Importing FolioBook")
                        .padding()
                        .background(.regularMaterial, in: Capsule())
                        .padding()
                }
            }
            .task {
                do {
                    books = try await library.books()
                } catch {
                    self.error = error.localizedDescription
                }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [bundleType]) { result in
                switch result {
                case .success(let url): importBook(url)
                case .failure(let error): self.error = error.localizedDescription
                }
            }
            .fullScreenCover(item: $selected) { book in
                BookScreen(book: book)
            }
            .errorAlert($error)
        }
    }

    private func importBook(_ url: URL) {
        guard !importing else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                let book = try await library.importBook(from: url)
                books = try await library.books()
                selected = book
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

@MainActor
struct BookScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var playback: BookPlayback
    @State private var reader: BookReader?
    @State private var readerError: String?
    @State private var following = true
    @State private var showingTracks = false
    @State private var scrubbing = false
    @State private var scrubPosition = 0.0
    private let book: LibraryBook

    init(book: LibraryBook) {
        self.book = book
        _playback = StateObject(wrappedValue: BookPlayback(book: book))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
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
                Divider()
                transport
            }
            .navigationTitle(book.manifest.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Library", systemImage: "chevron.backward") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        following.toggle()
                        updateFollow()
                    } label: {
                        Label(following ? "Stop following narration" : "Follow narration",
                              systemImage: following ? "text.line.first.and.arrowtriangle.forward" : "text.alignleft")
                    }
                    .labelStyle(.iconOnly)
                }
            }
            .task {
                playback.open()
                do {
                    reader = try await BookReader.open(book, passage: playback.passage)
                    updateFollow()
                } catch {
                    readerError = error.localizedDescription
                }
            }
            .onChange(of: playback.passage) { _, _ in updateFollow() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { updateFollow() }
                if phase == .background { playback.checkpoint() }
            }
            .onDisappear { playback.close() }
            .sheet(isPresented: $showingTracks) { chapterList }
            .errorAlert($playback.error)
        }
    }

    private var transport: some View {
        VStack(spacing: 8) {
            if let passage = playback.passage {
                Text(passage.text)
                    .font(.subheadline)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Current passage: \(passage.text)")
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
            .accessibilityValue(Self.clock(scrubbing ? scrubPosition : playback.position))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: playback.skip(by: 10)
                case .decrement: playback.skip(by: -10)
                @unknown default: break
                }
            }
            HStack {
                Text(Self.clock(scrubbing ? scrubPosition : playback.position))
                Spacer()
                Text(Self.clock(playback.chapter.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button {
                    showingTracks = true
                } label: {
                    Image(systemName: "list.bullet").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Audio tracks")
                Spacer(minLength: 0)
                transportButton("gobackward.10", label: "Back 10 seconds") { playback.skip(by: -10) }
                Button {
                    if playback.playing { playback.pause() } else { playback.play() }
                } label: {
                    Image(systemName: playback.playing ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 48, height: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel(playback.playing ? "Pause" : "Play")
                transportButton("goforward.30", label: "Forward 30 seconds") { playback.skip(by: 30) }
                Spacer(minLength: 0)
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
                AirPlayPicker().frame(width: 32, height: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var chapterList: some View {
        NavigationStack {
            List(book.manifest.chapters.indices, id: \.self) { index in
                Button {
                    playback.selectTrack(index)
                    showingTracks = false
                } label: {
                    HStack {
                        Text(book.manifest.chapters[index].title)
                        Spacer()
                        if index == playback.track { Image(systemName: "checkmark") }
                    }
                }
            }
            .navigationTitle("Audio tracks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showingTracks = false }
                }
            }
        }
    }

    private func transportButton(_ image: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.title3).frame(width: 44, height: 44)
        }
        .accessibilityLabel(label)
    }

    private func updateFollow() {
        guard scenePhase == .active else { return }
        reader?.follow(following ? playback.passage : nil)
    }

    private func speedLabel(_ value: Float) -> String { value.formatted() + "×" }

    private static func clock(_ interval: Double) -> String {
        let seconds = Int(interval.rounded(.down))
        let hours = seconds / 3_600
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct AirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView { AVRoutePickerView() }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private extension View {
    func errorAlert(_ message: Binding<String?>) -> some View {
        alert("Folio", isPresented: Binding(get: { message.wrappedValue != nil },
                                            set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK") { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
