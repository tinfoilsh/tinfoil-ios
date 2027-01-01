//
//  Constants.swift
//  TinfoilChat
//
//  Created on 04/10/25.
//  Copyright © 2025 Tinfoil. All rights reserved.

import Foundation
import TinfoilIcons
import TinfoilPasskeyKit

/// Application-wide constants
enum Constants {
    enum Avatar {
        static let primaryColorHex = "004444"
        static let secondaryColorHex = "F9F8F6"
    }

    enum Clerk {
        static let publishableKey = "pk_live_Y2xlcmsudGluZm9pbC5zaCQ"
        static let identifierNotFoundErrorCode = "form_identifier_not_found"
        static let invalidStrategyErrorCode = "strategy_for_user_invalid"
        static let enterpriseSSOSignUpConnectionMissingErrorCode = "enterprise_sso_sign_up_connection_missing"
        static let ssoUnavailableErrorCodes: Set<String> = [
            identifierNotFoundErrorCode,
            invalidStrategyErrorCode,
            enterpriseSSOSignUpConnectionMissingErrorCode,
        ]
        static let ssoUnavailableMessage = "Single sign-on is not set up for this email address."
        static let ssoRequiredMessage = "Your organization requires single sign-on. Choose Continue with SSO."
        static let ssoPasswordResetMessage = "Your organization requires single sign-on, so this account has no password to reset. Choose Continue with SSO."
        static let workEmailRequiredMessage = "Enter your work email to continue with SSO."
        static let passwordUnavailableMessage = "This account does not sign in with a password. Continue with Google, Apple or SSO instead."
    }

    enum Security {
        static let totpCodeLength = 6
        static let asciiDigits = Set("0123456789")
        static let backupCodesFilename = "tinfoil-backup-codes.txt"
        static let backupCodesTitle = "Tinfoil backup codes"
        static let qrCodeCorrectionLevel = "M"
        static let reverificationRequiredErrorCode = "session_reverification_required"
        static let reverificationMetadataKey = "reverification"
        static let reverificationLevelMetadataKeyPath = "reverification.level"
        static let multiFactorReverificationTypes = Set(["strict_mfa"])
        static let secondFactorReverificationTypes = Set(["strict", "moderate", "lax"])
        static let errorMessage = "Could not update multi-factor authentication. Please try again."
    }

    enum Config {
        static let configURL = URL(string: "https://api.tinfoil.sh/api/config/mobile")!

        enum ErrorDomain {
            static let domain = "Tinfoil"
            static let configNotFoundCode = 1
        }
    }

    enum UI {
        static let scrollToBottomButtonSize: CGFloat = 27
        static let scrollToBottomThreshold: CGFloat = 150
        /// The row above a chat's messages that loads those before them.
        static let earlierMessagesHeaderHeight: CGFloat = 44
        /// The space kept between the line typed in a field of a message and
        /// the edge of the messages, as they scroll to show it.
        static let typedLineScrollMargin: CGFloat = 20
        static let tableMaximumColumnWidthRatio: CGFloat = 0.5
        static let tableCellHorizontalPadding: CGFloat = 12
        static let tableDividerThickness: CGFloat = 1
        static let streamingIndicatorSize: CGFloat = 10
        static let streamingIndicatorCornerRadius: CGFloat = 3
        static let streamingIndicatorIconColumnWidth: CGFloat = 16
        static let initFailedContentSpacing: CGFloat = 24
        static let initFailedIconSize: CGFloat = 72
        /// The space between the loading screen's logo and the spinner below it.
        static let loadingSpinnerSpacing: CGFloat = 24
        static let loadingSpinnerScale: CGFloat = 1.2
        static let actionButtonCornerRadius: CGFloat = 6
        /// A disabled filled button draws its label in the secondary color on
        /// the secondary color at this opacity.
        static let disabledButtonFillOpacity = 0.2
        static let regularWidthInputBottomPadding: CGFloat = 16
        /// The widest the message input grows; on a wider chat it is centered.
        static let composerMaxWidth: CGFloat = 600
        /// The widest a chat's messages grow; on a wider chat they are
        /// centered, so lines stay short enough to read.
        static let messageColumnMaxWidth: CGFloat = 700
        /// The space between a chat's messages and the sides of a narrower chat.
        static let messageRowHorizontalPadding: CGFloat = 8
        static let composerActionSpacing: CGFloat = 4
        static let modelSelectorLayoutPriority: Double = 1
        static let chatTitleActionHitTargetSize: CGFloat = 44
        /// The sort button in a chat list's header.
        static let chatListOrderHitTargetSize: CGFloat = 44

        /// A user's message bubble, which hugs its text against the
        /// trailing edge of its row.
        enum UserBubble {
            static let minimumWidth: CGFloat = 60
            /// The widest a bubble grows, as a share of the row it sits in.
            static let maximumWidthFraction: CGFloat = 0.92
        }

        enum TextureGrid {
            static let spacing: CGFloat = 16
            static let lineWidth: CGFloat = 1
            static let opacity = 0.04
            static let tintedOpacity = 0.10
        }

        enum AutoIntelligenceSlider {
            static let popoverWidth: CGFloat = 280
            static let popoverPadding: CGFloat = 16
            static let popoverSpacing: CGFloat = 12
            static let trackHeight: CGFloat = 32
            static let thumbDiameter: CGFloat = 28
            static let dotDiameter: CGFloat = 6
        }

        enum VerificationCenter {
            static let drawerCornerRadius: CGFloat = 12
            static let drawerBorderWidth: CGFloat = 1
            static let drawerDarkBackgroundOpacity = 0.35
            static let drawerDarkBorderOpacity = 0.18
            static let drawerLightBorderOpacity = 0.1
            static let drawerContentSpacing: CGFloat = 16
            static let drawerContentHorizontalPadding: CGFloat = 14
            static let drawerContentBottomPadding: CGFloat = 16
            static let drawerHeaderSpacing: CGFloat = 14
            static let drawerHeaderHorizontalPadding: CGFloat = 16
            static let drawerHeaderMinimumHeight: CGFloat = 56
            static let drawerIconSize: CGFloat = 16
            static let drawerIconWidth: CGFloat = 22
            static let drawerChevronSize: CGFloat = 12
            static let drawerChevronWidth: CGFloat = 16
            static let drawerChevronExpandedRotation = 180.0
            static let drawerAnimationDuration = 0.25
        }

        /// The rows a reply shows for its thinking, searches and link reads.
        enum WorkSteps {
            static let headerSpacing: CGFloat = 6
            static let headerVerticalPadding: CGFloat = 8
            static let chevronExpandedRotation = 90.0
            static let chevronAnimationDuration = 0.2
            /// How often the time a running step shows moves on.
            static let elapsedTickSeconds: TimeInterval = 1
            static let minimumShownThoughtSeconds: TimeInterval = 1
            /// The chat service stamps steps in epoch milliseconds.
            static let millisecondsPerSecond: Double = 1_000
            static let boxCornerRadius: CGFloat = 8
            static let boxBorderWidth: CGFloat = 1
            static let boxPadding: CGFloat = 12
            /// The space below each paragraph of a thought.
            static let thoughtParagraphSpacing: CGFloat = 8
            /// The space above and below each search and each link read.
            static let searchRowPadding: CGFloat = 6
            static let linkRowPadding: CGFloat = 4
            static let screeningNoticeSpacing: CGFloat = 5
            static let screeningIconLineHeight: CGFloat = 15
            static let screeningFooterVerticalPadding: CGFloat = 8
            static let noteOpacity = 0.7
        }

        /// The marker above a message, before which the chat's earlier
        /// messages were summarized.
        enum Compaction {
            /// The inset of a message's content in its row, which the marker
            /// lines up with.
            static let horizontalPadding: CGFloat = 4
            /// The space between the summary and the note under it.
            static let noteSpacing: CGFloat = 8
            /// Messages the model reads a summary of instead show faded.
            static let summarizedOpacity = 0.6
        }

        /// A code block of a reply: the code as Textual's GitHub style shows
        /// it, under a header that names its language and copies it.
        enum CodeBlock {
            static let cornerRadius: CGFloat = 6
            static let padding: CGFloat = 16
            static let bottomSpacing = Rendering.blockSpacing
            /// The size of the code and of its header, as a share of the
            /// size of the text around the block.
            static let fontScale: CGFloat = 0.85
            /// The space between lines of code, as a share of their size.
            static let lineSpacingScale: CGFloat = 0.225
            static let headerSpacing: CGFloat = 8
            static let copyIconPadding: CGFloat = 8
            static let headerForegroundOpacity = 0.5
            static let headerDividerThickness: CGFloat = 1
            static let headerDividerOpacity = 0.1
            static let copyIcon: TinfoilIcon = .copy
            static let copiedIcon: TinfoilIcon = .checkmark
            static let copyLabel = "Copy code"
            static let copiedLabel = "Code copied"
        }

        /// The picture a code block of SVG code shows in place of its code,
        /// as the web app shows it.
        enum SVGPreview {
            /// The language a code block's fence names for SVG code.
            static let language = "svg"
            /// The picture is as wide as the code block and, as on the web,
            /// no taller than this.
            static let maxHeight: CGFloat = 400
            /// Longer code only shows as code: it is read on the main thread
            /// as the reply is laid out.
            static let maxSourceBytes = 50_000
            static let imageCacheCostLimitBytes = 32 * 1024 * 1024
            static let bytesPerPixel = 4
            static let showPreviewIcon: TinfoilIcon = .image
            static let showCodeIcon: TinfoilIcon = .code2
            static let showPreviewLabel = "Show preview"
            static let showCodeLabel = "Show code"
            static let accessibilityLabel = "SVG preview"
        }

        /// The box that says why a chat could not be opened, where its
        /// messages would be.
        enum ChatLoadError {
            static let maxWidth: CGFloat = 420
            static let cornerRadius: CGFloat = 16
            static let padding: CGFloat = 16
            static let spacing: CGFloat = 12
        }

        /// The card a reply shows the weather in, as the web app shows it.
        enum WeatherCard {
            static let sectionSpacing: CGFloat = 16
            static let headerSpacing: CGFloat = 4
            static let headerIconSpacing: CGFloat = 16
            static let unitSpacing: CGFloat = 2
            static let sectionLabelTracking: CGFloat = 0.8
            static let sectionLabelSpacing: CGFloat = 8
            static let detailSpacing: CGFloat = 8
            static let detailLabelSpacing: CGFloat = 4
            static let detailIconSpacing: CGFloat = 6
            static let detailHorizontalPadding: CGFloat = 12
            static let detailVerticalPadding: CGFloat = 8
            /// The narrowest a detail grows before the grid drops a column,
            /// at the default text size.
            static let detailMinimumWidth: CGFloat = 130
            static let hourSpacing: CGFloat = 6
            static let hourContentSpacing: CGFloat = 6
            static let hourHorizontalPadding: CGFloat = 8
            static let hourVerticalPadding: CGFloat = 10
            static let hourMinimumWidth: CGFloat = 56
            /// Every hour's symbol takes this height, so the temperatures
            /// under symbols of different heights line up.
            static let hourIconHeight: CGFloat = 28
            static let dayRowSpacing: CGFloat = 8
            static let dayRowVerticalPadding: CGFloat = 8
            static let dayStackedSpacing: CGFloat = 2
            static let dayLabelWidth: CGFloat = 48
            static let dayIconWidth: CGFloat = 24
            static let dayPrecipitationWidth: CGFloat = 34
            static let dayTemperatureWidth: CGFloat = 36
            static let rangeBarHeight: CGFloat = 6
            static let rangeBarMinimumWidth: CGFloat = 32
            static let rangeTrackOpacity = 0.1
            /// A day whose low and high are equal still shows a sliver of
            /// its range, as a share of the track.
            static let minimumRangeFill = 0.04
            static let dividerOpacity = 0.6
            static let footerSpacing: CGFloat = 12
        }
    }

    enum Accessibility {
        /// VoiceOver status announcements posted as generation state changes,
        /// giving non-visual users a live cue equivalent to the web app's
        /// aria-live region.
        static let generatingResponse = "Generating response"
        static let responseComplete = "Response complete"
        static let generationStopped = "Generation stopped"
        static let responseFailed = "Response failed"
        static let compactingChat = "Compacting chat"
        static let chatCompacted = "Chat compacted"
        static let compactionFailed = "Chat could not be compacted"
        static let messageWaitsForUploads = "Message will send when its files finish uploading"
        static let heldMessageReturned = "Message not sent. It is back in the message field."

        /// Name of the VoiceOver custom rotor used to jump between messages
        /// in the conversation pane.
        static let messagesRotorName = "Messages"

        static let scrollToLatestMessage = "Scroll to latest message"

        /// What VoiceOver says of a compaction marker, which heads the row of
        /// the message after it, or ends the last row when it ends the chat.
        static let summarizedMessagesSeparator = "Earlier messages above were summarized"
    }

    enum Rendering {
        /// Messages larger than this skip LaTeX/table regex parsing
        /// and render as plain markdown.
        static let maxFullParsingCharacters = 50_000
        /// Individual markdown segments larger than this are split at
        /// paragraph boundaries to bound CoreText measurement time.
        static let maxMarkdownSegmentCharacters = 8_000
        /// Once a live block reaches this size, start the next independent
        /// paragraph in its own view so Textual only reparses the growing end.
        static let streamingBlockUTF16Length = 512
        /// Assistant messages larger than this render without inline text
        /// selection. The selection overlay installs a custom UITextInput per
        /// fragment, which is the most expensive and crash-prone path on long
        /// content; users can still select large messages via the full-text
        /// selection sheet.
        static let maxInlineSelectionCharacters = 10_000
        /// Parsed responses are retained only while they are likely to remain
        /// visible, preventing long chat sessions from duplicating transcripts
        /// in an unbounded render cache.
        static let markdownCacheEntryLimit = 64
        static let markdownCacheCostLimitBytes = 16 * 1_024 * 1_024
        /// Thinking/reasoning chunks larger than this are hard-split so no
        /// single Text view forces an unbounded CoreText layout pass.
        static let maxThinkingChunkCharacters = 8_000
        /// How much smaller than the text around it Textual's GitHub style
        /// sets inline code, which a reply set in a bundled font repeats.
        static let inlineCodeFontScale: CGFloat = 0.85
        /// Textual's GitHub paragraphs leave this much space below each block.
        static let blockSpacing: CGFloat = 16
        static let headingTopSpacing: CGFloat = 8
        static let headingDividerSpacing: CGFloat = 12
        static let headingFontScales: [CGFloat] = [2, 1.5, 1.25, 1, 0.875, 0.85]
        static let headingLineSpacingScale: CGFloat = 0.125
        static let lastUnderlinedHeadingLevel = 2
        static let displayMathFontSize: CGFloat = 18
        static let displayMathInset: CGFloat = 2

        enum InlineMath {
            static let drawingFontSize: CGFloat = 24
            static let drawingInset: CGFloat = 1
            static let cacheCostLimitBytes = 8 * 1_024 * 1_024
            static let invalidCacheLimit = 256
            static let maximumPixels = 512 * 1_024
        }
    }

    enum Observability {
        static let traceSampleRate = 0.1
        static let profileSessionSampleRate: Float = 0.1
        /// The context Sentry describes the app in, on every event.
        static let appContextKey = "app"
        /// The app context's hash of the device's identifier for this vendor.
        static let deviceAppHashKey = "device_app_hash"
        /// The app Tinfoil ships, the only one whose reports Tinfoil reads.
        static let reportingBundleIdentifier = "sh.tinfoil.TinfoilChat"
        /// Whether this build sends crash and performance reports. A debug
        /// build runs unoptimized and uploads no symbols, so its reports
        /// are neither the shipped app's nor readable, and a build under
        /// another identifier is not the app Tinfoil ships.
        static var sendsReports: Bool {
            #if DEBUG
            return false
            #else
            return Bundle.main.bundleIdentifier == reportingBundleIdentifier
            #endif
        }
    }

    enum MessageMetadata {
        static let encryptedFontSize: CGFloat = 10
        static let iconSize: CGFloat = 10
    }

    enum SourcesButton {
        static let faviconSize: CGFloat = 18
        static let faviconOverlap: CGFloat = 6
        static let labelSpacing: CGFloat = 4
        static let horizontalPadding: CGFloat = 12
        /// The pill never grows past this share of the chat's width; favicons
        /// that would push it wider are dropped.
        static let maxWidthFraction: CGFloat = 0.6
    }

    enum Streaming {
        /// Minimum interval between redraws of the chat while a reply streams.
        /// Redrawing on every token makes SwiftUI rebuild the transcript's
        /// markdown each time, which stalls scrolling; 100 ms is not perceived
        /// as a delay.
        static let uiUpdateInterval: TimeInterval = 0.1
        /// How long each character of a streaming reply takes to fade in. The
        /// characters of one redraw start fading in one after another over
        /// `uiUpdateInterval`, so the reply flows in rather than jumping a
        /// redraw at a time.
        static let textFadeDuration: TimeInterval = 0.3
        /// A reply's first text ticks a light haptic a few times, spaced out.
        static let hapticTicks = 5
        static let hapticInterval: TimeInterval = 0.1
        static let hapticIntensity: CGFloat = 0.5
    }

    enum StreamingBuffer {
        static let initialMultiplier: CGFloat = 50.0
        static let multiplierIncrement: CGFloat = 10.0
        static let maxMultiplier: CGFloat = 200.0
        static let extensionThresholdRatio: CGFloat = 0.9
        static let maxCellHeight: CGFloat = 200_000
    }

    /// How a hidden chat shows once its messages are scrolled into place.
    enum ChatReveal {
        /// Frames the messages' height must hold still before they show:
        /// a row can still resize a frame or two after it first appears.
        static let stableFrames = 2
        /// The messages show after this many frames even while rows still
        /// resize, as they do under a streaming reply.
        static let maxFrames = 20
        static let fadeSeconds: TimeInterval = 0.2
    }

    /// Heuristics for estimating a message row's height before it has been
    /// measured by the table. Accurate estimates keep the scroll view's
    /// `contentSize` stable while scrolling up through never-displayed rows,
    /// which prevents UIKit from shifting the offset and snapping the view
    /// back toward the bottom.
    enum HeightEstimation {
        /// Horizontal space consumed by cell and bubble padding, subtracted
        /// from the table width to approximate the wrapping text width.
        static let horizontalChrome: CGFloat = 32
        /// Approximate width of one character at the message body font.
        static let averageCharacterWidth: CGFloat = 7.2
        /// Approximate height of one wrapped line of body text.
        static let lineHeight: CGFloat = 20
        /// Text whose width in a chat font, against its width in the system
        /// font, says how much wider than the system font that font runs.
        static let widthSample = "The quick brown fox jumps over the lazy dog"
        /// Vertical padding and chrome around a message's text.
        static let verticalChrome: CGFloat = 56
        /// Extra height for a collapsed reasoning/thoughts pill.
        static let thoughtsHeight: CGFloat = 50
        /// Extra height for a collapsed compaction marker above or under a
        /// message.
        static let compactionHeight: CGFloat = 36
        /// Approximate height of one wrapped line of the quote above a
        /// message, and of the control under a long quote that opens it.
        static let quoteLineHeight: CGFloat = 20
        /// Horizontal space the quote's icon takes beside its text.
        static let quoteHorizontalChrome: CGFloat = 18
        /// Vertical space between a quote and what its message shows next.
        static let quoteVerticalChrome: CGFloat = 4
        /// Approximate height contributed by each image attachment.
        static let attachmentHeight: CGFloat = 220
        /// Smallest estimate we ever return for a populated row.
        static let minimumHeight: CGFloat = 60
        /// Fallback estimate used when no message backs the row.
        static let fallbackHeight: CGFloat = 100
    }

    enum API {
        static let baseURL = "https://api.tinfoil.sh"

        enum SessionToken {
            static let chatPath = "/api/chat/token"
            /// Names the organization whose workspace a chat token is minted
            /// for.
            static let workspaceQuery = "org_id"
            static let retryAfterHeader = "Retry-After"
            /// Asks for chat access paid with API credits past the hourly
            /// limit, which the user allowed. A chat token minted so says
            /// it is billed to them.
            static let billingQuery = "billing"
            static let creditsBilling = "credits"
        }

        /// The organizations whose Tinfoil Chat workspace the user holds a
        /// seat in.
        enum Workspaces {
            static let path = "/api/chat/workspaces"
        }

        enum ErrorCode {
            /// Wire code returned with a 429 when a subscriber exceeds the
            /// per-account hourly inference-token cap.
            static let hourlyLimitReached = "HOURLY_LIMIT_REACHED"
        }
    }

    enum Harness {
        static let url = "https://chat-api.tinfoil.sh"
        static let configRepo = "tinfoilsh/confidential-tinfoil-harness"
        /// The chat service's config registry project, under which its
        /// enclave attests once its releases are published there.
        static let configProject = "tinfoil/chat-harness"
        /// What the app names itself to the chat service as it opens a
        /// session: the app and its version.
        static var app: String? {
            (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).map { "ios/\($0)" }
        }
        static let keyPreviewEndLength = 32

        enum Keys {
            /// The registry answers an account without a key with this.
            static let notFoundStatus = 404
            /// Statuses from here up are the registry's own failures.
            static let serverErrorStatus = 500
        }

        /// A chat's id starts with the time it was made, reversed so the
        /// latest sorts first, as the web app makes them.
        static let maxReverseTimestamp: Int = 9999999999999
        static let reverseTimestampDigits: Int = String(maxReverseTimestamp).count
        /// Making the chat service's client, which verifies the enclave
        /// first, is abandoned after this long: the requests waiting on it
        /// fail, and the next one tries again.
        static let attestationTimeoutSeconds: TimeInterval = 20
        /// How long a run's stream may go without a byte before the
        /// connection is given up.
        static let streamIdleTimeoutSeconds: TimeInterval = 120
        /// The waits before each attempt to rejoin a run whose stream
        /// dropped, the first at once. Together they outlast a restart of the
        /// chat service, whose new instance takes about a minute to answer.
        static let rejoinDelaysSeconds: [TimeInterval] = [0, 1, 2, 4, 8, 15, 30, 30]
        static let maxFinishedRuns = 128
        /// The version of the protocol this client was built from, the
        /// info.version of harness-protocol/openapi.yaml. A harness that no
        /// longer serves it asks the user to update the app.
        static let protocolVersion = 1

        /// How often the harness is asked what changed on other devices.
        static let changePollSeconds: TimeInterval = 20
        /// The title of a chat waiting for its generated one.
        static let placeholderTitle = "New Chat"
        static let temporaryTitle = "Temporary Chat"
        /// Where the receipts of device runs are kept, by account.
        static let runReceiptKeyPrefix = "tinfoil-harness-run-"
        /// The most chats whose device runs keep a receipt; the receipts of
        /// the runs that started longest ago are dropped first.
        static let runReceiptLimit = 20
        /// Where this device's own prompt cache secret for an account is kept
        /// in the keychain.
        static let promptCacheSecretKeyPrefix = "tinfoil-harness-prompt-cache-secret-"
        /// Where the models the last session offered are kept, which the
        /// model picker offers until the next session loads.
        static let keptModelsKey = "tinfoil-harness-session-models"
        /// The most dates kept once parsed from the chat service's text, so
        /// the same one is not parsed again each time a list is built.
        static let parsedDateLimit = 8_192
        static let fractionalSecondSeparator: Character = "."

        enum Search {
            static let debounceSeconds: TimeInterval = 0.3
            static let resultLimit = 20
            /// How long to wait before asking again while the index is
            /// still being built.
            static let reindexPollIntervalSeconds: TimeInterval = 2.0
        }

        /// Where this device keeps the settings the harness does not hold.
        enum Profile {
            static let keychainService = "com.tinfoil.chat.profile"
            /// The profile the previous client kept, imported once.
            static let previousProfileKey = "userProfile"
            static let localProfileKey = "harnessLocalProfile"
            static let cloudProfileCacheKeyPrefix = "harnessCloudProfile-"
            static let localProfileChangesKey = "tinfoil-harness-local-profile-changes"
            static let localProfileUpgradedKey = "tinfoil-harness-local-profile-upgraded"
            static let pendingProfileMergeKey = "tinfoil-harness-pending-profile-merge"
            /// This install's id, which the local profile is stored with.
            static let installIdKey = "tinfoil-harness-install-id"
        }

        /// How the chat access a signed-in account carries is minted from
        /// the control plane, and a signed-out caller's free key issued.
        enum ChatAccess {
            static let freeKeyPath = "/api/keys/chat"
            static let freeKeyPrefix = "free_"
            static let maximumKeyLength = 256
            /// Chat access is minted again once it has less than this left,
            /// so no request carries access about to expire. The chat
            /// service keeps a running reply's access current itself.
            static let renewBeforeExpirySeconds: TimeInterval = 5 * 60
            static let mintTimeoutSeconds: TimeInterval = 15
            /// A busy, unavailable or suspended answer that names no time to
            /// ask again is kept this long, so requests do not ask with each
            /// one.
            static let refusalFallbackSeconds: TimeInterval = 60
            static let subscriptionRequiredStatus = 402
            static let forbiddenStatus = 403
            static let tooManyRequestsStatus = 429
            static let unavailableStatus = 503
            static let serverErrorStatus = 500
            static let accountProvisioningCode = "ACCOUNT_PROVISIONING"
            /// Where an organization's workspace keeps the chat token last
            /// minted for it, by the workspace's account.
            static let workspaceTokenKeyPrefix = "tinfoil-harness-workspace-chat-token-"
        }
    }

    /// The Tinfoil Chat workspaces organizations give the user seats in.
    enum Workspaces {
        /// An organization's id as a workspace names it, as the chat service
        /// checks it: the prefix, then from one to the most ASCII letters
        /// and digits.
        static let organizationIdPrefix = "org_"
        static let organizationIdMaxCharacters = 60
        /// Joins a name the personal workspace keeps its data under to the
        /// organization whose workspace keeps its own data under the result.
        static let storageSeparator = "~"
        static let personalName = "Personal"
        static let switcherSpacing: CGFloat = 8

        /// The choice of workspace offered once, on the first sign-in with a
        /// seat in an organization's workspace.
        enum Choice {
            static let title = "Choose a workspace"
            static let subtitle = "You can switch workspaces later in Settings."
            static let organizationSubtitle = "Organization workspace"
            static let personalSubtitle = "Personal workspace"
            static let iconSize: CGFloat = 40
            static let iconCornerRadius: CGFloat = 10
            static let personalIconOpacity = 0.15
            static let cardCornerRadius: CGFloat = 20
            static let rowSpacing: CGFloat = 14
            static let headerSpacing: CGFloat = 8
            static let sectionSpacing: CGFloat = 24
        }
    }

    enum Onboarding {
        static let completionMetadataKey = "has_completed_onboarding"
        static let bannerAssetName = "onboarding-banner"
        static let bannerAspectRatio: CGFloat = 1024.0 / 338.0
        static let maximumContentWidth: CGFloat = 448
        static let contentSpacing: CGFloat = 32
        static let textSpacing: CGFloat = 16
        static let horizontalPadding: CGFloat = 24
        static let verticalPadding: CGFloat = 32
        static let navigationSpacing: CGFloat = 12
        static let navigationPadding: CGFloat = 16
        static let dotSpacing: CGFloat = 8
        static let activeDotWidth: CGFloat = 24
        static let inactiveDotWidth: CGFloat = 8
        static let dotHeight: CGFloat = 6
        static let inactiveDotOpacity = 0.3
        static let logoHeight: CGFloat = 32
        static let iconSize: CGFloat = 96
        static let iconAreaHeight: CGFloat = 112
        static let bannerCornerRadius: CGFloat = 12
        static let bannerOverlayOpacity = 0.5
        static let toggleWidth: CGFloat = 112
        static let toggleHeight: CGFloat = 56
        static let togglePadding: CGFloat = 4
        static let toggleThumbSize = toggleHeight - togglePadding * 2
        static let toggleThumbOffset = (toggleWidth - toggleHeight) / 2
        static let checkmarkSize: CGFloat = 20
        static let animationDuration: TimeInterval = 0.3
        static let replayLaunchArgument = "-show-onboarding"

    }

    enum TextLayout {
        static let balanceWidthPrecision: CGFloat = 0.5
    }

    enum Legal {
        static let termsOfServiceURL = URL(string: "https://tinfoil.sh/terms")!
        static let privacyPolicyURL = URL(string: "https://tinfoil.sh/privacy")!
        static let consentRequiredMessage = "Please confirm that you have read and agree to the Terms of Service and Privacy Policy."
        static let consentAccessibilityLabel = "I have read and agree to the Terms of Service and Privacy Policy"
        static let checkboxSize: CGFloat = 22
        static let checkboxHitTargetSize: CGFloat = 44
        static let consentSpacing: CGFloat = 8
        static let completionSpacing: CGFloat = 16
        static let completionControlHeight: CGFloat = 50
    }

    enum Subscription {
        static let sourceMetadataKey = "chat_subscription_source"
        static let storeMetadataKey = "chat_subscription_store"
        static let revenueCatSource = "ios_revenuecat"
        static let appStore = "app_store"
        static let playStore = "play_store"
        static let appStoreSubscriptionsURL = URL(string: "https://apps.apple.com/account/subscriptions")!
        static let playStoreSubscriptionsURL = URL(string: "https://play.google.com/store/account/subscriptions?sku=sh.tinfoil.chat.premium&package=sh.tinfoil.chat")!
        static let dashboardURL = URL(string: "https://dash.tinfoil.sh/?tab=billing&account=personal#subscriptions")!
    }

    enum Safeguards {
        static let flagsURL = URL(string: "\(API.baseURL)/api/users/me/safeguard-flags")!
        static let infoURL = URL(string: "https://tinfoil.sh/safety-and-safeguards")!
        static let chatBaseURL = URL(string: "\(Share.shareBaseURL)/chat")!
        static let secondsPerHour: TimeInterval = 60 * 60
        static let hoursPerDay = 24
        static let requestTimeoutSeconds: TimeInterval = 30
        static let refreshIntervalSeconds: TimeInterval = 30
        static let suspensionColorHex = "991B1B"
        static let progressTrackHeight: CGFloat = 4
        static let progressTrackOpacity: Double = 0.15
        static let contentSpacing: CGFloat = 12
        static let flagLabel = "Model response flagged by safeguards"
        static let loadError = "Could not load flagged chats. Please try again."

        enum Banner {
            static let textSpacing: CGFloat = 4
            static let cornerRadius: CGFloat = 16
            static let borderWidth: CGFloat = 1
            static let borderOpacity = 0.4
            static let backgroundOpacity = 0.1
            static let lightTextColorHex = "B91C1C"
            static let darkTextColorHex = "FECACA"
            static let message = "Stop using this chat and start a new one to avoid triggering the safeguard again."
        }

        #if DEBUG
        static let useExamples = true
        static let exampleWindowHours = 7 * hoursPerDay
        static let exampleWarnThreshold = 8
        static let exampleBanThreshold = 10
        static let exampleAgesInHours = [2, 3 * hoursPerDay, 12 * hoursPerDay]
        static let exampleIDPrefix = "example-safeguard-flag-"
        #else
        static let useExamples = false
        #endif
    }

    enum PromptLibrary {
        static let title = "Prompt library"
        /// Maximum number of prompt presets a user can pin as favorites.
        static let maxFavorites = 3
        /// Label for an unset per-preset model or web search override, shown
        /// in the editor pickers and the detail view.
        static let noOverrideLabel = "No override set"
        /// The session feature under which saved prompts keep thinking and
        /// reasoning effort overrides, applied to a chat when selected.
        static let reasoningFeature = "promptPresetReasoning"
    }

    enum Projects {
        static let exportFeature = "projectExport"
        static let documentMetadataFeature = "projectDocumentMetadata"
        static let documentPromoteFeature = "projectDocumentPromote"
        static let exportFormat = "project"
        static let exportOptionsField = "options"
        static let exportDefaultSlug = "project"
        static let exportFileSuffix = "-export.zip"
    }

    /// The questions the welcome screen suggests asking, and the button
    /// beside them that opens the prompt library.
    enum SuggestedQuestions {
        /// How many of the questions a new chat shows.
        static let shownCount = 3
        static let askHint = "Sends this question"
        /// The width each question's symbol sits in at the default text
        /// size, so the questions beside them line up.
        static let symbolWidth: CGFloat = 20
        static let horizontalPadding: CGFloat = 12
    }

    enum ChatFavorites {
        /// The most chats a user can pin to favorites.
        static let maxChats = 100
    }

    /// The open chat's title in the top bar, and the prompt it opens to
    /// rename the chat.
    enum ChatTitle {
        static let renameHint = "Renames the chat"
        static let renamePromptTitle = "Rename Chat"
        static let renameFieldPlaceholder = "Chat Title"
        static let renameSaveLabel = "Save"
        /// The action on a chat's row that opens the rename prompt.
        static let renameActionLabel = "Rename"
        /// The most Unicode scalars a title holds, as the harness keeps it;
        /// it refuses a rename past them.
        static let maxLength = 256
        static let toolbarCoordinateSpace = "chatToolbarContainer"
    }

    /// The sidebar a sideways drag opens or closes, over the chat or beside
    /// it.
    enum Sidebar {
        static let width: CGFloat = 300
        static let borderWidth: CGFloat = 1
        static let borderOpacity = 0.15
        static let dimmingOpacity = 0.4
        /// Once the finger lifts, the sidebar settles open when it would
        /// coast further open than this share of the way.
        static let settleOpenFraction: CGFloat = 0.5
        /// While a drag moves the sidebar, the toolbar shows it open once
        /// it is this share of the way past halfway, and closed again once
        /// it is this share short of it, so a finger lingering near halfway
        /// does not switch the toolbar back and forth.
        static let toolbarSwitchMargin: CGFloat = 0.1
        /// The sidebar coasts as a scroll view does at its normal pace,
        /// keeping this share of its speed each millisecond.
        static let coastDecelerationRate: CGFloat = 0.998
        static let millisecondsPerSecond: CGFloat = 1_000
        /// A finger held still this long before lifting counts as still,
        /// however fast it last moved.
        static let restSeconds: CFTimeInterval = 0.1
        /// The spring the sidebar settles with once the finger lifts. It
        /// never bounces, which suits Reduce Motion too.
        static let settleDuration: TimeInterval = 0.28
        /// Content no more than this much wider than its scroll view, as
        /// rounding can leave it, does not scroll sideways.
        static let scrollableOverflowTolerance: CGFloat = 1
    }

    enum AddToChatSheet {
        static let height: CGFloat = 324
        static let heightWithContext: CGFloat = 368
        /// The sheet grows by the deep research toggle's row where it shows.
        static let researchRowHeight: CGFloat = 51
        /// The sheet grows by the connectors row where it shows.
        static let connectorsRowHeight: CGFloat = 51
        static let newChatButtonHeight: CGFloat = 48
        static let newChatRowHeight: CGFloat = 68
        static let newChatButtonCornerRadius: CGFloat = 12
        static let newChatIconSize: CGFloat = 18
        static let newChatLongPressDuration: TimeInterval = 0.35
        static let newChatLabel = "New chat"
        static let newChatLongPressHint = "Long press to start a new chat"
    }

    /// Connectors: the servers an account connects, whose tools its chats'
    /// replies can call.
    enum Connectors {
        static let label = "Plugins"
        static let icon: TinfoilIcon = .plugins
        /// The session feature the chat service offers them under.
        static let feature = "connectors"
        static let githubFeature = "githubConnector"
        static let githubServer = URL(string: "https://api.githubcopilot.com/mcp/")!
        static let httpsPort = 443
        static let githubRepositories = URL(string: "https://github.com/apps/tinfoil-chat-connector/installations/new")!
        /// The session feature the chat service offers the connector catalog under.
        static let catalogFeature = "connectorCatalog"
        /// How many listed servers show before a search narrows them.
        static let catalogPreview = 24
        /// The longest name a connector takes.
        static let maxNameLength = 64
        static let unavailableOnDevice = "Plugins work only in chats saved to the cloud."

        enum Announcement {
            static let metadataKey = "has_seen_connectors_announcement"
            static let title = "Plugins are here"
            static let explore = "Explore plugins"
            static let dismiss = "Dismiss plugins announcement"
            static let spacing: CGFloat = 8
            static let dividerHeight: CGFloat = 16
            static let hitTarget: CGFloat = 44
        }
    }

    /// Chat Bunker tool calls shown when viewing replies that ran commands,
    /// exported files, inspected images, or published artifacts in a Bunker.
    enum Bunker {
        static let feature = "bunker"
        static let managedKeysFeature = "bunkerManagedKeys"
        static let steerFeature = "bunkerSteer"
        static let icon: TinfoilIcon = .bunker

        static let steerAccessibilityLabel = "Steer Bunker"
        static let steerQueuedAccessibilityLabel = "Steer Bunker with queued message"
        static let steerPendingStatus = "Applies on next Bunker step"
        static let steerFailureTitle = "Couldn't Steer Bunker"
        static let steerBubbleCaption = "Steering"
        static let steerBubbleWaitingCaption = "Steering · Waiting for next step"
        static let steerBubbleAccessibilityLabel = "Your steering message"
        static let steerSendingStatus = "Sending steering message…"
        static let steerBubbleCornerRadius: CGFloat = 16
        static let steerBubbleHorizontalPadding: CGFloat = 14
        static let steerBubbleVerticalPadding: CGFloat = 10
        static let steerBubbleCaptionSpacing: CGFloat = 4
        static let steerBubbleVerticalMargin: CGFloat = 6
        static let runTimeoutFallbackTitle = "This job reached the time limit"
        static let maxTurnsFallbackTitle = "This job reached the step limit"
        static let limitFallbackSuggestion = "Files made so far are still in this chat, so you can ask Chat to continue."
        static let dedicatedLinkLabel = "Use a Bunker of your own"

        static let remoteBashTool = "remote_bash"
        static let exportTool = "bunker_export"
        static let viewImageTool = "bunker_view_image"
        static let publishArtifactTool = "bunker_publish_artifact"
        static let allTools: Set<String> = [remoteBashTool, exportTool, viewImageTool, publishArtifactTool]

        static let callStoppedCode = "BUNKER_CALL_STOPPED"
        static let callInterruptedCode = "BUNKER_CALL_INTERRUPTED"
        static let startingCode = "BUNKER_STARTING"
        static let unavailableCode = "BUNKER_UNAVAILABLE"
        static let keyMismatchCode = "BUNKER_KEY_MISMATCH"
        /// Exit codes reported when the Bunker killed a command for timing out
        /// (124) or exceeding its output bound (137).
        static let cutOffExitCodes: Set<Int> = [124, 137]

        static let startingTitle = "Starting a Tinfoil Bunker…"
        static let workingTitle = "Working within a Tinfoil Bunker"
        static let finishedTitle = "Finished working"
        static let workedAloneTitle = "Worked in a Tinfoil Bunker"
        static let workedAction = "worked in a Tinfoil Bunker"
        static let failedWorkAction = "failed to work in a Tinfoil Bunker"
        static let stoppedWorkAction = "stopped working in a Tinfoil Bunker"
        static let stoppedSuffix = " — stopped"
        static let genericFailureTitle = "This step did not finish"
        static let startingFailureTitle = "The Tinfoil Bunker is still starting"
        static let unavailableFailureTitle = "The Tinfoil Bunker could not be reached"
        static let keyMismatchFailureTitle = "The Tinfoil Bunker could not be opened"
        static let interruptedFailureTitle = "The connection was lost while this ran"

        static let sectionSpacing: CGFloat = 8
        static let outputMaxHeight: CGFloat = 200
        static let outputPadding: CGFloat = 10
        static let outputCornerRadius: CGFloat = 6
        static let outcomeSpacing: CGFloat = 8
        static let outcomeTextSpacing: CGFloat = 2
        static let outcomeIconSize: CGFloat = 16
        static let outcomeHorizontalPadding: CGFloat = 10
        static let outcomeVerticalPadding: CGFloat = 8
        static let bytesPerKilobyte = 1_024
        static let bytesPerMegabyte = 1_024 * 1_024
        static let assistantAttachmentsTopPadding: CGFloat = 8

        enum Announcement {
            static let metadataKey = "has_seen_bunker_announcement"
            static let bannerResource = "bunker-agent"
            static let bannerExtension = "gif"
            static let bannerAspectRatio: CGFloat = 640.0 / 280.0
            static let bannerAccessibilityLabel = "Pixel art Tinfoil agent walking to a private computer desk"
            static let eyebrow = "New in Tinfoil Chat"
            static let title = "Introducing Tinfoil Bunkers"
            static let body = "Your chats now come with a private computer inside an attested enclave. Upload files, run code, analyze data, build charts, and export finished deliverables without leaving your conversation."
            static let workspaceHighlight = "Private workspace per chat"
            static let isolatedHighlight = "Isolated with no internet access"
            static let verifiedHighlight = "Verified before every use"
            static let primaryButton = "Get started"
            static let learnMore = "Read the announcement"
            static let blogURL = URL(string: "https://tinfoil.sh/blog/2026-12-28-bunkers-in-tinfoil-chat")!
            static let closeLabel = "Close"

            static let contentPadding: CGFloat = 24
            static let sectionSpacing: CGFloat = 16
            static let headerSpacing: CGFloat = 8
            static let highlightSpacing: CGFloat = 10
            static let highlightIconSpacing: CGFloat = 10
            static let highlightIconSize: CGFloat = 16
            static let eyebrowIconSize: CGFloat = 14
            static let eyebrowSpacing: CGFloat = 6
            static let footerSpacing: CGFloat = 12
            static let linkIconSpacing: CGFloat = 4
            static let linkIconSize: CGFloat = 12
            static let closeButtonSize: CGFloat = 34
            static let closeButtonHitTarget: CGFloat = 44
            static let closeButtonInset: CGFloat = 10
            static let closeButtonCornerRadius: CGFloat = 10
            static let closeButtonOpacity: Double = 0.9
            static let closeButtonBorderOpacity: Double = 0.12
            static let closeButtonBorderWidth: CGFloat = 1
            static let primaryButtonVerticalPadding: CGFloat = 14
            static let maxContentWidth: CGFloat = 512
        }
    }

    /// Deep research: a turn that researches its question on the web at
    /// length before it answers with a report.
    enum Research {
        static let feature = "research"
        static let steerFeature = "researchSteer"
        static let defaultVersion = 3
        static let label = "Deep Research"
        static let icon: TinfoilIcon = .webSearch
        /// What VoiceOver says of the label under a question that asked for
        /// deep research.
        static let questionAccessibilityLabel = "Asked for deep research"
        static let unavailableOnDeviceAccessibilityHint = "Works only in chats saved to the cloud"

        static let webDownloadTool = "web_download"
        static let researchSubtopicsTool = "research_subtopics"
        static let researchSteerTool = "research_steer"

        static let subtopicsDetailsName = "subtopic details"
        static let steerDetailsName = "steering instruction"

        static let researchingSubtopicsTitle = "Researching subtopics"
        static let researchedSubtopicsTitle = "Researched subtopics"
        static let failedSubtopicsTitle = "Subtopic research failed"
        static let stoppedSubtopicsSuffix = " — stopped"
        static let progressHeading = "Progress"
        static let steerPrefix = "Steered: "
        static let steeringTitle = "Steering research"
        static let steeredTitle = "Steered research"
        static let steerPreviewMaxLength = 96

        static let steerPlaceholder = "Steer research or reply…"
        static let steerActionLabel = "Steer"
        static let steerAccessibilityLabel = "Steer research"
        static let steerQueuedAccessibilityLabel = "Steer research with queued message"
        static let steerSendingStatus = "Sending steering update…"
        static let steerPendingStatus = "Applies on next research step"
        static let steerFailureTitle = "Couldn't Steer Research"

        static let taskRunningAccessibilityValue = "Running"
        static let taskCompletedAccessibilityValue = "Completed"
        static let taskFailedAccessibilityValue = "Failed"
        static let taskStoppedAccessibilityValue = "Stopped"

        static let sectionSpacing: CGFloat = 8
        static let taskRowSpacing: CGFloat = 8
        static let taskTextSpacing: CGFloat = 2
        static let taskHorizontalPadding: CGFloat = 10
        static let taskVerticalPadding: CGFloat = 8
        static let taskCornerRadius: CGFloat = 6
        static let taskIconSize: CGFloat = 14
        static let progressMaxHeight: CGFloat = 160
        static let progressPadding: CGFloat = 10
        static let progressLineSpacing: CGFloat = 4
        static let queueActionSpacing: CGFloat = 6
        static let queueSteerLabelSpacing: CGFloat = 3
        static let queueSteerIconSize: CGFloat = 10
        static let queueSteerHorizontalPadding: CGFloat = 8
        static let queueSteerVerticalPadding: CGFloat = 4
        static let queueSteerCornerRadius: CGFloat = 8
        static let queueSteerFontSize: CGFloat = 12
        static let queueSteerHitTargetSize: CGFloat = 44
        static let queueSteerBackgroundOpacity: Double = 0.15
        static let queueSteerDisabledOpacity: Double = 0.5
        static let composerSteerBorderOpacity: Double = 0.4
        static let composerSteerBorderWidth: CGFloat = 1
        static let composerSteerIconSize: CGFloat = 12
        static let composerSteerHorizontalPadding: CGFloat = 10
        static let composerSteerVerticalPadding: CGFloat = 6
    }

    enum Context {
        /// Usage percentage at which the context indicator switches to the
        /// warning color.
        static let warningThresholdPercent = 80

        /// The popover the context row opens, which compacts the chat on
        /// request.
        static let popoverWidth: CGFloat = 300
        static let popoverPadding: CGFloat = 16
        static let popoverSpacing: CGFloat = 12
        static let compactLabel = "Compact Chat"
        static let compactingLabel = "Compacting…"
        static let compactIcon: TinfoilIcon = .stack
        static let compactExplanation = "Compacting summarizes earlier messages so the chat uses less of the context window. The latest exchange is kept as it is."
        /// The explanation where the chat service summarizes the latest
        /// exchange too.
        static let compactLatestExplanation = "Compacting summarizes the conversation so far, including the latest exchange, so the chat uses less of the context window."
        static let nothingToCompactNote = "Nothing to compact right now."
        /// The status above the composer while a compaction runs.
        static let compactingStatusTitle = "Compacting conversation"
        static let compactingStatusDetail = "This can take a minute or two. Messages you send now are sent once it is done."
        /// The notice above the composer once a compaction completes.
        static let compactedNoticeTitle = "Conversation compacted"
    }

    /// The note on the welcome screen that opens the privacy explainer.
    enum WelcomePrivacy {
        static let label = "Your chats are end-to-end encrypted"
        static let horizontalPadding: CGFloat = 12
        static let verticalPadding: CGFloat = 6
        static let cornerRadius: CGFloat = 8
        static let borderWidth: CGFloat = 1
        static let borderOpacity = 0.3
    }

    /// The cover shown while the app is not active, and the placeholder
    /// over keys while the screen is recorded or shared.
    enum Privacy {
        static let unlockReason = "Unlock Tinfoil"
        static let changeLockReason = "Change App Lock for Tinfoil"
        static let needsPasscode = "Set a device passcode in Settings, then try again."
        static let authenticationFailed = "Couldn’t verify your identity. Please try again."
        static let coverLogoHeight: CGFloat = 48
        static let concealedLabel = "Hidden"
        static let concealedAccessibilityLabel = "Hidden while the screen is recorded or shared"
        static let concealedLabelMinimumScale: CGFloat = 0.5
    }

    enum AccentPicker {
        static let label = "Accent Color"
        static let detail = "Choose the color of buttons, selections and highlights"
        /// The space between the setting's description and its swatches.
        static let rowSpacing: CGFloat = 10
        static let swatchSize: CGFloat = 28
        static let swatchSpacing: CGFloat = 6
        static let hitTargetSize: CGFloat = 44
        static let checkmarkSize: CGFloat = 14
        /// The gap between a chosen swatch and the ring around it.
        static let ringGap: CGFloat = 3
        static let ringWidth: CGFloat = 2
    }

    enum CloudSync {
        static let clipboardExpirationSeconds: TimeInterval = 300
        static let attentionBadgeSize: CGFloat = 8
        static let attentionAccessibilityLabel = "Cloud sync needs attention"
        /// A sync this recent shows as "Just now".
        static let recentSyncSeconds: TimeInterval = 60
        /// How often the time since the last sync moves on in Settings.
        static let statusTickSeconds: TimeInterval = 15
    }

    enum ChatFork {
        /// The "forking" overlay stays up at least this long so a fast fork
        /// still reads as an action instead of a flicker.
        static let overlayMinVisibleSeconds: TimeInterval = 0.6
        static let overlayLabel = "Forking conversation..."
        static let overlayDimOpacity: Double = 0.7
        static let overlayFadeSeconds: TimeInterval = 0.15
        static let sidebarSpinnerLabel = "Saving conversation"
        static let actionLabel = "Fork from here"
        static let actionIcon: TinfoilIcon = .fork
    }

    enum MessageActions {
        static let iconSize: CGFloat = 16
        static let buttonSize: CGFloat = 32
        static let moreLabel = "More actions"
        static let moreIcon: TinfoilIcon = .horizontalEllipsis
        static let shareLabel = "Share"
        static let shareIcon: TinfoilIcon = .share
        static let deleteLabel = "Delete message"
        static let deleteIcon: TinfoilIcon = .trash
        static let deleteConfirmationTitle = "Delete message?"
        static let deleteConfirmationMessage = "This message will be removed from the conversation. This cannot be undone."
        static let continueLabel = "Continue"
        static let continueAccessibilityLabel = "Continue response"
        static let continueIcon: TinfoilIcon = .continuation
        static let tryAgainLabel = "Try again"
        static let resendLabel = "Resend message"
        static let tryAgainIcon: TinfoilIcon = .refreshTwoArrows
    }

    enum Verification {
        static let collapseDelaySeconds: TimeInterval = 3.0
    }

    enum Metadata {
        /// Cap on cached metadata and favicon entries.
        static let cacheEntryLimit = 200
        static let imageCacheEntryLimit = 64
        static let imageCacheBytes = 32 << 20
        static let imageMaxBytes = 8 << 20
        static let imageURLLengthLimit = 8192
        static let imageContentType = "image/png"
        static let gifContentType = "image/gif"
        static let gifExtension = ".gif"
        static let gifHeader = Data("GIF8".utf8)
        /// GIF canvas pixels that animate at once. ImageIO spends about
        /// 18 bytes of memory per canvas pixel playing: this many cost about
        /// 80 MiB and up to half a CPU core, and fit a 1080p GIF beside
        /// smaller ones.
        static let gifPlaybackPixelBudget = 2048 * 2048
        /// The largest GIF a message thumbnail animates, small enough to stay
        /// in the image cache; a larger one shows its first frame.
        static let gifThumbnailAnimationMaxBytes = 2 << 20
    }

    enum Voice {
        static let bottomTolerance: CGFloat = 1
        static let feature = "voice"
        static let storedFeature = "voiceStored"
        static let keyID = "voice-session"
        static let keyFormat = "https://tinfoil.sh/key/spki/v1"
        static let realtimePath = "/v1/voice/realtime"
        static let sessionParameter = "session"
        static let onboardingKey = "has_completed_voice_onboarding"
        static let backgroundNotice = "Voice mode keeps listening when you switch apps or lock the screen. Mute or end the conversation to stop sharing audio."
        static let selectionKey = "tinfoil-voice-selection"
        static let silence: Duration = .seconds(10)
        static let retry: Duration = .seconds(1)
        static let inputRate = 16_000.0
        static let outputRate = 24_000.0
        static let tapFrames: UInt32 = 1_024
        static let playheadInterval: Duration = .milliseconds(50)
        static let clientResource = "tinfoil-voice"
        static let messageHandler = "voice"
        static let channelQueueLabel = "sh.tinfoil.voice.channel"
        static let socketOpenState = 1
        static let socketClosedState = 3
        static let abnormalCloseCode = 1_006

        enum Speakers {
            static let feature = "voiceSpeakers"
            static let first = 1
            static let labelPrefix = "Speaker "
            static let maximumLabelDigits = 3
        }

        enum Spectrum {
            static let bandEdgesHz = [90.0, 180, 300, 480, 760, 1_200, 1_900, 3_000, 4_800]
            static let windowSamples = 1_024
            static let roomDB: Float = -72.8
            static let roomFadeDB: Float = 13.2
            static let spanDB: Float = 42
            static let peakDecayDBPerSecond: Float = 3
            static let releaseSeconds = 0.2
        }

        enum Dither {
            static let cell: CGFloat = 3
            static let height: CGFloat = 352
            static let frameInterval = 1.0 / 30
            static let period = 2.6
            static let drift = 0.12
            static let restingLevels = [0.34, 0.46, 0.4]
            static let variation = 0.13
            static let baseReach = 0.26
            static let cornerReach = 0.68
            static let waveReach = 0.36
            static let cornerExponent = 4.0
            static let restingInk = 0.11
            static let cornerInk = 0.22
            static let waveInk = 0.2
            static let dotOpacity = 0.32
            static let glowOpacity = 0.10
            static let mutedOpacity = 0.35
            static let bayer = [
                [0, 8, 2, 10],
                [12, 4, 14, 6],
                [3, 11, 1, 9],
                [15, 7, 13, 5]
            ]
        }

        enum Transition {
            static let duration = 0.5
            static let bounce = 0.16
            static let fadeDuration = 0.16
            static let rise: CGFloat = 48
            static let scale: CGFloat = 0.84
        }

        enum Controls {
            static let diameter: CGFloat = 48
            static let microphoneDiameter: CGFloat = 68
            static let microphoneIcon: CGFloat = 32
            static let icon: CGFloat = 21
            static let spacing: CGFloat = 10
            static let rowSpacing: CGFloat = 18
            static let inset: CGFloat = 20
            static let verticalPadding: CGFloat = 12
        }

        enum EmptyWaveform {
            static let barCount = 9
            static let barWidth: CGFloat = 4
            static let barSpacing: CGFloat = 6
            static let minBarHeight: CGFloat = 8
            static let maxBarHeight: CGFloat = 46
            static let frameHeight: CGFloat = 54
            static let statusSpacing: CGFloat = 16
            static let idleAmplitude: Double = 0.22
            static let idleFrequency: Double = 2.4
        }
    }

    enum ChatNavigationBar {
        static let shortcutLimit = 5
        static let iconSize: CGFloat = 22
        static let selectionDiameter: CGFloat = 44
        static let selectionOpacity: Double = 0.12
        static let longPressHint = "Touch and hold for shortcuts"
        static let loadingRecentChats = "Loading recent chats…"
        static let retryRecentChats = "Retry loading recent chats"
        static let newChatLabel = "New chat"
        static let newProjectLabel = "New project"
        static let allChatsLabel = "All chats"
        static let allFavoritesLabel = "All favorites"
        static let allProjectsLabel = "All projects"
        static let allArtifactsLabel = "All artifacts"
        static let projectArtifactsLabel = "Project artifacts"
    }

    enum EmptyChatGestures {
        static let temporarySwipeOnHint = "Swipe left to enter temporary chat"
        static let temporarySwipeOffHint = "Swipe left to exit temporary chat"
        static let swipeHintHorizontalPadding: CGFloat = 24
        static let swipeHintBottomPadding: CGFloat = 20
        static let rubberBandLimit: CGFloat = 26
        static let rubberBandCoefficient: CGFloat = 0.32
        static let voicePullDeadZone: CGFloat = 8
        static let voicePullActivationDistance: CGFloat = 84
        static let voiceRingDiameter: CGFloat = 44
        static let voiceRingStrokeWidth: CGFloat = 2.75
        static let voiceRingIconSize: CGFloat = 17
        static let voiceRingTopPadding: CGFloat = 12
        static let navigationBarHeight: CGFloat = 44
        static let voiceRingMaxDrop: CGFloat = 34
        static let temporarySwipeActivationDistance: CGFloat = 88
        static let temporarySwipeWidthFraction: CGFloat = 0.42
        static let temporaryFlickMinDistance: CGFloat = 32
        static let temporaryFlickVelocity: CGFloat = 520
        static let temporaryCancelVelocity: CGFloat = 220
        static let clothDragCoverage: CGFloat = 0.62
        static let clothMaxBowFraction: CGFloat = 0.16
        static let clothCornerLag: CGFloat = 0.35
        static let clothMinAnchorY: CGFloat = 0.15
        static let clothMaxAnchorY: CGFloat = 0.85
        static let clothCompleteDuration: TimeInterval = 0.26
        static let clothCancelDuration: TimeInterval = 0.24
        static let clothSeamLineWidth: CGFloat = 1.5
        static let clothShadowOpacity: Double = 0.12
        static let clothGhostIconSize: CGFloat = 20
        static let clothGhostInset: CGFloat = 26
    }

    enum Audio {
        static let microphoneIcon: TinfoilIcon = .microphone
        /// Recordings are AAC in an MPEG-4 container.
        static let recordingMimeType = "audio/mp4"
        static let recordingFileExtension = "m4a"
        static let holdToRecordMinimumPressSeconds: TimeInterval = 0.3
        static let recordingButtonDiameter: CGFloat = 32
        static let recordingButtonHitTargetSize: CGFloat = 44
        static let recordingButtonIconPointSize: CGFloat = 16
        static let recordingButtonScale: CGFloat = 2
        static let recordingButtonPulseScale: CGFloat = 1.1
        static let recordingButtonPulseDuration: TimeInterval = 0.8
        static let recordingButtonReturnDuration: TimeInterval = 0.3
        static let recordingButtonReturnDamping: CGFloat = 0.72
        static let sampleRate: Double = 44100.0
        static let numberOfChannels: Int = 1  // Mono

        /// Dictation is sent to be transcribed in recordings of about the
        /// length the chat service names, while the user keeps talking.
        enum Dictation {
            static let feature = "transcription"
            static let initialSegmentSeconds = 60
            /// How often the microphone's level is read to find a pause.
            static let levelSampleInterval: TimeInterval = 0.1
            /// A level below pauseDecibels held for pauseSeconds is a pause
            /// between words.
            static let pauseDecibels: Float = -40
            static let pauseSeconds: TimeInterval = 0.5
            /// Only discard recordings whose peak stays below -80 dBFS.
            static let silencePeak: Float = 0.0001
            static let decodeBufferFrames: UInt32 = 4096
            /// A recording with no pause in it ends at this many times its
            /// length.
            static let longestSegmentFactor: Double = 1.5
            /// The waits before each attempt after a recording failed to
            /// transcribe, after which it waits for the user.
            static let retryDelays: [TimeInterval] = [2, 5, 15, 30, 60, 120, 300]
            /// An attempt not answered by then is abandoned. A recording
            /// transcribes in seconds.
            static let attemptTimeoutSeconds: TimeInterval = 60
        }

        enum Waveform {
            /// The recording time whose text sets the timer's width.
            static let timerPlaceholderSeconds: TimeInterval = 600
            static let sampleInterval: TimeInterval = 0.05
            static let frameInterval: TimeInterval = 1.0 / 60.0
            static let completionTransitionDuration: TimeInterval = 0.2
            static let meteringChannel = 0
            static let minimumDecibels: Float = -60
            static let maximumDecibels: Float = 0
            static let maximumSamples = 256
            static let height: CGFloat = 32
            static let barWidth: CGFloat = 3
            static let barSpacing: CGFloat = 2
            static let minimumBarHeight: CGFloat = 3
            static let contentSpacing: CGFloat = 12
        }
    }

    enum Speech {
        /// The chat service streams a message's audio as raw PCM: mono,
        /// signed 16-bit little-endian.
        static let contentType = "audio/pcm"
        static let sampleRate = 24_000
        static let channels: UInt32 = 1
        static let bytesPerSample = MemoryLayout<Int16>.size
        static let pcmScale: Float = 32_768
        static let blockSamples = 6_000
        /// Playback starts once this much audio has arrived, or the stream
        /// ended.
        static let startBufferSeconds = 12
        /// The stream is not read further while this much audio waits to
        /// play.
        static let maxBufferedSeconds = 30
        static let maxBufferedSamples = maxBufferedSeconds * sampleRate
        /// The speeds read aloud offers, as multiples of how fast the voice
        /// speaks. The chat service plays the audio at the speed a request
        /// names, keeping the voice's pitch.
        static let speeds: [Double] = [1, 1.25, 1.5, 1.75, 2]
        static let voiceSpeed: Double = 1
        static let actionSize: CGFloat = 32
        static let actionIconSize: CGFloat = 16
    }

    enum WebSearch {
        static let defaultFetchMaxChars = 50_000
        static let noFetchCharLimit = -1
        static let fetchMaxCharOptions: [Int] = [5_000, 10_000, 20_000, 50_000, 100_000, noFetchCharLimit]
        static let promptInjectionCheckFeature = "promptInjectionCheck"
        static let webFetchMaxCharsFeature = "webFetchMaxChars"

        static func fetchMaxCharOptions(including current: Int) -> [Int] {
            if fetchMaxCharOptions.contains(current) { return fetchMaxCharOptions }
            return ([current] + fetchMaxCharOptions.filter { $0 != noFetchCharLimit }).sorted() + [noFetchCharLimit]
        }

        static func fetchMaxCharsLabel(for limit: Int) -> String {
            if limit == noFetchCharLimit { return "No limit" }
            if limit >= 1_000 && limit % 1_000 == 0 {
                return "\(limit / 1_000)k characters"
            }
            return "\(limit.formatted()) characters"
        }
    }

    /// The offer above the composer to notify the user once a reply that
    /// streams for a while is ready, and the push notifications it sets up.
    /// Mirrors the web app's StreamNotifyBanner.
    enum ReplyNotifications {
        /// Where the control plane keeps the devices it notifies for an
        /// account.
        static let devicesURL = URL(string: "\(API.baseURL)/api/notifications/devices")!
        static let tokenField = "token"
        static let kindField = "kind"
        static let fidKind = "fid"
        static let replacesTokenField = "replaces_token"
        static let requestTimeoutSeconds: TimeInterval = 30
        /// How long signing out waits for the control plane to forget this
        /// device before it goes on without it.
        static let unregisterTimeoutSeconds: TimeInterval = 5
        /// How long a reply streams before the offer shows.
        static let offerDelaySeconds: TimeInterval = 5
        /// How long the offer says it will notify, or could not, before it
        /// goes.
        static let answerShownSeconds: TimeInterval = 4
        /// How long a notification's tag opens its chat. One tapped later
        /// opens the app.
        static let tagRetentionSeconds: TimeInterval = 7 * 24 * 60 * 60
        /// What a reply notification's push names itself, and its tag.
        static let typeKey = "type"
        static let replyReadyType = "reply-ready"
        static let tagKey = "tag"
        static let offerMessage = "Want to be notified when the reply is ready?"
        static let confirmedMessage = "You'll be notified when the reply is ready."
        static let offerAlwaysMessage = "You'll be notified when the reply is ready. Would you like to always be notified?"
        static let failedMessage = "Notifications couldn't be enabled on this device."
        static let unconfirmedMessage = "Couldn't confirm a notification for this reply."
        static let notifyLabel = "Notify"
        static let notifyAlwaysLabel = "Notify always"
        static let enablingLabel = "Enabling…"
        static let dismissLabel = "Dismiss"
    }

    enum ReplyReports {
        /// Where Tinfoil's API takes reports of replies.
        static let url = URL(string: "\(API.baseURL)/api/chat/reports")!
        static let requestTimeoutSeconds: TimeInterval = 15
        static let client = "ios"
        /// The only answer that says the report was stored.
        static let storedStatus = 204
        static let unauthorizedStatus = 401
        static let tooManyRequestsStatus = 429
        /// How long a note can be, in UTF-16 code units as the other apps
        /// count it, which keeps it within what the API takes.
        static let noteMaxLength = 1000
        /// The note's least height at the default text size; it grows with
        /// the user's text size.
        static let noteMinHeight: CGFloat = 88
        /// A longer reply's text is cut to this many bytes of UTF-8.
        static let replyTextMaxBytes = 64 * 1024
        /// The model ids the API takes: up to this many of the ASCII letters,
        /// digits and modelPunctuation, starting with a letter or digit.
        static let modelMaxBytes = 128
        static let modelPunctuation = "._:/@+-"
        static let unknownVersion = "unknown"
        static let actionLabel = "Report this reply"
        static let actionIcon: TinfoilIcon = .flag
        static let sentMessage = "Thanks. Your report was sent."
        /// How long the thanks shows above the composer before it goes.
        static let sentShownSeconds: TimeInterval = 4
        static let dismissLabel = "Dismiss"
        static let offlineMessage = "You're offline. Your report wasn't sent."
        static let rateLimitedMessage = "You've sent a lot of reports recently. Try again later."
        static let failedMessage = "Your report couldn't be sent. Try again."
    }

    enum WebApp {
        /// Chat export lives on the web app's cloud-sync settings tab.
        static let exportChatsURL = URL(string: "https://chat.tinfoil.sh/#settings/cloud-sync")!
    }

    enum Share {
        static let shareBaseURL = "https://chat.tinfoil.sh"
        static let copyFeedbackDurationSeconds: TimeInterval = 2.0
    }

    enum Passkey {
        static let rpId = "tinfoil.sh"
        static let rpName = "Tinfoil Chat"
        /// Where older versions kept the passkey's PRF output.
        static let prfCacheKeychainAccount = "sh.tinfoil.passkey-prf-cache"
        static let syncCheckIntervalSeconds: TimeInterval = 30
    }

    // MARK: - Centralized UserDefaults Storage Keys
    // All keys use lowercase dash-case with a semantic `tinfoil-` prefix.
    // Aligned with the web app's storage-keys.ts where the same data is represented.
    enum StorageKeys {

        // MARK: - Auth
        enum Auth {
            static let state = "tinfoil-auth-state"
            static let userData = "tinfoil-auth-user-data"
            static let subscription = "tinfoil-auth-subscription"
        }

        // MARK: - App Settings
        enum Settings {
            static let selectedModel = "tinfoil-settings-selected-model"
            static let hapticFeedbackEnabled = "tinfoil-settings-haptic-feedback-enabled"
            static let appLock = "tinfoil-settings-app-lock"
            static let hideDuringCapture = "tinfoil-settings-hide-during-capture"
            static let blockAppIntents = "tinfoil-settings-block-app-intents"
            static let selectedLanguage = "tinfoil-settings-selected-language"
            static let webSearchEnabled = "tinfoil-settings-web-search-enabled"
            static let webSearchAvailable = "tinfoil-settings-web-search-available"
            static let piiCheckEnabled = "tinfoil-settings-pii-check-enabled"
            static let genUIEnabled = "tinfoil-settings-genui-enabled"
            static let reasoningEffort = "tinfoil-settings-reasoning-effort"
        static let autoIntelligence = "tinfoil-settings-auto-intelligence"
            static let thinkingEnabled = "tinfoil-settings-thinking-enabled"
            static let cloudSyncEnabled = "tinfoil-settings-cloud-sync-enabled"
            static let cloudSyncActiveTab = "tinfoil-settings-cloud-sync-active-tab"
            /// The order every chat list on this device shows its chats in.
            static let chatListOrder = "tinfoil-settings-chat-list-order"
            /// The size the conversation's text is set in on this device.
            static let chatTextSize = "tinfoil-settings-chat-text-size"
            static let localOnlyModeEnabled = "tinfoil-settings-local-only-mode-enabled"
            static let hasLaunchedBefore = "tinfoil-settings-has-launched-before"
            static let hasSeenPasskeyIntro = "tinfoil-settings-has-seen-passkey-intro"
            static let appLaunchCount = "tinfoil-settings-app-launch-count"
            static let hasSeenReviewPrompt = "tinfoil-settings-has-seen-review-prompt"
            static let hasCompletedOnboarding = "tinfoil-settings-has-completed-onboarding"
            /// Whether an older version ran on this install, recorded once
            /// as this version first launches.
            static let ranOlderVersion = "tinfoil-settings-ran-older-version"
        }

        // MARK: - User Personalization Preferences
        enum UserPrefs {
            static let personalizationEnabled = "tinfoil-user-prefs-personalization-enabled"
            static let nickname = "tinfoil-user-prefs-nickname"
            static let profession = "tinfoil-user-prefs-profession"
            static let traits = "tinfoil-user-prefs-traits"
            static let additionalContext = "tinfoil-user-prefs-additional-context"
            static let customPromptEnabled = "tinfoil-user-prefs-custom-prompt-enabled"
            static let customSystemPrompt = "tinfoil-user-prefs-custom-system-prompt"
        }

        // MARK: - Secret / Sensitive
        enum Secret {
            static let encryptionKeySetUp = "tinfoil-secret-encryption-key-set-up"
            /// The account an older version left signed in, whose claim on
            /// the encryption key it kept waits for the keychain.
            static let encryptionKeyClaim = "tinfoil-secret-encryption-key-claim"
            static let passkeyEnclaveKeyId = "tinfoil-secret-passkey-enclave-key-id"
            static let passkeyEnclaveCredentialId = "tinfoil-secret-passkey-enclave-credential-id"
            static let passkeyRecoveryDismissedKeyId = "tinfoil-secret-passkey-recovery-dismissed-key-id"
            /// Whether a start fresh on another device replaced the key this
            /// device held, until it holds the account's key again.
            static let passkeyResetElsewhere = "tinfoil-secret-passkey-reset-elsewhere"
            /// The key this device last offered to add a passkey of its own for.
            static let passkeyOfferedKeyId = "tinfoil-secret-passkey-offered-key-id"
            /// The passkeys each key is wrapped under, by the account whose
            /// key it is.
            static let knownPasskeyCredentialIdsPrefix = "tinfoil-secret-passkey-credential-ids-"
        }

        // MARK: - Workspaces
        enum Workspace {
            /// The workspace last open, by user.
            static let selectedPrefix = "tinfoil-workspace-selected-"
            /// Every organization's workspace opened on this device, by user,
            /// whose data signing out removes.
            static let openedPrefix = "tinfoil-workspace-opened-"
            /// Whether the user chose a workspace on this device, by user.
            static let chosenPrefix = "tinfoil-workspace-chosen-"
        }

        // MARK: - Reply notifications
        enum ReplyNotifications {
            /// The chat each reply notification opens, by the tag its push
            /// carries.
            static let tags = "tinfoil-reply-notifications-tags"
            /// The FCM token this device registered with the control plane,
            /// and the account it registered it for.
            static let registeredDevice = "tinfoil-reply-notifications-device"
            /// Whether Firebase holds a registration token of this device, and
            /// whether that token is still to be deleted.
            static let tokenState = "tinfoil-reply-notifications-token-state"
        }

        // MARK: - One-shot migration flags

        /// The previous client's record, by account, of a resealing sweep
        /// that could not go further; the harness owns the sweep now.
        static let legacyMigrationKeyPrefix = "tinfoil-migration-exhausted-keyset"
    }

    enum AppReview {
        static let minimumLaunchCount = 5
    }

    enum DeepLinks {
        static let scheme = "tinfoil"
        static let voiceHost = "voice"
    }

    enum HomeScreenQuickActions {
        static let newChat = "sh.tinfoil.TinfoilChat.new-chat"
        static let voiceMode = "sh.tinfoil.TinfoilChat.voice-mode"
        static let projects = "sh.tinfoil.TinfoilChat.projects"
        static let favorites = "sh.tinfoil.TinfoilChat.favorites"
    }

    enum RateLimit {
        static let proPlan = "pro"
        static let ultraPlan = "ultra"
        static let chatPlan = "chat"
        static let billingMonth = "Billing month"
        static let chatUsageTitle = "Usage"
        static let sessionWindowLabel = "Session"
        static let dayWindowLabel = "Day"
        static let fullPercent = 100.0

        /// The window of a subscriber's rolling usage limit, as its copy
        /// names it: "3-hour limit reached".
        static func usageWindow(_ hours: Int?) -> String? {
            guard let hours, hours > 0 else { return nil }
            return "\(hours)-hour"
        }

        static let usageWarningFraction = 0.8
        static let countdownMinute: TimeInterval = 60
        static let warningThreshold = 3
        static let checkAgainLabel = "Check again"
        static let checkingLabel = "Checking…"

        /// Chat paid with the workspace owner's API credits past the hourly
        /// limit. The app offers no way to buy them.
        enum Credits {
            static let choicePrefix = "api_credits_enabled_"
            static let personalWorkspace = "personal"
            static let legacyWorkspaces = "api_credits_workspaces"
            static let maximumLegacyRepairs = 3
            static let settingLabel = "Use API credits past the usage limit"
            static let useLabel = "Use API credits"
            static let consentTitle = "Limit reached. Would you like to continue with API credits?"
            static let continueLabel = "Continue"
            static let declineLabel = "Not now"
            static let spendLimitNotice = "Your API spend limit has been reached."
            static let failureTitle = "Couldn’t use API credits. Try again."
            /// Who the API credits are charged to, in the confirmation.
            static let personalPayer = "your"
            static let unnamedOrganizationPayer = "the organization's"
            static let balanceCurrencyCode = "USD"
        }
    }

    enum MessageQueue {
        static let maxQueuedMessages = 1
        /// Longest text preview shown for a queued message; mirrors the
        /// webapp's QUEUED_PREVIEW_MAX_LENGTH.
        static let previewMaxLength = 240
        static let previewLineLimit = 2
        static let imageThumbnailSize: CGFloat = 48
        /// What a message sent while its files were still uploading says
        /// while it waits for them.
        static let waitingForUploadsLabel = "Sends when uploads finish"
        static let uploadingAttachmentLabel = "Uploading"
        /// Between a message that came back to the composer unsent and what
        /// the user typed after it.
        static let returnedDraftSeparator = "\n\n"
    }

    enum Quote {
        /// The fewest characters a selection holds to be quoted; mirrors the
        /// webapp's MIN_SELECTION_LENGTH.
        static let minSelectionLength = 2
        /// Longest quote shown whole; a longer one shows this much of its
        /// start. Mirrors the webapp's QUOTE_PREVIEW_MAX_LENGTH.
        static let previewMaxLength = 240
        /// The lines the quote above the composer shows at most.
        static let previewLineLimit = 3
        static let actionLabel = "Quote"
        /// What a queued message holding only a quote is called; mirrors the
        /// webapp's queue.
        static let queuedLabel = "Quoted reply"
        static let icon: TinfoilIcon = .quote
        static let showMoreLabel = "Show more"
        static let showLessLabel = "Show less"
        /// The row a message's quote is, among those its row opens.
        static let expansionRowId = "quote"
    }

    /// The questions widget, whose questions the user answers in place.
    enum Questions {
        /// The Unicode code points an answer the user writes has at most,
        /// as the chat service takes it.
        static let writtenAnswerMaxScalars = 2000
    }

    enum Attachments {
        static let imageCompressionQuality: CGFloat = 0.85
        static let maxFileSizeBytes = SharedImportConfiguration.maximumDocumentSizeBytes
        static let previewThumbnailSize: CGFloat = 60
        /// The longest side of the preview a picked image shows while it
        /// uploads.
        static let thumbnailMaxDimension = 300
        static let previewMaxWidth: CGFloat = 200
        static let messageThumbnailSize: CGFloat = 80
        static let messageThumbnailColumns: Int = 3
        static let supportedDocumentExtensions = SharedImportConfiguration.supportedDocumentExtensions
        static let defaultImageMimeType = "image/jpeg"
        /// Why the composer will not send while it holds a file that failed.
        static let failedNotice = "Remove failed files to send your message"
        /// The text a document's preview shows before sending, which one text
        /// view lays out at once: enough to recognize the file, where a whole
        /// upload could hang the app.
        static let previewTextMaxCharacters = 20_000
        static let previewTextTruncatedNotice = "The preview shows only the beginning of this file."
    }

    /// Tiles that stand in for a file: an image thumbnail, a miniature
    /// rendering of a text document, or a file-type glyph.
    enum FilePreview {
        static let projectRowSize: CGFloat = 36
        static let cornerRadius: CGFloat = 6
        /// Files with these extensions are rendered as a miniature page of text.
        static let textExtensions: Set<String> = [
            "txt", "md", "csv", "json", "xml", "html", "yaml", "yml", "log",
            "swift", "py", "js", "ts", "go", "rs", "java", "kt", "c", "h", "cpp", "sh", "sql",
        ]
        /// Enough text to fill the tile at the smallest font without laying
        /// out the whole document.
        static let textMaxLines = 24
        static let textMaxCharacters = 600
        /// The text is intentionally too small to read; only the shape of
        /// the page shows through, as in a Finder document icon.
        static let textFontSize: CGFloat = 2.5
        static let textPadding: CGFloat = 3
    }

    /// Model-authored HTML artifacts rendered in a sandboxed web view.
    enum Artifacts {
        /// Origin the artifact document runs under. The reserved `.invalid`
        /// top-level domain never resolves, so the page gets working storage
        /// on a throwaway origin without any request reaching a real host.
        static let baseURL = URL(string: "https://artifact.invalid/")!
        static let contentRuleListIdentifier = "tinfoil-artifact-sandbox"
        static let imageScheme = "tinfoil-image"
        static let imageRequestLimit = 64

        /// Mermaid, which draws diagram artifacts, as
        /// `scripts/update-mermaid.sh` bundles it.
        static let mermaidScriptName = "mermaid.min"
        static let mermaidScriptExtension = "js"
        /// The script world the pictures of SVG and Mermaid artifacts are
        /// drawn in, apart from any script a page holds.
        static let pictureWorldName = "tinfoil-artifact-picture"
        /// The picture a card shows fits in this size, in points, and is
        /// drawn at the largest screen scale so it stays sharp on any.
        static let pictureMaxWidth: CGFloat = 480
        static let pictureMaxHeight: CGFloat = 320
        static let pictureScale: CGFloat = 3
        /// The space a card keeps for its picture while it is drawn.
        static let picturePlaceholderHeight: CGFloat = 120
        static let pictureCornerRadius: CGFloat = 8
        static let pictureCacheCostLimitBytes = 32 * 1024 * 1024
        static let pictureBytesPerPixel = 4
        /// The full view of a picture leaves this much space around it,
        /// in CSS pixels.
        static let picturePagePadding = 16
        /// SVG pictures are drawn on white, as most are drawn to be seen.
        /// Mermaid draws in the app's theme, on its card's surface.
        static let pictureLightBackground = "#FFFFFF"
        static let pictureDarkBackground = "#1C1C1E"
    }
}

// MARK: - Storage Keys Migration
// Record whether an older version ran and remove retired sync keys.
enum StorageKeysMigration {
    static let migrationCompleteKey = "tinfoil-settings-storage-keys-migrated"

    static func migrateIfNeeded(defaults: UserDefaults = .standard) {
        recordOlderVersion(defaults: defaults)
        for key in defaults.dictionaryRepresentation().keys
            where key.hasPrefix(Constants.StorageKeys.legacyMigrationKeyPrefix) {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: migrationCompleteKey)
    }

    /// Records, once, whether an older version ran on this install. Every
    /// version the control plane still supports set the migration marker
    /// the first time it launched, so the marker is there before this
    /// version first sets it exactly when one of them ran here.
    static func recordOlderVersion(defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: Constants.StorageKeys.Settings.ranOlderVersion) == nil else { return }
        defaults.set(defaults.bool(forKey: migrationCompleteKey), forKey: Constants.StorageKeys.Settings.ranOlderVersion)
    }
}
 
