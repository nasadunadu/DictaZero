import Foundation
import AppKit

/// Keeps menu-bar red-dot badge logic and one-shot desktop update banner notifications
/// modularized outside `AppState.swift`.
extension AppState {
    static let notifiedUpdateBannerVersionKey = "tz_notified_update_banner_version"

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
