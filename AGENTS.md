# Chat Service Protocol

The chat harness's wire types come from `harness-protocol/openapi.yaml` through the generated `TinfoilChat/Services/Harness/Protocol/`; `HarnessProtocol.swift` only names them. Never hand-write a harness response, record or event type, or edit the generated files: run `scripts/sync-harness-protocol.sh <harness checkout>` to copy the protocol and its recorded runs from the harness and generate the types again. Every request to the harness goes through `HarnessClient`, which verifies the enclave and seals each body to it. A harness error with a code this client has no handling for is handled by its `action`; every error this client creates names one too.

# Harness-Owned Configuration

Anything shared across chat clients that can be configured or served by the harness — such as the system prompt, models, voices, presets, the connector catalog, limits, defaults, and feature flags — must come from the harness rather than being hardcoded or bundled in this client.

# Error Handling

Do not add fallbacks. When required data is unavailable, show a clear error and offer a retry when useful. Never silently substitute stale data or hardcoded defaults.

Keep shared state and business rules on the server. Use client state for presentation and pending actions only. A disabled button or cached result cannot guarantee uniqueness: the server must handle concurrent writes and retries after a lost response.

# Feature Announcements

Record whether a signed-in user has seen a feature announcement or popup in Clerk `unsafeMetadata`, never in `publicMetadata`, the harness profile, or `UserDefaults`. Share the same snake_case boolean key across web, iOS, and Android (`has_seen_<feature>_announcement`), defined as a named constant in `Constants`.

Write only that key with `user.updateMetadata(unsafeMetadata: .object([key: .bool(true)]))` so Clerk merges it without clobbering sibling metadata from other devices; never spread or replace the full `unsafeMetadata` dictionary.

Track in-session display and unsaved state per user ID (following `ConnectorsAnnouncement` in `AuthManager`) so opening another chat before Clerk refreshes does not show the popup twice, and retry a failed save on the next eligible chat without re-showing it. Guard async metadata saves against account, session, and lifecycle-generation changes.

Gate announcements on the feature being offered and available for the active session, a signed-in user matching the active account, and an eligible blank chat. Never stack a feature popup over onboarding, passkey or cloud-sync setup, or another presented sheet or alert.
