//
//  URLFetchRow.swift
//  TinfoilChat
//
//  Created on 13/03/26.
//  Copyright © 2026 Tinfoil. All rights reserved.

import SwiftUI
import TinfoilIcons

/// A single link read inside an open link-read step
struct URLFetchRow: View {
    let fetch: URLFetchState
    let isDarkMode: Bool
    @Environment(\.accent) private var accent

    private var displayHost: String {
        guard let urlObj = URL(string: fetch.url),
              let host = urlObj.host else { return fetch.url }
        return host.replacingOccurrences(of: "www.", with: "")
    }

    var body: some View {
        Button(action: openURL) {
            HStack(spacing: 10) {
                FaviconView(url: fetch.url, isDarkMode: isDarkMode)
                    .opacity(fetch.status == .failed || fetch.status == .blocked ? 0.4 : 1.0)

                VStack(alignment: .leading, spacing: 2) {
                    Text(displayHost)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(isDarkMode ? .white : .black.opacity(0.85))
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        if let icon = statusIcon {
                            Image(tinfoil: icon)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(statusColor)
                        }
                        Text(statusLabel)
                            .font(.system(size: 12))
                            .foregroundColor(statusColor)
                    }
                }

                Spacer()

                if fetch.status == .completed {
                    Image(tinfoil: .arrowUpRight)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(isDarkMode ? .white.opacity(0.4) : .black.opacity(0.4))
                }
            }
            .padding(.vertical, Constants.UI.WorkSteps.linkRowPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(fetch.status != .completed)
    }

    private var statusIcon: TinfoilIcon? {
        switch fetch.status {
        case .fetching:
            return nil
        case .completed:
            switch fetch.injectionCheck {
            case .passed: return .checkmark
            case .unchecked, .partial: return .warning
            default: return nil
            }
        case .blocked:
            return .xmarkCircle
        case .failed:
            return fetch.injectionCheck == .unavailable ? .warning : nil
        }
    }

    private var statusLabel: String {
        switch fetch.status {
        case .fetching: return "Reading..."
        case .completed:
            switch fetch.injectionCheck {
            case .passed: return "No prompt injection detected"
            case .unchecked, .partial: return "Read · Content not checked"
            default: return "Read"
            }
        case .failed:
            return fetch.injectionCheck == .unavailable ? "Check unavailable · Results discarded" : "Failed"
        case .blocked:
            return "Prompt injection detected"
        }
    }

    private var statusColor: Color {
        switch fetch.status {
        case .fetching:
            return isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5)
        case .completed:
            if fetch.injectionCheck == .unchecked || fetch.injectionCheck == .partial {
                return accent.highlight
            }
            return isDarkMode ? .white.opacity(0.5) : .black.opacity(0.5)
        case .failed, .blocked:
            return .red.opacity(0.7)
        }
    }

    private func openURL() {
        LinkOpener.open(fetch.url)
    }
}
