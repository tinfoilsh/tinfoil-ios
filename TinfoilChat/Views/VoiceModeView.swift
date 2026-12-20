import SwiftUI
import TinfoilIcons

struct VoiceSetup: Identifiable {
    let id = UUID()
    let session: ObjectIdentifier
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
                Text([preset.name, preset.style, preset.gender?.capitalized].compactMap { $0 }.joined(separator: " · "))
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
    @State var choice: VoiceChoice
    let onChange: (VoiceChoice) -> Void

    var body: some View {
        VoicePreferences(catalog: catalog, choice: $choice)
            .onChange(of: choice) { _, next in
                next.save()
                onChange(next)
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
                    Label("Audio is processed in secure enclaves. Tinfoil doesn’t see or log recordings. The transcript stays in this chat.", tinfoil: .lockLocked)
                    Label("Voice mode stops after 10 seconds without speech from either side.", tinfoil: .stop)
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
    let status: VoiceConversation.Status
    let stop: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            if status == .connecting {
                ProgressView()
            } else {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative, isActive: !reduceMotion && (status == .speaking || status == .hearing))
                    .foregroundStyle(accent.highlight)
                    .accessibilityHidden(true)
            }
            Text(status.rawValue)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: stop) {
                Label("Stop", tinfoil: .stop)
                    .font(.subheadline.weight(.semibold))
            }
            .tint(accent.primary)
            .foregroundStyle(accent.primaryForeground)
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Stop voice conversation")
        }
        .padding(.horizontal)
        .frame(minHeight: Constants.Audio.recordingButtonHitTargetSize)
    }
}
