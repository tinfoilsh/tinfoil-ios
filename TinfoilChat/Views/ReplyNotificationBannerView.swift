//
//  ReplyNotificationBannerView.swift
//  TinfoilChat
//
//  Copyright © 2026 Tinfoil. All rights reserved.
//

import SwiftUI
import TinfoilIcons

/// Offers, above the composer, to notify the user once the reply streaming
/// is ready, so they can leave the app. Mirrors the web app's
/// StreamNotifyBanner.
struct ReplyNotificationBannerView: View {
    @ObservedObject var offer: ReplyNotificationOffer
    let isDarkMode: Bool
    let onNotify: () -> Void
    let onNotifyAlways: () -> Void
    @Environment(\.accent) private var accent

    private var message: String? {
        switch offer.banner {
        case .hidden: return nil
        case .offer, .enabling: return Constants.ReplyNotifications.offerMessage
        case .confirmed: return Constants.ReplyNotifications.confirmedMessage
        case .offerAlways: return Constants.ReplyNotifications.offerAlwaysMessage
        case .unconfirmed: return Constants.ReplyNotifications.unconfirmedMessage
        case .failed: return Constants.ReplyNotifications.failedMessage
        }
    }

    var body: some View {
        if let message {
            HStack(spacing: 8) {
                Text(message)
                    .font(.system(size: 14))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if offer.banner == .offer || offer.banner == .enabling {
                    Button(offer.banner == .enabling ? Constants.ReplyNotifications.enablingLabel : Constants.ReplyNotifications.notifyLabel, action: onNotify)
                        .font(.system(size: 14, weight: .medium))
                        .buttonStyle(.borderedProminent)
                        .tint(accent.primary)
                        .foregroundStyle(accent.primaryForeground)
                        .controlSize(.small)
                        .disabled(offer.banner == .enabling)
                }
                if offer.banner == .offerAlways {
                    Button(Constants.ReplyNotifications.notifyAlwaysLabel, action: onNotifyAlways)
                        .font(.system(size: 14, weight: .medium))
                        .buttonStyle(.borderedProminent)
                        .tint(accent.primary)
                        .foregroundStyle(accent.primaryForeground)
                        .controlSize(.small)
                }
                Button(action: offer.dismiss) {
                    Image(tinfoil: .xmark)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle().inset(by: -12))
                }
                .accessibilityLabel(Constants.ReplyNotifications.dismissLabel)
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
            .transition(.opacity)
            .onChange(of: message, initial: true) { _, message in
                AccessibilityAnnouncer.announce(message)
            }
        }
    }
}
