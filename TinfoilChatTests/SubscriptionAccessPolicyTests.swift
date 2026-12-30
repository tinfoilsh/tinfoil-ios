import ClerkKit
import Foundation
import Testing
@testable import TinfoilChat

@Suite("Subscription access policy")
struct SubscriptionAccessPolicyTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("allows renewable statuses without an expiration", arguments: ["active", "trialing"])
    func eligibleStatusWithoutExpiration(status: String) {
        #expect(SubscriptionAccessPolicy.isActive(status: status, expiresAt: nil, now: now))
    }

    @Test("requires a future expiration for canceled status")
    func canceledStatusExpiration() {
        #expect(!SubscriptionAccessPolicy.isActive(status: "canceled", expiresAt: nil, now: now))
        #expect(SubscriptionAccessPolicy.isActive(
            status: "canceled",
            expiresAt: "2027-01-15T08:00:01Z",
            now: now
        ))
    }

    @Test("applies expiration to every eligible status", arguments: ["active", "trialing", "canceled"])
    func eligibleStatusExpiration(status: String) {
        #expect(SubscriptionAccessPolicy.isActive(
            status: status,
            expiresAt: "2027-01-15T08:00:01Z",
            now: now
        ))
        #expect(!SubscriptionAccessPolicy.isActive(
            status: status,
            expiresAt: "2027-01-15T07:59:59Z",
            now: now
        ))
    }

    @Test("rejects ineligible statuses", arguments: ["past_due", "expired", "paused", ""])
    func ineligibleStatus(status: String) {
        #expect(!SubscriptionAccessPolicy.isActive(status: status, expiresAt: nil, now: now))
    }

    @Test("rejects malformed expiration")
    func malformedExpiration() {
        #expect(!SubscriptionAccessPolicy.isActive(status: "active", expiresAt: "tomorrow", now: now))
    }

    @Test("missing status is inactive")
    func missingStatus() {
        #expect(!SubscriptionAccessPolicy.isActive(status: nil, expiresAt: nil, now: now))
    }

    @Test("schedules only future expirations")
    func scheduledExpiration() {
        let futureExpiration = Date(timeIntervalSince1970: 1_800_000_001)
        #expect(SubscriptionAccessPolicy.scheduledExpiration(
            status: "active",
            expiresAt: "2027-01-15T08:00:01Z",
            now: now
        ) == futureExpiration)
        #expect(SubscriptionAccessPolicy.scheduledExpiration(
            status: "active",
            expiresAt: "2027-01-15T07:59:59Z",
            now: now
        ) == nil)
        #expect(SubscriptionAccessPolicy.scheduledExpiration(
            status: "trialing",
            expiresAt: nil,
            now: now
        ) == nil)
        #expect(SubscriptionAccessPolicy.scheduledExpiration(
            status: nil,
            expiresAt: "2027-01-15T08:00:01Z",
            now: now
        ) == nil)
    }

    @Test("opens Google Play for Play Store RevenueCat subscriptions")
    func managePlayStoreSubscriptionURL() {
        let metadata: JSON = [
            "chat_subscription_source": "ios_revenuecat",
            "chat_subscription_store": "play_store",
        ]
        #expect(
            SubscriptionAccessPolicy.manageSubscriptionURL(for: metadata)
                == Constants.Subscription.playStoreSubscriptionsURL
        )
    }

    @Test("opens App Store for App Store, missing, null, or other RevenueCat store values")
    func manageAppStoreSubscriptionURL() {
        let cases: [JSON] = [
            [
                "chat_subscription_source": "ios_revenuecat",
                "chat_subscription_store": "app_store",
            ],
            [
                "chat_subscription_source": "ios_revenuecat",
            ],
            [
                "chat_subscription_source": "ios_revenuecat",
                "chat_subscription_store": .null,
            ],
            [
                "chat_subscription_source": "ios_revenuecat",
                "chat_subscription_store": "amazon",
            ],
        ]
        for metadata in cases {
            #expect(
                SubscriptionAccessPolicy.manageSubscriptionURL(for: metadata)
                    == Constants.Subscription.appStoreSubscriptionsURL
            )
        }
    }

    @Test("opens dashboard for non-RevenueCat or missing subscription sources")
    func manageDashboardSubscriptionURL() {
        let cases: [JSON?] = [
            nil,
            [:],
            ["chat_subscription_source": "stripe"],
            ["chat_subscription_source": "backoffice"],
            [
                "chat_subscription_source": "stripe",
                "chat_subscription_store": "play_store",
            ],
            ["chat_subscription_source": .null],
            ["chat_subscription_source": .number(1)],
        ]
        for metadata in cases {
            #expect(
                SubscriptionAccessPolicy.manageSubscriptionURL(for: metadata)
                    == Constants.Subscription.dashboardURL
            )
        }
    }
}
