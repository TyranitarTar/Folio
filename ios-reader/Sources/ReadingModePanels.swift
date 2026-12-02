import SwiftUI

@MainActor
struct ReadingModeBar: View {
    @ObservedObject var modes: ReadingModes

    var body: some View {
        if modes.isActive {
            VStack(spacing: 5) {
                if let practice = modes.practice {
                    HStack {
                        Text(practice).font(.caption)
                        Menu("Reflect") {
                            ForEach(["Understood comfortably", "Some difficulty", "Needs another read"], id: \.self) { response in
                                Button(response) { modes.reflectOnPractice(response) }
                            }
                        }
                        .font(.caption)
                    }
                }
                Text(modes.passage)
                    .font(.subheadline)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Button("Previous", systemImage: "backward.end") { modes.skip(forward: false) }
                    Spacer()
                    Button(modes.running ? "Pause" : "Resume", systemImage: modes.running ? "pause.fill" : "play.fill") {
                        modes.toggle()
                    }
                    Spacer()
                    Button("Next", systemImage: "forward.end") { modes.skip(forward: true) }
                    Spacer()
                    Button("Stop", systemImage: "stop.fill") { modes.stop() }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }
}

@MainActor
struct SpeechPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var modes: ReadingModes
    @ObservedObject private var data: BookData
    @State private var voice: String?
    @State private var rate: Float = 1
    @State private var installed: [FolioVoicePack] = []
    @State private var measuring = false
    @State private var benchmark: String?
    @State private var error: String?

    init(modes: ReadingModes) {
        self.modes = modes
        data = modes.data
    }

    var body: some View {
        FolioPanel(title: "Read aloud") {
            Form {
                Section("Start reading") {
                    if data.record.speechPage != nil {
                        Button("Resume listening", systemImage: "play.fill") {
                            modes.startSpeech(resume: true)
                            dismiss()
                        }
                    }
                    Button("Read from here", systemImage: "book") {
                        modes.startSpeech(resume: false)
                        dismiss()
                    }
                    if let selection = modes.reader.navigator.currentSelection?.locator {
                        Button("Read from selection", systemImage: "text.cursor") {
                            modes.reader.navigator.clearSelection()
                            modes.startSpeech(resume: false, selected: selection)
                            dismiss()
                        }
                    }
                }
                Section("Narration voice") {
                    if data.record.neuralVoice == nil {
                        Picker("Apple voice", selection: $voice) {
                            Text("Use book language").tag(nil as String?)
                            ForEach(modes.voices, id: \.identifier) {
                                Text("\($0.name) · \($0.language.code.bcp47)").tag(Optional($0.identifier))
                            }
                        }
                        .onChange(of: voice) { _, value in modes.setVoice(value) }
                        Button("Preview Apple voice", systemImage: "speaker.wave.2") { modes.voiceSample() }
                    }
                    Menu {
                        Button("Apple speech") { modes.setNeuralVoice(nil) }
                        ForEach(installed) { pack in
                            Menu(pack.label) {
                                ForEach(pack.voices, id: \.key) { voice in
                                    Button("\(voice.label) · \(voice.language.uppercased())") {
                                        modes.setNeuralVoice(.init(packID: pack.id, speaker: voice.id, language: voice.language))
                                    }
                                }
                            }
                        }
                    } label: {
                        LabeledContent("Engine", value: selectedVoiceLabel)
                    }
                    NavigationLink("Voice packs") { VoicePacksPanel() }
                    Picker("Speed", selection: $rate) {
                        ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2, 2.5, 3], id: \.self) {
                            Text($0.formatted() + "×").tag($0)
                        }
                    }
                    .onChange(of: rate) { _, value in modes.setSpeechRate(value) }
                    if data.record.neuralVoice != nil {
                        Stepper("Inference threads: \(data.record.inferenceThreads)", value: Binding(
                            get: { data.record.inferenceThreads }, set: { data.set(\.inferenceThreads, to: $0) }
                        ), in: 1...8)
                        Button("Run local performance test") { runBenchmark() }
                            .disabled(measuring)
                        if measuring { ProgressView("Generating a local test passage") }
                        if let benchmark { Text(benchmark).font(.subheadline) }
                    }
                }
                if modes.mode == .speech {
                    Section("Sleep timer") {
                        ForEach([5, 15, 30, 60], id: \.self) { minutes in
                            Button("Stop in \(minutes) minutes") {
                                modes.speechSleep(minutes: minutes)
                                dismiss()
                            }
                        }
                        Button("Stop at the end of this chapter") {
                            modes.speechSleepAtChapterEnd()
                            dismiss()
                        }
                        Button("Turn timer off") { modes.speechSleep(minutes: 0) }
                    }
                }
            }
            .onAppear {
                voice = data.record.voice
                rate = data.record.speechRate
                Task {
                    var active: [FolioVoicePack] = []
                    for pack in FolioVoiceCatalog.packs {
                        if (try? await FolioVoiceStore.shared.installed(pack)) != nil { active.append(pack) }
                    }
                    installed = active
                }
            }
            .errorAlert($error)
        }
    }

    private var selectedVoiceLabel: String {
        guard let selected = data.record.neuralVoice, let pack = FolioVoiceCatalog.pack(selected.packID) else {
            return "Apple speech"
        }
        let label = pack.voices.first { $0.id == selected.speaker && $0.language == selected.language }?.label
        return [pack.label, label].compactMap { $0 }.joined(separator: " · ")
    }

    private func runBenchmark() {
        measuring = true
        benchmark = nil
        Task {
            defer { measuring = false }
            do { benchmark = try await modes.benchmarkSelectedVoice() }
            catch { self.error = error.localizedDescription }
        }
    }
}

@MainActor
struct GuidePanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var modes: ReadingModes
    @ObservedObject var data: BookData

    private func setting<Value>(_ key: WritableKeyPath<GuideSettings, Value>) -> Binding<Value> {
        Binding(get: { data.record.guide[keyPath: key] }, set: { value in
            data.change { $0.guide[keyPath: key] = value }
        })
    }

    var body: some View {
        FolioPanel(title: "Guided reading") {
            Form {
                Section("Start reading") {
                    if data.record.guidedPage != nil {
                        Button("Resume guided reading") { modes.startGuided(resume: true); dismiss() }
                    }
                    Button("Start from here") { modes.startGuided(resume: false); dismiss() }
                }
                Section("Focus and pace") {
                    Picker("Focus", selection: setting(\.focus)) {
                        ForEach(GuideSettings.Focus.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if data.record.guide.focus != .paragraph {
                        Stepper("Words in focus: \(data.record.guide.wordsPerFocus)", value: setting(\.wordsPerFocus), in: 1...8)
                    }
                    Picker("Pace unit", selection: setting(\.unit)) {
                        ForEach(GuideSettings.Unit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if data.record.guide.unit == .wordsPerMinute {
                        Menu("WPM presets") {
                            ForEach([150, 200, 225, 250, 275, 300, 350, 400, 450, 500], id: \.self) { pace in
                                Button("\(pace) WPM") { data.change { $0.guide.wordsPerMinute = Double(pace) } }
                            }
                        }
                        Stepper("\(Int(data.record.guide.wordsPerMinute)) WPM",
                                value: setting(\.wordsPerMinute), in: 30...1_200, step: 5)
                    } else {
                        Menu("CPS presets") {
                            ForEach([10, 15, 20, 25, 30], id: \.self) { pace in
                                Button("\(pace) CPS") { data.change { $0.guide.charactersPerSecond = Double(pace) } }
                            }
                        }
                        Stepper("\(Int(data.record.guide.charactersPerSecond)) CPS",
                                value: setting(\.charactersPerSecond), in: 1...200)
                    }
                    Toggle("Pause after punctuation", isOn: setting(\.punctuationPause))
                    Toggle("Pause between paragraphs", isOn: setting(\.paragraphPause))
                    Toggle("Give long words extra time", isOn: setting(\.longWordWeight))
                    Toggle("Previous and next skip paragraphs", isOn: setting(\.paragraphNavigation))
                }
                Section("Practice session") {
                    Picker("Duration", selection: setting(\.practiceMinutes)) {
                        Text("Off").tag(0)
                        ForEach(1...30, id: \.self) { Text("\($0) min").tag($0) }
                    }
                    Toggle("Add 25 WPM each minute", isOn: setting(\.rampPractice))
                }
            }
        }
    }
}
