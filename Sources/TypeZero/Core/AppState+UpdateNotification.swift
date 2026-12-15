import Foundation
import AppKit

/// Keeps menu-bar red-dot badge logic and one-shot desktop update banner notifications
/// modularized outside `AppState.swift`.
extension AppState {
    static let notifiedUpdateBannerVersionKey = "tz_notified_update_banner_version"
    nonisolated public static let activityUpdateCheckMinInterval: TimeInterval = 30 * 60
    nonisolated public static let failedUpdateAttemptRetryCooldown: TimeInterval = 60

    /// Pure deterministic eligibility gate for silent update checks triggered by system wake, screen unlock,
    /// or opening the menu bar popover:
    /// - Throttles to once every `30 minutes` (`1800s`) after a successful check;
    /// - If the previous attempt failed transiently (e.g. Wi-Fi still re-associating right after sleep), allows retry after `60s`;
    /// - Never runs during active dictation, session finalization, or an in-flight check/install.
    nonisolated public static func shouldTriggerActivityUpdateCheck(
        lastSucceededAt: Date?,
        lastAttemptedAt: Date?,
        now: Date,
        minInterval: TimeInterval = activityUpdateCheckMinInterval,
        retryCooldown: TimeInterval = failedUpdateAttemptRetryCooldown,
        isChecking: Bool,
        isInstalling: Bool,
        isSessionActive: Bool,
        isFinalizing: Bool
    ) -> Bool {
        guard !isChecking, !isInstalling, !isSessionActive, !isFinalizing else {
            return false
        }
        if let lastSucceededAt, now.timeIntervalSince(lastSucceededAt) < minInterval {
            return false
        }
        if let lastAttemptedAt, now.timeIntervalSince(lastAttemptedAt) < retryCooldown {
            return false
        }
        return true
    }

    /// Opportunistically checks for updates in the background when the user wakes/unlocks the Mac or opens the menu bar popover,
    /// provided at least `30 minutes` have elapsed since the last completed check.
    public func maybeCheckForUpdatesOnUserActivity(now: Date = Date()) {
        guard !isQAPreviewInstance else { return }
        guard Self.shouldTriggerActivityUpdateCheck(
            lastSucceededAt: lastSuccessfulUpdateCheckAt,
            lastAttemptedAt: lastUpdateCheckAttemptAt,
            now: now,
            isChecking: isCheckingForUpdate,
            isInstalling: isInstallingUpdate,
            isSessionActive: isSessionActive,
            isFinalizing: isFinalizingSession
        ) else {
            return
        }
        Task { @MainActor [weak self] in
            await self?.checkForUpdates(manual: false)
        }
    }

    /// Red dot on the menu bar status icon: visible whenever a newer release is available,
    /// not currently installing, and not explicitly skipped by the user.
    public var shouldShowMenuBarUpdateDot: Bool {
        guard let upd = availableUpdate, !isInstallingUpdate else { return false }
        return upd.effectiveMacOSVersion != skippedUpdateVersion
    }

    /// Pure deterministic eligibility gate: guarantees each new release triggers at most ONE
    /// non-intrusive desktop toast, never interrupts active dictation, and skips intermediate versions cleanly.
    nonisolated public static func shouldPresentDesktopUpdateBanner(
        manifestVersion: String,
        currentVersion: String,
        lastNotifiedVersion: String,
        skippedVersion: String,
        isInstalling: Bool,
        isSessionActive: Bool,
        isFinalizing: Bool
    ) -> Bool {
        let target = manifestVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty,
              !isInstalling,
              !isSessionActive,
              !isFinalizing,
              target != lastNotifiedVersion,
              target != skippedVersion else {
            return false
        }
        return AppUpdater.isNewerVersion(target, than: currentVersion)
    }

    /// Presents the non-activating top-right desktop update banner at most once per version.
    /// If the user is actively dictating when the background poll finishes, defers quietly until idle.
    func maybePresentOneTimeUpdateBanner(for manifest: AppVersionManifest, attempt: Int = 0) {
        guard !isQAPreviewInstance else { return }

        if isSessionActive || isFinalizingSession {
            guard attempt < 12 else { return }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, self.availableUpdate?.effectiveMacOSVersion == manifest.effectiveMacOSVersion else { return }
                self.maybePresentOneTimeUpdateBanner(for: manifest, attempt: attempt + 1)
            }
            return
        }

        let targetVersion = manifest.effectiveMacOSVersion
        let targetTag = manifest.effectiveMacOSTag
        let lastNotified = UserDefaults.standard.string(forKey: Self.notifiedUpdateBannerVersionKey) ?? ""
        guard Self.shouldPresentDesktopUpdateBanner(
            manifestVersion: targetVersion,
            currentVersion: currentAppVersion,
            lastNotifiedVersion: lastNotified,
            skippedVersion: skippedUpdateVersion,
            isInstalling: isInstallingUpdate,
            isSessionActive: isSessionActive,
            isFinalizing: isFinalizingSession
        ) else {
            return
        }

        // Persist before presenting so each version can trigger the desktop banner strictly ONCE.
        UserDefaults.standard.set(targetVersion, forKey: Self.notifiedUpdateBannerVersionKey)

        let title = L10n.f("update.toast.title", targetTag)
        let message = L10n.t("update.banner.subtitle")
        let actionLabel = L10n.t("update.banner.action")
        let laterLabel = L10n.t("update.toast.later")

        UpdateBannerController.shared.show(
            versionTag: targetTag,
            title: title,
            message: message,
            actionLabel: actionLabel,
            laterLabel: laterLabel,
            colorScheme: llmConfig.appearance.colorScheme,
            onUpdateNow: { [weak self] in
                guard let self else { return }
                self.selectedTab = .settings
                self.selectedSettingsTab = .account
                TypeZeroAppDelegate.openMainWindowAction?()
                Task { @MainActor in
                    await self.installAvailableUpdate()
                }
            },
            onLater: {
                // Keep the quiet red dot on the menu bar icon; never re-pop the banner for this version.
            }
        )
    }
}
