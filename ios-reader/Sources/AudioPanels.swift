import SwiftUI

enum AudioPassageTypeface: String, CaseIterable {
    case serif = "Serif"
    case sansSerif = "Sans serif"

    var design: Font.Design { self == .serif ? .serif : .default }
}

struct AudioPassageText: View {
    static let defaultSize = 17
    static let defaultLineSpacing = 4

    let text: String
    let size: Int
    let typeface: AudioPassageTypeface
    let lineSpacing: Int
    @ScaledMetric(relativeTo: .body) private var scaledBodySize: CGFloat = CGFloat(AudioPassageText.defaultSize)

    var body: some View {
        let scale = scaledBodySize / CGFloat(Self.defaultSize)
        Text(text)
            .font(.system(size: CGFloat(size) * scale, design: typeface.design))
            .lineSpacing(CGFloat(lineSpacing) * scale)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AudioPassageAppearanceForm: View {
    @Binding var size: Int
    @Binding var typeface: AudioPassageTypeface
    @Binding var lineSpacing: Int

    var body: some View {
        Form {
            Section {
                Stepper(value: $size, in: 12...36) {
                    LabeledContent("Text size", value: "\(size) pt")
                }
                Picker("Typeface", selection: $typeface) {
                    ForEach(AudioPassageTypeface.allCases, id: \.self) { face in
                        Text(face.rawValue).tag(face)
                    }
                }
                Stepper(value: $lineSpacing, in: 0...12, step: 2) {
                    LabeledContent("Line spacing", value: "\(lineSpacing) pt")
                }
            }
            Section("Preview") {
                AudioPassageText(text: "The last light faded from the hills, and the room grew quiet. She turned the page and listened for the next words.",
                                 size: size, typeface: typeface, lineSpacing: lineSpacing)
                    .foregroundStyle(FolioColors.ink)
                    .padding(.vertical, 6)
                    .listRowBackground(FolioColors.raised)
            }
            Section {
                Button("Reset passage appearance") {
                    size = AudioPassageText.defaultSize
                    typeface = .serif
                    lineSpacing = AudioPassageText.defaultLineSpacing
                }
            }
        }
    }
}

@MainActor
struct AudioChaptersPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var playback: BookPlayback
    @ObservedObject var data: BookData
    @State private var track: Int?
    @State private var seconds: Double?

    private var selectedTrack: Int { track ?? playback.track }
    private var selectedSeconds: Double { seconds ?? playback.position }
    private var chapter: FolioBook.Chapter { playback.book.manifest.chapters[selectedTrack] }

    var body: some View {
        FolioPanel(title: "Chapters") {
            Form {
                if data.record.protectedChapterSeeking {
                    Button("Unlock chapter seeking", systemImage: "lock.open") {
                        data.set(\.protectedChapterSeeking, to: false, immediate: true)
                    }
                }
                Section("Tracks") {
                    ForEach(playback.book.manifest.chapters.indices, id: \.self) { index in
                        Button {
                            track = index
                            seconds = index == playback.track ? playback.position : 0
                        } label: {
                            HStack {
                                Text(playback.book.manifest.chapters[index].title)
                                Spacer()
                                if index == selectedTrack { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    .disabled(data.record.protectedChapterSeeking)
                }
                let chapters = selectedTrack == playback.track ? playback.markers : chapter.markers ?? []
                if !chapters.isEmpty {
                    Section("Embedded chapters") {
                        ForEach(chapters) { marker in
                            Button {
                                track = selectedTrack
                                seconds = marker.start
                            } label: {
                                LabeledContent(marker.title, value: FolioTime.label(marker.start))
                            }
                        }
                        .disabled(data.record.protectedChapterSeeking)
                    }
                }
                Section("Position") {
                    Slider(value: Binding(get: { min(selectedSeconds, chapter.duration) }, set: {
                        track = selectedTrack
                        seconds = $0
                    }), in: 0...chapter.duration)
                    .accessibilityLabel("Chapter position")
                    LabeledContent("Preview position", value: FolioTime.label(selectedSeconds))
                    Button("Apply") {
                        playback.selectTrack(selectedTrack, at: selectedSeconds)
                        dismiss()
                    }
                    .disabled(track == nil)
                }
                .disabled(data.record.protectedChapterSeeking)
            }
        }
    }
}

@MainActor
struct AudioSleepPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var playback: BookPlayback
    @State private var fade = false

    var body: some View {
        FolioPanel(title: "Sleep timer") {
            Form {
                if let deadline = playback.sleepDeadline {
                    Section("Active timer") {
                        LabeledContent("Stops at") { Text(deadline, style: .time) }
                        Button("Extend by 5 minutes") { playback.extendSleep(by: 5) }
                        Button("Turn timer off", role: .destructive) { playback.clearSleep() }
                    }
                } else if playback.sleepBoundary != nil {
                    Section("Active timer") {
                        Button("Turn timer off", role: .destructive) { playback.clearSleep() }
                    }
                }
                Section("Stop after") {
                    Toggle("Fade out before a timed stop", isOn: $fade)
                    ForEach([5, 15, 30, 60], id: \.self) { minutes in
                        Button("\(minutes) minutes") {
                            playback.setSleep(minutes: minutes, fade: fade)
                            dismiss()
                        }
                    }
                    Button("This chapter") { playback.sleepAfterChapter(); dismiss() }
                    if playback.passage != nil {
                        Button("This passage") { playback.sleepAfterPassage(); dismiss() }
                    }
                }
            }
        }
    }
}

@MainActor
struct AudioSettingsPanel: View {
    @ObservedObject var data: BookData

    private func setting<Value>(_ key: WritableKeyPath<BookRecord, Value>) -> Binding<Value> {
        Binding(get: { data.record[keyPath: key] }, set: { data.set(key, to: $0) })
    }

    var body: some View {
        FolioPanel(title: "Playback settings") {
            Form {
                Section("Transport") {
                    Picker("Rewind", selection: setting(\.skipBack)) {
                        ForEach([5.0, 10, 15, 30, 60], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Picker("Skip forward", selection: setting(\.skipForward)) {
                        ForEach([5.0, 10, 15, 30, 60], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    Toggle("Protect chapter seeking", isOn: setting(\.protectedChapterSeeking))
                    Picker("Rewind on resume", selection: setting(\.resumeRewind)) {
                        Text("Off").tag(0.0)
                        ForEach([5.0, 10, 15, 30], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                    }
                    if data.record.resumeRewind > 0 {
                        Picker("After a pause of", selection: setting(\.resumeAfter)) {
                            ForEach([30.0, 60, 120, 300, 600], id: \.self) { Text("\(Int($0)) seconds").tag($0) }
                        }
                    }
                }
                Section("Current passage timing") {
                    Slider(value: setting(\.passageOffset), in: -30...30, step: 0.25)
                        .accessibilityLabel("Passage timing offset")
                    Text("\(data.record.passageOffset.formatted()) seconds")
                        .monospacedDigit()
                    Button("Reset passage timing") { data.set(\.passageOffset, to: 0) }
                }
            }
        }
    }
}

@MainActor
struct ListeningHistoryPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var data: BookData
    let open: (ListeningSession) -> Void

    var body: some View {
        FolioPanel(title: "Listening history") {
            List(data.record.listeningSessions.reversed()) { session in
                Button {
                    dismiss()
                    open(session)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(session.started.formatted(date: .abbreviated, time: .shortened))
                        Text("C\(session.track + 1) · \(FolioTime.label(session.seconds))")
                            .font(.subheadline)
                        Text("\(FolioTime.label(session.listened)) listened")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if data.record.listeningSessions.isEmpty {
                    ContentUnavailableView("No listening sessions", systemImage: "clock")
                }
            }
        }
    }
}
