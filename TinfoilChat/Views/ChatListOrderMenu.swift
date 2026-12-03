import SwiftUI
import TinfoilIcons

/// A small button in a chat list's header that picks the order every chat
/// list shows its chats in.
struct ChatListOrderMenu: View {
    @Binding var order: ChatListOrder

    var body: some View {
        Menu {
            Picker("Sort chats", selection: $order) {
                ForEach(ChatListOrder.allCases, id: \.self) { order in
                    Text(order.label).tag(order)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(tinfoil: .chevronUpDown)
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(width: Constants.UI.chatListOrderHitTargetSize, height: Constants.UI.chatListOrderHitTargetSize)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Sort chats")
        .accessibilityValue(order.label)
    }
}
