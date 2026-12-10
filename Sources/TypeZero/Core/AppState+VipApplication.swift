import Foundation
import AppKit

public struct VipApplicationNotice: Equatable, Sendable {
    public let applicationId: Int
    public let isApproved: Bool
    public let message: String
}

extension AppState {
    public var isRegisteredCloudUser: Bool {
        guard let user = cloudUser else { return false }
        return !user.isGuestAccount
    }

    public var latestVipApplication: CloudVipApplicationStatus? {
        guard isRegisteredCloudUser else { return nil }
        return cloudUser?.latestApplication
    }

    public var hasPendingVipApplication: Bool {
        latestVipApplication?.isPending == true
    }

    nonisolated static func shouldNotifyApplicationDecision(
        latest: CloudVipApplicationStatus,
        previous: CloudVipApplicationStatus?,
        lastNotifiedToken: String?,
        trialIsUsable: Bool
    ) -> Bool {
        if latest.isApproved {
            let token = "\(latest.id):approved"
            if lastNotifiedToken == token { return false }
            let transitionedFromPending = previous?.id == latest.id && previous?.isPending == true
            return transitionedFromPending || (trialIsUsable && latest.reviewedAt != nil)
        }
        if latest.isRejected {
            let token = "\(latest.id):rejected"
            return lastNotifiedToken != token
        }
        return false
    }

    func handleVipApplicationStatusTransition(previousUser: CloudUserProfile?, currentUser: CloudUserProfile) {
        guard !currentUser.isGuestAccount, let latest = currentUser.latestApplication else {
            return
        }
        let defaultsKey = "tz_vip_app_notified_\(currentUser.email.lowercased())"
        let lastToken = UserDefaults.standard.string(forKey: defaultsKey)

        guard Self.shouldNotifyApplicationDecision(
            latest: latest,
            previous: previousUser?.latestApplication,
            lastNotifiedToken: lastToken,
            trialIsUsable: currentUser.effectiveTrial.isUsable
        ) else {
            return
        }

        if latest.isApproved {
            UserDefaults.standard.set("\(latest.id):approved", forKey: defaultsKey)
            UserDefaults.standard.removeObject(forKey: "tz_trial_graduated_shown_\(currentUser.email.lowercased())")
            if currentUser.effectiveTrial.isUsable {
                llmConfig.useOfficialCloudTrial = true
                llmConfig.selectASRProvider(.volcSeedASR)
            }
            let msg = L10n.t("engines.vip.noticeApproved")
            vipApplicationNotice = VipApplicationNotice(applicationId: latest.id, isApproved: true, message: msg)
            cloudAuthMessage = msg
            statusBanner = "🎉 \(msg)"
            VipDecisionBannerController.shared.show(
                isApproved: true,
                title: L10n.t("engines.vip.popupApprovedTitle"),
                message: L10n.t("engines.vip.popupApprovedBody"),
                actionLabel: L10n.t("engines.vip.popupOpenEnginesBtn"),
                colorScheme: llmConfig.appearance.colorScheme
            ) { [weak self] in
                self?.enginePanelTargetMode = .official
                self?.selectedTab = .engines
                TypeZeroAppDelegate.openMainWindowAction?()
                NSApp.activate(ignoringOtherApps: true)
            }
        } else if latest.isRejected {
            UserDefaults.standard.set("\(latest.id):rejected", forKey: defaultsKey)
            let reason = (latest.reviewNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = reason.isEmpty
                ? L10n.t("engines.vip.noticeRejectedFallback")
                : L10n.f("engines.vip.noticeRejectedWithReason", reason)
            vipApplicationNotice = VipApplicationNotice(applicationId: latest.id, isApproved: false, message: msg)
            statusBanner = msg
            VipDecisionBannerController.shared.show(
                isApproved: false,
                title: L10n.t("engines.vip.popupRejectedTitle"),
                message: msg,
                actionLabel: L10n.t("engines.vip.popupOpenEnginesBtn"),
                colorScheme: llmConfig.appearance.colorScheme
            ) { [weak self] in
                self?.enginePanelTargetMode = .official
                self?.selectedTab = .engines
                TypeZeroAppDelegate.openMainWindowAction?()
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    public func dismissVipApplicationNotice() {
        vipApplicationNotice = nil
    }

    func syncVipApplicationPolling() {
        guard hasPendingVipApplication else {
            stopVipApplicationPolling()
            return
        }
        guard vipApplicationPollTask == nil else { return }
        vipApplicationPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard !Task.isCancelled, let self else { break }
                guard self.hasPendingVipApplication else { break }
                await self.refreshCloudAccount()
            }
            self?.vipApplicationPollTask = nil
        }
    }

    func stopVipApplicationPolling() {
        vipApplicationPollTask?.cancel()
        vipApplicationPollTask = nil
    }
}
