import Foundation
import AppKit

/// Tracks official TypeZero cloud authentication expiration within the current expiration cycle:
/// - Notifies the user immediately on the 1st 401 failure (never waits for consecutive failover thresholds).
/// - Throttles duplicate popups for subsequent failures in the same expiration cycle.
/// - Resets immediately upon re-login or successful token refresh so future cycles alert cleanly again.
/// - Strictly ignores non-official BYOK modes (`isOfficialCloudMode == false`).
public struct CloudAuthExpirationTracker: Equatable, Sendable {
    public private(set) var isExpired: Bool = false
    public private(set) var hasNotifiedInCurrentCycle: Bool = false
    public private(set) var lastSource: String = ""
    public private(set) var lastReason: String = ""

    public init() {}

    @discardableResult
    public mutating func recordExpiration(
        isOfficialCloudMode: Bool,
        source: String,
        reason: String
    ) -> (accepted: Bool, shouldNotifyUser: Bool) {
        guard isOfficialCloudMode else {
            return (false, false)
        }
        isExpired = true
        lastSource = source
        lastReason = reason
        if !hasNotifiedInCurrentCycle {
            hasNotifiedInCurrentCycle = true
            return (true, true)
        }
        return (true, false)
    }

    public mutating func recordRecovery() {
        isExpired = false
        hasNotifiedInCurrentCycle = false
        lastSource = ""
        lastReason = ""
    }
}

extension AppState {
    public static let cloudAuthExpiredAlertTitle = "言说云账号登录已过期"
    public static let cloudAuthExpiredUserMessage =
        "言说云账号登录已过期，当前已临时切换本地离线识别，请打开设置重新登录恢复云端高精识别"
    public static let cloudAuthExpiredActionLabel = "打开设置重新登录"

    /// Unified handler for cloud ASR failover events from `StreamingASREngine`.
    /// When official cloud ASR fails with HTTP 401 (`isAuthExpired == true`), immediately alerts the user
    /// on the 1st occurrence and records `authExpired=true shown=<bool>` in the trace log.
    /// Non-official BYOK sessions (`useOfficialCloudTrial == false`) never trigger the official cloud expired alert.
    @discardableResult
    func handleCloudASRFailoverEvent(
        sessionToken: UInt64,
        reason: String,
        isAuthExpired: Bool
    ) -> Bool {
        let decision = cloudASRFailoverGate.recordFailure(sessionToken: sessionToken)
        if isAuthExpired && llmConfig.useOfficialCloudTrial {
            let notifiedNow = handleOfficialCloudAuthExpired(
                source: "asr_ws",
                detail: reason,
                sessionToken: sessionToken
            )
            ContextInjector.appendInjectionTrace(
                "asrFailover count=\(decision.count) shown=\(notifiedNow) authExpired=true reason=\(reason)"
            )
            return notifiedNow
        }

        ContextInjector.appendInjectionTrace(
            "asrFailover count=\(decision.count) shown=\(decision.shouldNotify) authExpired=false reason=\(reason)"
        )
        if decision.shouldNotify {
            statusBanner = "✈️ 云端语音连续 \(decision.count) 次异常，离线热备已接管：\(reason)"
            isShowingCloudASRFailoverBanner = true
        }
        if isUsingDoubaoVoucher {
            Task { [weak self] in
                await self?.refreshVoucherStatusIfApplicable(notifyUserOnLowOrExhausted: true)
            }
        }
        return decision.shouldNotify
    }

    /// Unified entry point for official TypeZero cloud 401 expiration across `/api/asr/ws`, `/api/me`,
    /// `/api/llm/v1/chat/completions`, and `/api/llm/v1/models`.
    /// Returns `true` when this call presented the user-visible notification (1st occurrence in this cycle).
    @discardableResult
    func handleOfficialCloudAuthExpired(
        source: String,
        detail: String,
        sessionToken: UInt64 = 0
    ) -> Bool {
        let outcome = cloudAuthExpirationTracker.recordExpiration(
            isOfficialCloudMode: llmConfig.useOfficialCloudTrial,
            source: source,
            reason: detail
        )
        guard outcome.accepted else {
            return false
        }

        isCloudAuthExpired = true
        let persistedClear = saveCloudJWTOverrideForTesting?("") ?? KeychainHelper.saveCloudJWT("")
        if !persistedClear {
            statusBanner = Self.keychainWriteFailedMessage
        } else {
            statusBanner = "⚠️ \(Self.cloudAuthExpiredUserMessage)"
        }
        cloudUser = nil
        cloudAuthMessage = Self.cloudAuthExpiredUserMessage
        isShowingCloudASRFailoverBanner = true
        syncASREngineConfig()

        let sanitizedDetail = detail
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(80)
        ContextInjector.appendInjectionTrace(
            "cloudAuthExpired source=\(source) token=\(sessionToken) shown=\(outcome.shouldNotifyUser) detail=\(sanitizedDetail)"
        )

        if outcome.shouldNotifyUser {
            onCloudAuthExpiredNoticePresented?(
                Self.cloudAuthExpiredAlertTitle,
                Self.cloudAuthExpiredUserMessage,
                source
            )
            VipDecisionBannerController.shared.show(
                isApproved: false,
                title: Self.cloudAuthExpiredAlertTitle,
                message: Self.cloudAuthExpiredUserMessage,
                actionLabel: Self.cloudAuthExpiredActionLabel,
                colorScheme: llmConfig.appearance.colorScheme
            ) { [weak self] in
                self?.enginePanelTargetMode = .official
                self?.selectedTab = .engines
                TypeZeroAppDelegate.openMainWindowAction?()
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        return outcome.shouldNotifyUser
    }

    /// Applies a validated sliding-refreshed cloud JWT to in-memory engine state and clears any expired state.
    func handleOfficialCloudTokenRefreshed(_ newToken: String) {
        guard CloudTokenRefreshHandler.isValidJWTStructure(newToken) else { return }
        asrEngine.cloudTrialJWT = newToken
        if isCloudAuthExpired || cloudAuthExpirationTracker.isExpired {
            clearCloudAuthExpirationState()
        }
    }

    /// Clears official cloud authentication expiration state and resets per-cycle alert throttling
    /// once the user re-authenticates or refreshes credentials successfully.
    func clearCloudAuthExpirationState() {
        cloudAuthExpirationTracker.recordRecovery()
        isCloudAuthExpired = false
        cloudASRFailoverGate.reset()
        if statusBanner.contains(Self.cloudAuthExpiredUserMessage) {
            statusBanner = ""
            isShowingCloudASRFailoverBanner = false
        }
        if cloudAuthMessage == Self.cloudAuthExpiredUserMessage {
            cloudAuthMessage = ""
        }
    }
}
