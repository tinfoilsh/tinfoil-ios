//
//  PromptLibraryView.swift
//  TinfoilChat
//
//  Prompt library UI: browse built-in presets, manage custom prompts, and
//  optionally pick an active preset for the current chat.
//

import SwiftUI
import TinfoilIcons

/// Strips the `<system>...</system>` wrapper used to store prompts.
func stripSystemTags(_ prompt: String) -> String {
    var result = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    if result.hasPrefix("<system>") {
        result = String(result.dropFirst("<system>".count))
    }
    if result.hasSuffix("</system>") {
        result = String(result.dropLast("</system>".count))
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Wraps a prompt body in `<system>` tags unless already wrapped.
func ensureSystemTags(_ prompt: String) -> String {
    let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return "" }
    if trimmed.hasPrefix("<system>") && trimmed.hasSuffix("</system>") {
        return trimmed
    }
    return "<system>\n\(trimmed)\n</system>"
}

/// Questions to ask shown directly above the chat input on the welcome
/// screen, and "Prompts", which opens the full library. Tapping a question
/// sends it as the user's message.
struct PromptSuggestionsBar: View {
    @ObservedObject var viewModel: TinfoilChat.ChatViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .footnote) private var symbolWidth = Constants.SuggestedQuestions.symbolWidth
    let questions: [SuggestedQuestion]

    var body: some View {
        // A short window, as an iPhone's in landscape, keeps the questions
        // and "Prompts" to one row, leaving room for the conversation.
        if verticalSizeClass == .compact {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    questionButtons
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .padding(.bottom, 8)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                questionButtons
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private var questionButtons: some View {
        ForEach(questions) { question in
            Button {
                if viewModel.sendMessage(text: question.text) {
                    HapticFeedback.trigger(.messageSent)
                }
            } label: {
                pill(icon: question.icon, title: question.text)
            }
            .buttonStyle(.plain)
            // Unavailable whenever the composer's send button is.
            .disabled(!viewModel.canSendInCurrentContext)
            .accessibilityHint(Constants.SuggestedQuestions.askHint)
        }
    }

    private func pill(icon: TinfoilIcon, title: String) -> some View {
        HStack(spacing: 6) {
            Image(tinfoil: icon)
                .frame(width: symbolWidth)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
        }
        .font(.system(.footnote, weight: .medium))
        .foregroundColor(.primary)
        .padding(.horizontal, Constants.SuggestedQuestions.horizontalPadding)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.chatSurface(isDarkMode: colorScheme == .dark))
        )
    }
}

struct PromptLibraryView: View {
    @ObservedObject private var profileManager = ProfileManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accent) private var accent

    /// When set, the library shows per-chat selection affordances and a
    /// checkmark next to the active preset.
    var activePresetId: String? = nil
    var onSelectPreset: ((String?) -> Void)? = nil

    /// When set, the detail screen offers "Start chat with this prompt".
    var viewModel: TinfoilChat.ChatViewModel? = nil
    /// Called after a chat is started so the presenter can dismiss itself.
    var onStarted: (() -> Void)? = nil

    @State private var editorTarget: PromptEditorTarget?
    @State private var presetPendingDelete: PromptPreset?

    private var customPresets: [PromptPreset] {
        profileManager.customPromptPresets.map { PromptPreset(from: $0) }
    }

    var body: some View {
        Form {
            Section {
                ForEach(PromptPreset.builtIns) { preset in
                    presetRow(preset)
                }
            } header: {
                Text("Built-in")
            } footer: {
                Text("Pin up to \(Constants.PromptLibrary.maxFavorites) favorites.")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            Section {
                if customPresets.isEmpty {
                    Text("No custom prompts yet. Tap + to create one.")
                        .font(.callout)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(customPresets) { preset in
                        presetRow(preset)
                    }
                }
            } header: {
                HStack {
                    Text("Your Prompts")
                    Spacer()
                    Button {
                        editorTarget = .create
                    } label: {
                        Image(tinfoil: .plus)
                    }
                    .accessibilityLabel("New prompt")
                }
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle(Constants.PromptLibrary.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editorTarget) { target in
            PromptEditorView(target: target)
        }
        .confirmationDialog(
            "Delete prompt?",
            isPresented: Binding(
                get: { presetPendingDelete != nil },
                set: { if !$0 { presetPendingDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: presetPendingDelete
        ) { preset in
            Button("Delete \"\(preset.name)\"", role: .destructive) {
                if activePresetId == preset.id {
                    onSelectPreset?(nil)
                }
                profileManager.deletePromptPreset(id: preset.id)
                presetPendingDelete = nil
            }
            Button("Cancel", role: .cancel) { presetPendingDelete = nil }
        } message: { _ in
            Text("This cannot be undone.")
        }
    }

    @ViewBuilder
    private func presetRow(_ preset: PromptPreset) -> some View {
        NavigationLink {
            PromptDetailView(
                presetId: preset.id,
                activePresetId: activePresetId,
                onSelectPreset: onSelectPreset,
                viewModel: viewModel,
                onStarted: onStarted,
                onEdit: { editorTarget = .edit(presetId: $0) },
                onRequestDelete: { presetPendingDelete = $0 }
            )
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(tinfoil: preset.icon)
                    .font(.system(size: 16))
                    .foregroundColor(.secondary)
                    .frame(width: 24)
                    .alignmentGuide(.top) { $0[.top] - 2 }
                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.name)
                        .font(.body)
                    if !preset.description.isEmpty {
                        Text(preset.description)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer()
                if profileManager.isDefaultPreset(preset.id) {
                    Image(tinfoil: .bookmarkFilled)
                        .font(.caption)
                        .foregroundColor(accent.highlight)
                        .accessibilityLabel("Default for new chats")
                }
                if profileManager.isFavoritePreset(preset.id) {
                    Image(tinfoil: .thumbtack)
                        .font(.caption)
                        .foregroundColor(accent.highlight)
                        .accessibilityLabel("Favorite")
                }
                if activePresetId == preset.id {
                    Image(tinfoil: .checkmarkCircle)
                        .font(.caption)
                        .foregroundColor(accent.highlight)
                        .accessibilityLabel("Active")
                }
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            let isFavorite = profileManager.isFavoritePreset(preset.id)
            Button {
                profileManager.toggleFavoritePreset(preset.id)
            } label: {
                Label(
                    isFavorite ? "Unfavorite" : "Favorite",
                    tinfoil: isFavorite ? .thumbtackSlash : .thumbtack
                )
            }
            .tint(.yellow)
            .disabled(!profileManager.canToggleFavorite(preset.id))
        }
    }
}

// MARK: - Detail

struct PromptDetailView: View {
    let presetId: String
    var activePresetId: String?
    var onSelectPreset: ((String?) -> Void)?
    var viewModel: TinfoilChat.ChatViewModel?
    var onStarted: (() -> Void)?
    var onEdit: (String) -> Void
    var onRequestDelete: (PromptPreset) -> Void

    @EnvironmentObject private var chatViewModel: ChatViewModel
    @ObservedObject private var profileManager = ProfileManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    private var preset: PromptPreset? {
        profileManager.promptPreset(for: presetId)
    }

    var body: some View {
        Group {
            if let preset {
                content(preset)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
    }

    @ViewBuilder
    private func content(_ preset: PromptPreset) -> some View {
        let isActive = activePresetId == preset.id
        Form {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(tinfoil: preset.icon)
                        .font(.system(size: 20))
                        .foregroundColor(.secondary)
                        .frame(width: 28, alignment: .center)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(preset.name)
                            .font(.headline)
                        if !preset.description.isEmpty {
                            Text(preset.description)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        Text(preset.isBuiltIn ? "Built-in" : "Custom")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .textCase(.uppercase)
                    }
                    Spacer(minLength: 0)
                }

                if let viewModel {
                    Button {
                        let presetId = preset.id
                        let started = onStarted
                        // Dismiss first, then mutate the view model on the next
                        // runloop tick so we never publish changes to an observed
                        // object while SwiftUI is processing the dismissal update.
                        dismiss()
                        DispatchQueue.main.async {
                            viewModel.startChat(withPresetId: presetId)
                            started?()
                        }
                    } label: {
                        HStack {
                            Image(tinfoil: .chatPlus)
                            Text("Start chat with this prompt")
                        }
                    }
                }

                if let onSelectPreset {
                    Button {
                        let newId = isActive ? nil : preset.id
                        dismiss()
                        DispatchQueue.main.async {
                            onSelectPreset(newId)
                        }
                    } label: {
                        HStack {
                            Image(tinfoil: isActive ? .xmarkCircle : .sparkle)
                            Text(isActive ? "Stop using" : "Use for this chat")
                        }
                    }
                }

                let isFavorite = profileManager.isFavoritePreset(preset.id)
                Button {
                    profileManager.toggleFavoritePreset(preset.id)
                } label: {
                    HStack {
                        Image(tinfoil: isFavorite ? .thumbtackSlash : .thumbtack)
                        Text(isFavorite ? "Remove from Favorites" : "Add to Favorites")
                    }
                }
                .disabled(!profileManager.canToggleFavorite(preset.id))

                let isDefault = profileManager.isDefaultPreset(preset.id)
                Button {
                    profileManager.setDefaultPromptPreset(isDefault ? nil : preset.id)
                } label: {
                    HStack {
                        Image(tinfoil: isDefault ? .bookmarkSlash : .bookmark)
                        Text(isDefault ? "Stop using for new chats" : "Use for new chats")
                    }
                }
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            Section {
                Text(preset.systemPrompt)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } header: {
                Text("System Prompt")
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))

            if !preset.isBuiltIn {
                Section {
                    LabeledContent("Model", value: modelLabel(for: preset.model))
                    LabeledContent("Web search", value: toggleLabel(for: preset.webSearchEnabled))
                    if showsThinkingRow(for: preset) {
                        LabeledContent("Thinking", value: toggleLabel(for: preset.thinkingEnabled))
                    }
                    if showsReasoningEffortRow(for: preset) {
                        LabeledContent("Reasoning effort", value: reasoningEffortLabel(for: preset.reasoningEffort))
                    }
                } header: {
                    Text("Chat Settings")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }

            Section {
                Button {
                    let presetId = preset.id
                    dismiss()
                    DispatchQueue.main.async {
                        profileManager.duplicatePromptPreset(id: presetId)
                    }
                } label: {
                    Label("Duplicate", tinfoil: .copy)
                }

                if !preset.isBuiltIn {
                    Button {
                        onEdit(preset.id)
                    } label: {
                        Label("Edit", tinfoil: .writing2)
                    }

                    Button(role: .destructive) {
                        let target = preset
                        dismiss()
                        DispatchQueue.main.async {
                            onRequestDelete(target)
                        }
                    } label: {
                        Label("Delete", tinfoil: .trash)
                            .foregroundColor(.red)
                    }
                }
            }
            .listRowBackground(Color.cardSurface(for: colorScheme))
        }
        .scrollContentBackground(.hidden)
        .background(Color.settingsBackground(for: colorScheme))
        .navigationTitle(preset.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func modelLabel(for modelId: String?) -> String {
        guard let modelId else { return Constants.PromptLibrary.noOverrideLabel }
        return chatViewModel.findSelectableModel(id: modelId)?.displayName ?? modelId
    }

    private func toggleLabel(for enabled: Bool?) -> String {
        guard let enabled else { return Constants.PromptLibrary.noOverrideLabel }
        return enabled ? "On" : "Off"
    }

    private func reasoningEffortLabel(for effort: String?) -> String {
        guard let effort else { return Constants.PromptLibrary.noOverrideLabel }
        return ReasoningEffort(rawValue: effort)?.displayLabel ?? effort
    }

    private func showsThinkingRow(for preset: PromptPreset) -> Bool {
        if preset.thinkingEnabled != nil { return true }
        guard chatViewModel.canOverridePresetReasoning else { return false }
        guard let modelId = preset.model else { return true }
        if modelId == AutoModel.id { return false }
        guard let model = chatViewModel.findSelectableModel(id: modelId) else { return true }
        return !model.isAuto && model.supportsThinkingToggle
    }

    private func showsReasoningEffortRow(for preset: PromptPreset) -> Bool {
        if preset.reasoningEffort != nil { return true }
        guard chatViewModel.canOverridePresetReasoning, preset.thinkingEnabled != false else { return false }
        guard let modelId = preset.model else { return true }
        if modelId == AutoModel.id { return false }
        guard let model = chatViewModel.findSelectableModel(id: modelId) else { return true }
        return !model.isAuto && model.supportsReasoningEffort
    }
}

// MARK: - Editor

enum PromptEditorTarget: Identifiable {
    case create
    case edit(presetId: String)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let presetId): return "edit:\(presetId)"
        }
    }
}

struct PromptEditorView: View {
    let target: PromptEditorTarget

    @EnvironmentObject private var chatViewModel: ChatViewModel
    @ObservedObject private var profileManager = ProfileManager.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var description: String = ""
    @State private var systemPrompt: String = ""
    /// Model picker id, or nil for no override.
    @State private var model: String?
    /// Web search choice, or nil for no override.
    @State private var webSearchEnabled: Bool?
    /// Thinking toggle choice, or nil for no override.
    @State private var thinkingEnabled: Bool?
    /// Reasoning effort choice, or nil for no override.
    @State private var reasoningEffort: String?
    /// The preset as the editor opened it, so saving sends only what changed.
    @State private var opened: PromptPreset?

    /// Models offered for the override: Auto followed by the real chat models,
    /// the same list the chat's model picker shows.
    private var modelOptions: [ModelType] {
        chatViewModel.selectableModels
    }

    private var selectedModel: ModelType? {
        model.flatMap { chatViewModel.findSelectableModel(id: $0) }
    }

    private var showsThinkingPicker: Bool {
        guard chatViewModel.canOverridePresetReasoning else { return false }
        guard let model else { return true }
        if model == AutoModel.id { return false }
        guard let selected = selectedModel else { return true }
        return !selected.isAuto && selected.supportsThinkingToggle
    }

    private var showsReasoningEffortPicker: Bool {
        guard chatViewModel.canOverridePresetReasoning else { return false }
        guard let model else { return true }
        if model == AutoModel.id { return false }
        guard let selected = selectedModel else { return true }
        return !selected.isAuto && selected.supportsReasoningEffort
    }

    private var isEditing: Bool {
        if case .edit = target { return true }
        return false
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("e.g. SQL Buddy", text: $name)
                } header: {
                    Text("Name")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))

                Section {
                    TextField("What does this prompt do?", text: $description)
                } header: {
                    Text("Short Description")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))

                Section {
                    Picker("Model", selection: $model) {
                        Text(Constants.PromptLibrary.noOverrideLabel).tag(String?.none)
                        ForEach(modelOptions) { option in
                            Text(option.displayName).tag(String?.some(option.id))
                        }
                    }
                    Picker("Web search", selection: $webSearchEnabled) {
                        Text(Constants.PromptLibrary.noOverrideLabel).tag(Bool?.none)
                        Text("On").tag(Bool?.some(true))
                        Text("Off").tag(Bool?.some(false))
                    }
                    if showsThinkingPicker {
                        Picker("Thinking", selection: $thinkingEnabled) {
                            Text(Constants.PromptLibrary.noOverrideLabel).tag(Bool?.none)
                            Text("On").tag(Bool?.some(true))
                            Text("Off").tag(Bool?.some(false))
                        }
                    }
                    if showsReasoningEffortPicker {
                        Picker("Reasoning effort", selection: $reasoningEffort) {
                            Text(Constants.PromptLibrary.noOverrideLabel).tag(String?.none)
                            ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                                Text(effort.displayLabel).tag(String?.some(effort.rawValue))
                            }
                        }
                        .disabled(thinkingEnabled == false)
                        .accessibilityHint(thinkingEnabled == false ? "Unavailable while thinking is off" : "")
                    }
                } header: {
                    Text("Chat Settings")
                } footer: {
                    Text("Applied to the chat when this prompt is selected. You can still change these afterwards.")
                        .font(.caption)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))

                Section {
                    TextEditor(text: $systemPrompt)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 220)
                        .accessibilityLabel("System prompt")
                } header: {
                    Text("System Prompt")
                } footer: {
                    Text("Placeholders supported: {USER_PREFERENCES}, {LANGUAGE}, {TIMEZONE}. The current time is always provided to the model automatically.")
                        .font(.caption)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))
            }
            .scrollContentBackground(.hidden)
            .background(Color.settingsBackground(for: colorScheme))
            .navigationTitle(isEditing ? "Edit Prompt" : "New Prompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .onAppear(perform: loadExisting)
            .onChange(of: model) { _, _ in
                if !showsThinkingPicker { thinkingEnabled = nil }
                if !showsReasoningEffortPicker { reasoningEffort = nil }
            }
            .onChange(of: thinkingEnabled) { _, enabled in
                if enabled == false { reasoningEffort = nil }
            }
        }
    }

    private func loadExisting() {
        guard case .edit(let presetId) = target,
              let preset = profileManager.promptPreset(for: presetId) else { return }
        opened = preset
        name = preset.name
        description = preset.description
        systemPrompt = stripSystemTags(preset.systemPrompt)
        model = preset.model
        webSearchEnabled = preset.webSearchEnabled
        thinkingEnabled = preset.thinkingEnabled
        reasoningEffort = preset.thinkingEnabled == false ? nil : preset.reasoningEffort
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let wrappedPrompt = ensureSystemTags(systemPrompt)
        guard !trimmedName.isEmpty, !wrappedPrompt.isEmpty else { return }

        let canOverrideReasoning = chatViewModel.canOverridePresetReasoning
        let modelChanged = opened.map { $0.model != model } ?? true
        let savedThinking: Bool? = if canOverrideReasoning {
            if !modelChanged && !showsThinkingPicker {
                opened?.thinkingEnabled
            } else {
                showsThinkingPicker ? thinkingEnabled : nil
            }
        } else {
            nil
        }
        let savedEffort: String? = if canOverrideReasoning {
            if !modelChanged && !showsReasoningEffortPicker {
                opened?.reasoningEffort
            } else if showsReasoningEffortPicker && (!showsThinkingPicker || savedThinking != false) {
                reasoningEffort
            } else {
                nil
            }
        } else {
            nil
        }

        switch target {
        case .create:
            profileManager.createPromptPreset(
                name: trimmedName,
                description: trimmedDescription,
                systemPrompt: wrappedPrompt,
                model: model,
                webSearchEnabled: webSearchEnabled,
                thinkingEnabled: savedThinking,
                reasoningEffort: savedEffort
            )
        case .edit(let presetId):
            var changes = PromptPresetChanges()
            if trimmedName != opened?.name.trimmingCharacters(in: .whitespacesAndNewlines) { changes.name = trimmedName }
            if trimmedDescription != opened?.description.trimmingCharacters(in: .whitespacesAndNewlines) { changes.description = trimmedDescription }
            if systemPrompt != opened.map({ stripSystemTags($0.systemPrompt) }) { changes.systemPrompt = wrappedPrompt }
            if opened.map({ $0.model != model }) ?? true { changes.model = .some(model) }
            if opened.map({ $0.webSearchEnabled != webSearchEnabled }) ?? true { changes.webSearchEnabled = .some(webSearchEnabled) }
            if canOverrideReasoning {
                if opened.map({ $0.thinkingEnabled != savedThinking }) ?? true { changes.thinkingEnabled = .some(savedThinking) }
                if opened.map({ $0.reasoningEffort != savedEffort }) ?? true { changes.reasoningEffort = .some(savedEffort) }
            }
            profileManager.updatePromptPreset(id: presetId, changes)
        }
        dismiss()
    }
}
