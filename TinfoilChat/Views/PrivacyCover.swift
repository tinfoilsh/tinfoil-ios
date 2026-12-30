//
//  PrivacyCover.swift
//  TinfoilChat
//
//  Keeps chats and keys off the screen when the app is not in use: the
//  app switcher and the snapshot iOS takes as the app leaves show a cover,
//  and key views are hidden while the screen is recorded or shared.
//

import SwiftUI
import Combine
import TinfoilIcons
import UIKit

/// Covers each window scene, sheets included, while it is not active.
@MainActor
final class PrivacyCover {
    static let shared = PrivacyCover()

    private var windows: [ObjectIdentifier: UIWindow] = [:]
    private var previousKeys: [ObjectIdentifier: UIWindow] = [:]
    private var unlock: AnyCancellable?
    private var observers: [NSObjectProtocol] = []

    private init() {}

    func install() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        unlock = AppLock.shared.$locked.removeDuplicates().dropFirst().sink { [weak self] locked in
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes where scene.activationState == .foregroundActive {
                self?.update(scene, locked: locked)
            }
        }
        observers = [
            center.addObserver(forName: UIScene.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] notification in
                let scene = notification.object as? UIWindowScene
                MainActor.assumeIsolated {
                    if let scene, AppLock.shared.locked || Self.hidesCapture(scene) {
                        self?.cover(scene, secure: true)
                    }
                }
            },
            center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main) { notification in
                guard notification.object is UIWindowScene else { return }
                MainActor.assumeIsolated { AppLock.shared.background() }
            },
            center.addObserver(forName: UIScene.willDeactivateNotification, object: nil, queue: .main) { [weak self] notification in
                let scene = notification.object as? UIWindowScene
                MainActor.assumeIsolated { self?.cover(scene) }
            },
            center.addObserver(forName: UIScene.didActivateNotification, object: nil, queue: .main) { [weak self] notification in
                let scene = notification.object as? UIWindowScene
                MainActor.assumeIsolated {
                    if let scene { self?.update(scene, locked: AppLock.shared.locked) }
                }
            },
            center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] notification in
                let scene = notification.object as? UIWindowScene
                MainActor.assumeIsolated { self?.release(scene) }
            },
        ]
    }

    private static func hidesCapture(_ scene: UIWindowScene) -> Bool {
        UserDefaults.standard.bool(forKey: Constants.StorageKeys.Settings.hideDuringCapture)
            && scene.traitCollection.sceneCaptureState == .active
    }

    func observeCapture(in scene: UIWindowScene) {
        scene.registerForTraitChanges([UITraitSceneCaptureState.self]) { [weak self] (scene: UIWindowScene, _: UITraitCollection) in
            self?.update(scene, locked: AppLock.shared.locked)
        }
    }

    func captureSettingChanged() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            update(scene, locked: AppLock.shared.locked)
        }
    }

    private func update(_ scene: UIWindowScene, locked: Bool) {
        guard scene.activationState == .foregroundActive else { return }
        if Self.hidesCapture(scene) {
            cover(scene, secure: true)
        } else if locked {
            cover(scene, secure: true)
            AppLock.shared.activate()
        } else {
            uncover(scene)
        }
    }

    private func cover(_ scene: UIWindowScene?, secure: Bool = false) {
        guard let scene else { return }
        let window = windows[ObjectIdentifier(scene)] ?? makeWindow(for: scene)
        window.isHidden = false
        if secure && !window.isKeyWindow {
            if let key = scene.keyWindow {
                previousKeys[ObjectIdentifier(scene)] = key
                key.endEditing(true)
            }
            window.makeKey()
        }
    }

    private func uncover(_ scene: UIWindowScene?) {
        guard let scene else { return }
        windows[ObjectIdentifier(scene)]?.isHidden = true
        previousKeys.removeValue(forKey: ObjectIdentifier(scene))?.makeKey()
    }

    private func release(_ scene: UIWindowScene?) {
        guard let scene else { return }
        windows[ObjectIdentifier(scene)]?.isHidden = true
        windows[ObjectIdentifier(scene)] = nil
        previousKeys[ObjectIdentifier(scene)] = nil
    }

    private func makeWindow(for scene: UIWindowScene) -> UIWindow {
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: PrivacyCoverView())
        window.accessibilityViewIsModal = true
        windows[ObjectIdentifier(scene)] = window
        return window
    }
}

/// The app's logo on its launch background.
struct PrivacyCoverView: View {
    @ObservedObject var lock = AppLock.shared
    @Environment(\.isSceneCaptured) private var captured
    @AppStorage(Constants.StorageKeys.Settings.hideDuringCapture) private var hideDuringCapture = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            (colorScheme == .dark ? Color.backgroundPrimary : Color.white)
                .ignoresSafeArea()
            VStack {
                Image(colorScheme == .dark ? "logo-white" : "logo-dark")
                    .resizable()
                    .scaledToFit()
                    .frame(height: Constants.Privacy.coverLogoHeight)
                    .accessibilityHidden(true)
                if captured && hideDuringCapture {
                    Text("Stop recording or sharing your screen to see Tinfoil.")
                        .multilineTextAlignment(.center)
                } else if lock.locked {
                    if let failure = lock.failure {
                        Text(failure).multilineTextAlignment(.center)
                    }
                    Button(Constants.Privacy.unlockReason, action: lock.unlock)
                        .buttonStyle(.borderedProminent)
                        .tint(colorScheme == .dark ? .white : .black)
                        .foregroundStyle(lock.authenticating ? Color.secondary : (colorScheme == .dark ? .black : .white))
                        .disabled(lock.authenticating)
                        .padding(.top)
                }
            }
            .padding()
        }
    }
}

/// Hides the content behind a placeholder while the screen is recorded,
/// mirrored or shared.
private struct ConcealedWhileCaptured: ViewModifier {
    @State private var captured = Self.screenCaptured

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(captured)
            .overlay {
                if captured {
                    Label(Constants.Privacy.concealedLabel, tinfoil: .eyeSlash)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(Constants.Privacy.concealedLabelMinimumScale)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(UIColor.secondarySystemBackground))
                        .accessibilityLabel(Constants.Privacy.concealedAccessibilityLabel)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
                captured = Self.screenCaptured
            }
    }

    private static var screenCaptured: Bool {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .contains { $0.isCaptured }
    }
}

extension View {
    /// Hides a key or other secret while the screen is recorded or shared.
    func concealedWhileCaptured() -> some View {
        modifier(ConcealedWhileCaptured())
    }
}
