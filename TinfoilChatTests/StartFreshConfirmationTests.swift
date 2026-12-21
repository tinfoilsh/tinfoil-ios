import Combine
import SwiftUI
import Testing
@testable import TinfoilChat

/// A start fresh deletes the account's cloud data, so it begins only once
/// the user confirmed it twice.
@Suite("Confirming a start fresh")
struct StartFreshConfirmationTests {
    @Test func theFirstConfirmationAloneStartsNothing() {
        var confirmation = StartFreshConfirmation()
        confirmation.ask()
        confirmation.confirm()

        #expect(confirmation.isPresented)
        #expect(confirmation.step == .final)
        // Swiping the sheet away closes it without a cancel.
        confirmation.isPresented = false
        #expect(take(&confirmation) == false)
    }

    @Test func bothConfirmationsStartItOnce() {
        var confirmation = StartFreshConfirmation()
        confirmation.ask()
        confirmation.confirm()
        confirmation.confirm()

        #expect(!confirmation.isPresented)
        #expect(take(&confirmation) == true)
        #expect(take(&confirmation) == false)
    }

    @Test(arguments: [0, 1])
    func goingBackAtEitherStepStartsNothingAndAsksForBothAgain(confirmed: Int) {
        var confirmation = StartFreshConfirmation()
        confirmation.ask()
        for _ in 0..<confirmed { confirmation.confirm() }
        confirmation.cancel()

        #expect(!confirmation.isPresented)
        #expect(take(&confirmation) == false)
        confirmation.ask()
        #expect(confirmation.step == .first)
        confirmation.confirm()
        #expect(take(&confirmation) == false)
    }

    /// The sheet as a view shows it: the start fresh begins as the sheet
    /// goes after the second confirmation, and not after the first.
    @MainActor
    @Test(.timeLimit(.minutes(1)))
    func theSheetStartsItOnlyOnceBothStepsAreConfirmedAndItIsGone() async throws {
        let model = AskingModel()
        let host = UIHostingController(rootView: AskingView(model: model))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        model.confirmation.ask()
        try await until { host.presentedViewController != nil }
        model.confirmation.confirm()
        host.dismiss(animated: false)
        try await until { host.presentedViewController == nil && !model.confirmation.isPresented }
        #expect(model.started == 0)

        model.confirmation.ask()
        try await until { host.presentedViewController != nil }
        model.confirmation.confirm()
        #expect(model.started == 0)
        model.confirmation.confirm()
        try await until { model.started > 0 }
        #expect(model.started == 1)
        #expect(host.presentedViewController == nil)
    }

    @MainActor
    private func until(_ shown: () -> Bool) async throws {
        while !shown() { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// What the sheet asks as it goes.
    private func take(_ confirmation: inout StartFreshConfirmation) -> Bool {
        confirmation.takeConfirmation()
    }
}

@MainActor
private final class AskingModel: ObservableObject {
    @Published var confirmation = StartFreshConfirmation()
    var started = 0
}

private struct AskingView: View {
    @ObservedObject var model: AskingModel

    var body: some View {
        Color.clear.startFreshConfirmation($model.confirmation) { model.started += 1 }
    }
}
