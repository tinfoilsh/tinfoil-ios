import Foundation
import Testing
@testable import TinfoilChat

@MainActor
struct DevicePrivacyTests {
    @Test
    func lockRequiresAuthenticationAcrossLaunchesAndBackgrounds() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var replies: [@MainActor (Bool, Error?) -> Void] = []
        func makeLock() -> AppLock {
            AppLock(defaults: defaults) { _, _, finish in replies.append(finish) }
        }
        let lock = makeLock()
        #expect(!lock.locked && !lock.enabled)
        lock.setEnabled(true)
        replies.removeFirst()(false, nil)
        #expect(!makeLock().enabled)
        lock.setEnabled(true)
        replies.removeFirst()(true, nil)
        #expect(lock.enabled && !lock.locked)
        let restarted = makeLock()
        #expect(restarted.locked && !restarted.hasOpened)
        restarted.activate()
        restarted.activate()
        #expect(replies.count == 1)
        replies.removeFirst()(false, nil)
        restarted.activate()
        #expect(restarted.locked && replies.isEmpty)
        restarted.unlock()
        restarted.background()
        restarted.activate()
        replies.removeFirst()(true, nil)
        #expect(restarted.locked)
        replies.removeFirst()(true, nil)
        #expect(!restarted.locked && restarted.hasOpened)
        restarted.setEnabled(false)
        restarted.background()
        replies.removeFirst()(true, nil)
        #expect(restarted.locked && makeLock().enabled)
        restarted.activate()
        replies.removeFirst()(true, nil)
        restarted.setEnabled(false)
        replies.removeFirst()(true, nil)
        #expect(!makeLock().enabled)
    }

    @Test
    func blockedShortcutsNeverReachTheChatQueue() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: Constants.StorageKeys.Settings.blockAppIntents)
        let before = AppIntentCoordinator.shared.pendingActions
        #expect(throws: ShortcutPrivacyError.blocked) {
            try runShortcut(.askQuestion("Private question"), defaults: defaults)
        }
        #expect(AppIntentCoordinator.shared.pendingActions == before)
    }
}
