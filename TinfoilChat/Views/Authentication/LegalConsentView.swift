import SwiftUI
import TinfoilIcons

struct LegalConsentView: View {
    @Binding var isAccepted: Bool
    @Environment(\.accent) private var accent

    var body: some View {
        HStack(alignment: .top, spacing: Constants.Legal.consentSpacing) {
            Button {
                isAccepted.toggle()
            } label: {
                Image(tinfoil: isAccepted ? .boxCheck : .square)
                    .font(.system(size: Constants.Legal.checkboxSize))
                    .frame(
                        width: Constants.Legal.checkboxHitTargetSize,
                        height: Constants.Legal.checkboxHitTargetSize
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(accent.highlight)
            .accessibilityLabel(Constants.Legal.consentAccessibilityLabel)
            .accessibilityValue(isAccepted ? "Checked" : "Unchecked")
            .accessibilityAddTraits(isAccepted ? [.isToggle, .isSelected] : .isToggle)

            Text("I have read and agree to the [Terms of Service](\(Constants.Legal.termsOfServiceURL.absoluteString)) and [Privacy Policy](\(Constants.Legal.privacyPolicyURL.absoluteString)).")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .tint(accent.highlight)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: Constants.Legal.checkboxHitTargetSize, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
