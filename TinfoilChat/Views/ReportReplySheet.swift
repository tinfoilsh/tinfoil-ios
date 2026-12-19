import SwiftUI
import TinfoilIcons

/// Where a reply is reported: a reason, an optional note, and whether to
/// include the reply's text, which stays out unless the user turns it on.
/// The sheet stays open until Tinfoil stores the report, and closes unsent
/// once the account it was opened under changes.
struct ReportReplySheet: View {
    @ObservedObject var form: ReplyReportForm
    let onSent: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var noteMinHeight = Constants.ReplyReports.noteMinHeight
    @State private var showsFailure = false

    private var failure: ReplyReportFailure? {
        if case .failed(let failure) = form.phase { return failure }
        return nil
    }

    private var isSending: Bool {
        form.phase == .sending
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Tell Tinfoil what's wrong with this reply. Reports help us improve how models answer.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))

                Section {
                    Picker("Reason", selection: $form.reason) {
                        ForEach(ReplyReportReason.allCases) { reason in
                            Text(reason.label).tag(ReplyReportReason?.some(reason))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Reason")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))

                Section {
                    TextEditor(text: $form.note)
                        .frame(minHeight: noteMinHeight)
                        .overlay(alignment: .topLeading) {
                            if form.note.isEmpty {
                                Text("What was wrong?")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("Add details (optional)")
                } header: {
                    Text("Add details (optional)")
                } footer: {
                    Text("\(form.note.utf16.count)/\(Constants.ReplyReports.noteMaxLength)")
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))

                Section {
                    if form.offersReplyText {
                        Toggle("Include the reply's text", isOn: $form.includesReplyText)
                    }
                } footer: {
                    Text(form.includesReplyText
                        ? "The reply's text leaves end-to-end encryption and is sent to Tinfoil with your report, where Tinfoil staff can read it. Your question and the rest of the chat are never sent."
                        : "Without the text, Tinfoil sees only your reason, your note, the day of the reply, the model and this app's version. The chat stays end-to-end encrypted.")
                }
                .listRowBackground(Color.cardSurface(for: colorScheme))

                Section {
                } footer: {
                    Text(form.signedIn
                        ? "Reports go to Tinfoil, linked to your account. Tinfoil deletes them after 90 days, or sooner if you delete your account."
                        : "Reports go to Tinfoil, not linked to any account. Tinfoil deletes them after 90 days.")
                }
            }
            .disabled(isSending)
            .scrollContentBackground(.hidden)
            .background(Color.settingsBackground(for: colorScheme))
            .navigationTitle(Constants.ReplyReports.actionLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancel") { form.close() }
                        .disabled(isSending)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if isSending {
                        ProgressView()
                            .accessibilityLabel("Sending report")
                    } else {
                        Button(failure == nil ? "Send report" : "Try again") {
                            Task { await form.send() }
                        }
                        .fontWeight(.semibold)
                        .disabled(!form.canSend)
                    }
                }
            }
            .alert(failure?.message ?? "", isPresented: $showsFailure) {
                Button("OK", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(isSending)
        .onChange(of: form.phase) { _, phase in
            switch phase {
            case .failed:
                showsFailure = true
            case .sent:
                onSent()
                dismiss()
            case .closed:
                dismiss()
            case .editing, .sending:
                break
            }
        }
        .onDisappear { form.close() }
    }
}

/// Thanks the user, above the composer, once Tinfoil stored their report.
struct ReplyReportSentNotice: View {
    let isDarkMode: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(Constants.ReplyReports.sentMessage)
                .font(.system(size: 14))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(tinfoil: .xmark)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle().inset(by: -12))
            }
            .accessibilityLabel(Constants.ReplyReports.dismissLabel)
        }
        .padding(.leading, 12)
        .padding([.vertical, .trailing], 8)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.chatSurface(isDarkMode: isDarkMode))
        )
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityAnnouncer.announce(Constants.ReplyReports.sentMessage) }
    }
}
