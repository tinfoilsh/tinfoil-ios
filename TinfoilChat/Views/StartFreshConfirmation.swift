import SwiftUI

/// The two confirmations a start fresh needs, one after the other. Both are
/// steps of one sheet, so the second never waits for the first to leave the
/// screen, and the start fresh begins only once the sheet is gone.
struct StartFreshConfirmation: Equatable {
    enum Step {
        case first
        case final

        var title: String {
            switch self {
            case .first: return "Start Fresh?"
            case .final: return "This Can't Be Undone"
            }
        }

        var message: String {
            switch self {
            case .first:
                return "This permanently deletes everything your account keeps in the cloud, on every device: your chats and their files, projects, settings, connectors, and shared links. Chats kept only on this device stay."
            case .final:
                return "Everything in the cloud will be deleted for good, and your other devices will need the new key to sync again. If you have your existing key on another device, go back and use it instead."
            }
        }
    }

    /// Dismissing the sheet at either step confirms nothing.
    var isPresented = false
    private(set) var step: Step = .first
    private var confirmed = false

    mutating func ask() {
        step = .first
        confirmed = false
        isPresented = true
    }

    /// Confirms the step shown: the first leads to the final one, which
    /// closes the sheet.
    mutating func confirm() {
        guard isPresented else { return }
        switch step {
        case .first:
            step = .final
        case .final:
            confirmed = true
            isPresented = false
        }
    }

    mutating func cancel() {
        isPresented = false
    }

    /// Whether both steps were confirmed, as the sheet is gone. It answers
    /// once for each time the user is asked.
    mutating func takeConfirmation() -> Bool {
        defer { confirmed = false }
        return confirmed
    }
}

extension View {
    /// Asks for both confirmations as `confirmation` is asked, and calls
    /// `onConfirm` only once the user gave both.
    func startFreshConfirmation(_ confirmation: Binding<StartFreshConfirmation>, onConfirm: @escaping () -> Void) -> some View {
        sheet(isPresented: confirmation.isPresented, onDismiss: {
            if confirmation.wrappedValue.takeConfirmation() { onConfirm() }
        }) {
            StartFreshConfirmationSheet(confirmation: confirmation)
        }
    }
}

private struct StartFreshConfirmationSheet: View {
    @Binding var confirmation: StartFreshConfirmation

    private enum Layout {
        static let sheetHeight: CGFloat = 360
        static let cornerRadius: CGFloat = 12
        static let borderOpacity = 0.3
    }

    var body: some View {
        VStack(spacing: 20) {
            Text(confirmation.step.title)
                .font(.title2)
                .fontWeight(.bold)
                .accessibilityAddTraits(.isHeader)

            Text(confirmation.step.message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()

            // Going back takes the place of the button that led here, so a
            // double tap on it never confirms the final step.
            VStack(spacing: 12) {
                switch confirmation.step {
                case .first:
                    button("Continue", role: .destructive) { confirmation.confirm() }
                    button("Go Back", role: .cancel) { confirmation.cancel() }
                case .final:
                    button("Go Back", role: .cancel) { confirmation.cancel() }
                    button("Delete and start fresh", role: .destructive) { confirmation.confirm() }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 28)
        .scrollsWhenShort()
        .presentationDetents([.height(Layout.sheetHeight)])
        .presentationDragIndicator(.visible)
    }

    private func button(_ title: String, role: ButtonRole, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.medium)
                .foregroundColor(role == .destructive ? .red : .primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: Layout.cornerRadius)
                        .strokeBorder(Color.secondary.opacity(Layout.borderOpacity), lineWidth: 1)
                )
        }
    }
}
