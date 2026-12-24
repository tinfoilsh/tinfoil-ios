import SwiftUI
import TinfoilIcons

struct VoiceSetup: Identifiable {
    let id = UUID()
    let shown: () -> Bool
    let threadID: String?
    let userID: String
    let catalog: VoiceCatalog
    let choice: VoiceChoice
}

struct VoicePreferences: View {
    let catalog: VoiceCatalog
    @Binding var choice: VoiceChoice
    @Environment(\.accent) private var accent

    private var language: String {
        catalog.voices.first { $0.id == choice.voice }?.language ?? ""
    }

    var body: some View {
        Picker("Voice language", selection: Binding(get: { language }, set: { name in
            if let preset = catalog.voices.first(where: { $0.language == name }) {
                choice.voice = preset.id
            }
        })) {
            ForEach(Array(Set(catalog.voices.map(\.language))).sorted(), id: \.self) { Text($0) }
        }
        Picker("Voice", selection: $choice.voice) {
            ForEach(catalog.voices.filter { $0.language == language }, id: \.id) { preset in
                let details = [preset.gender?.capitalized, preset.style].compactMap { $0 }.filter { !$0.isEmpty }
                Button { choice.voice = preset.id } label: {
                    Text(preset.name)
                    if !details.isEmpty { Text(details.joined(separator: ", ")) }
                }
                .tag(preset.id)
            }
        }
        if catalog.maxSpeed > catalog.minSpeed {
            VStack(alignment: .leading) {
                HStack {
                    Text("Speaking speed")
                    Spacer()
                    Text("\(choice.speed.formatted())×")
                        .monospacedDigit()
                        .foregroundStyle(accent.highlight)
                }
                Slider(value: $choice.speed, in: catalog.minSpeed...catalog.maxSpeed, step: catalog.speedStep)
                    .tint(accent.controlTrack)
                    .accessibilityLabel("Speaking speed")
                    .accessibilityValue("\(choice.speed.formatted())×")
            }
        }
    }
}

struct VoiceSettingsView: View {
    let catalog: VoiceCatalog
    @ObservedObject var viewModel: ChatViewModel

    var body: some View {
        if let choice = viewModel.currentVoice(in: catalog) {
            VoicePreferences(catalog: catalog, choice: Binding(
                get: { viewModel.currentVoice(in: catalog) ?? choice },
                set: { viewModel.chooseVoice($0, in: catalog) }
            ))
        }
    }
}

struct VoiceOnboardingView: View {
    let setup: VoiceSetup
    let start: (VoiceChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @State private var choice: VoiceChoice

    init(setup: VoiceSetup, start: @escaping (VoiceChoice) -> Void) {
        self.setup = setup
        self.start = start
        _choice = State(initialValue: setup.choice)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Speak naturally. You can interrupt a reply by speaking again.", systemImage: "waveform")
                    Label(Constants.Voice.backgroundNotice, systemImage: "mic")
                    Label("Audio is processed in secure enclaves. Tinfoil doesn’t see or log recordings. The transcript stays in this chat.", tinfoil: .lockLocked)
                    Label("Voice mode stops after 10 seconds of silence while it’s waiting for you to speak.", tinfoil: .stop)
                }
                .font(.subheadline)
                .labelStyle(.titleAndIcon)
                .tint(accent.highlight)
                Section {
                    VoicePreferences(catalog: setup.catalog, choice: $choice)
                } footer: {
                    Text("You can change these choices in Settings.")
                }
            }
            .navigationTitle("Talk with Tinfoil")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button { start(choice) } label: {
                    Label("Start voice", systemImage: "waveform").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(accent.primary)
                .foregroundStyle(accent.primaryForeground)
                .padding()
            }
        }
    }
}

struct VoiceCallControls: View {
    private typealias Layout = Constants.Voice.Controls
    let status: VoiceConversation.Status
    @ObservedObject var viewModel: ChatViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingSettings = false

    private var call: VoiceConversation? { viewModel.session?.voice }
    private var microphoneMuted: Bool { call?.microphoneMuted == true }
    private var speakerMuted: Bool { call?.speakerMuted == true }

    var body: some View {
        VStack(spacing: Layout.rowSpacing) {
            ZStack {
                if status == .connecting {
                    ProgressView()
                        .tint(.primary)
                        .accessibilityLabel(status.rawValue)
                } else {
                    Button { call?.microphoneMuted.toggle() } label: {
                        Image(systemName: microphoneMuted ? "mic.slash" : "mic")
                            .font(.system(size: Layout.microphoneIcon))
                            .foregroundStyle(microphoneMuted ? Color.red : .primary)
                            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                            .frame(width: Layout.microphoneDiameter, height: Layout.microphoneDiameter)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(microphoneMuted ? "Unmute microphone" : "Mute microphone")
                    .accessibilityValue(microphoneMuted ? "Microphone muted. \(status.rawValue)" : status.rawValue)
                    .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                }
            }
            .frame(width: Layout.microphoneDiameter, height: Layout.microphoneDiameter)
            .voiceControlSurface()
            .animation(VoiceTransition.animation(reduceMotion: reduceMotion), value: status == .connecting)

            HStack(spacing: Layout.spacing) {
                if let catalog = viewModel.voiceCatalog, let choice = viewModel.currentVoice(in: catalog) {
                    voicePicker(catalog: catalog, choice: choice)
                }
                Spacer(minLength: 0)
                Button { call?.speakerMuted.toggle() } label: {
                    Image(systemName: speakerMuted ? "speaker.slash" : "speaker.wave.2")
                        .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                        .frame(width: Layout.diameter, height: Layout.diameter)
                        .voiceControlSurface()
                        .contentShape(Circle())
                }
                .disabled(status == .connecting)
                .accessibilityLabel(speakerMuted ? "Unmute replies" : "Mute replies")
                Button(action: viewModel.stopVoice) {
                    Image(tinfoil: .xmark)
                        .foregroundStyle(Color.chatBackground(isDarkMode: colorScheme == .dark))
                        .frame(width: Layout.diameter, height: Layout.diameter)
                        .background(Color.primary, in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("Stop voice conversation")
            }
            .font(.system(size: Layout.icon))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Layout.inset)
        .padding(.vertical, Layout.verticalPadding)
    }

    private func voicePicker(catalog: VoiceCatalog, choice: VoiceChoice) -> some View {
        let name = catalog.voices.first { $0.id == choice.voice }?.name ?? choice.voice
        return Button { showingSettings = true } label: {
            HStack(spacing: Layout.spacing) {
                Image(systemName: "waveform")
                Text(name).lineLimit(1)
                Image(tinfoil: .chevronUpDown).font(.caption)
            }
            .font(.body.weight(.medium))
            .padding(.horizontal)
            .frame(minHeight: Layout.diameter)
            .voiceControlSurface()
            .contentShape(Capsule())
        }
        .disabled(call == nil)
        .accessibilityLabel("Voice and speed")
        .accessibilityValue(name)
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                Form {
                    VoiceSettingsView(catalog: catalog, viewModel: viewModel)
                }
                .navigationTitle("Voice and speed")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingSettings = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

private extension View {
    @ViewBuilder
    func voiceControlSurface() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}
