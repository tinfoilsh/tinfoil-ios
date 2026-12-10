//
//  UpdateRequiredView.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.

import SwiftUI

/// View displayed when the app version is below the minimum supported version
struct UpdateRequiredView: View {
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accent) private var accent
    
    private let appStoreURL = "https://apps.apple.com/app/tinfoil/id6745201750"
    
    var body: some View {
        ZStack {
            // Background
            (colorScheme == .dark ? Color.backgroundPrimary : Color.white)
                .ignoresSafeArea()
            
            VStack(spacing: 32) {
                Spacer()
                
                // Logo
                Image(colorScheme == .dark ? "logo-white" : "logo-dark")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 60)
                
                VStack(spacing: 24) {
                    // Title
                    Text("Update Required")
                        .font(.title)
                        .fontWeight(.bold)
                        .foregroundColor(.primary)
                        .multilineTextAlignment(.center)
                    
                    // Description
                    BalancedTextLayout {
                        Text("A new version of Tinfoil is required to continue. Please update to the latest version from the App Store.")
                            .font(.body)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 16)
                    
                    // Version info
                    VStack(spacing: 8) {
                        Text("Current Version: \(AppConfig.shared.currentAppVersion)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if let required = AppConfig.shared.requiredAppVersion {
                            Text("Required Version: \(required)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                
                // Update button
                Button(action: openAppStore) {
                    Text("Update Now")
                        .font(.headline)
                        .fontWeight(.semibold)
                        .foregroundColor(accent.primaryForeground)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(accent.primary)
                        .cornerRadius(12)
                }
                .padding(.horizontal, 32)
                
                Spacer()
            }
            .scrollsWhenShort()
        }
    }
    
    private func openAppStore() {
        if let url = URL(string: appStoreURL) {
            UIApplication.shared.open(url)
        }
    }
}

#Preview {
    UpdateRequiredView()
}
