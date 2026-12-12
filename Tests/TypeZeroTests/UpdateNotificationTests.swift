import Foundation
import Testing
@testable import TypeZeroKit

@Suite("Menu-Bar Update Red Dot & One-Shot Desktop Banner", .tags(.t1, .flow, .boundary))
struct UpdateNotificationTests {
    @Test("Desktop update banner triggers strictly once per new version, defers during active dictation, and skips intermediate versions cleanly")
    func oneShotDesktopUpdateBannerPolicy() {
        // 1. Fresh newer release (skipping 0.7.3 directly from 0.7.2 -> 0.7.4) while idle -> MUST show!
        #expect(AppState.shouldPresentDesktopUpdateBanner(
            manifestVersion: "0.7.4",
            currentVersion: "0.7.2",
            lastNotifiedVersion: "",
            skippedVersion: "",
            isInstalling: false,
            isSessionActive: false,
            isFinalizing: false
        ) == true)

        // 2. Same version already notified once -> MUST NOT pop again!
        #expect(AppState.shouldPresentDesktopUpdateBanner(
            manifestVersion: "0.7.4",
            currentVersion: "0.7.2",
            lastNotifiedVersion: "0.7.4",
            skippedVersion: "",
            isInstalling: false,
            isSessionActive: false,
            isFinalizing: false
        ) == false)

        // 3. Newer release arrives (0.7.5) after 0.7.4 was already notified -> MUST pop once for 0.7.5!
        #expect(AppState.shouldPresentDesktopUpdateBanner(
            manifestVersion: "0.7.5",
            currentVersion: "0.7.2",
            lastNotifiedVersion: "0.7.4",
            skippedVersion: "",
            isInstalling: false,
            isSessionActive: false,
            isFinalizing: false
        ) == true)

        // 4. Active dictation or finalization -> MUST NOT interrupt user!
        #expect(AppState.shouldPresentDesktopUpdateBanner(
            manifestVersion: "0.7.4",
            currentVersion: "0.7.2",
            lastNotifiedVersion: "",
            skippedVersion: "",
            isInstalling: false,
            isSessionActive: true,
            isFinalizing: false
        ) == false)
        #expect(AppState.shouldPresentDesktopUpdateBanner(
            manifestVersion: "0.7.4",
            currentVersion: "0.7.2",
            lastNotifiedVersion: "",
            skippedVersion: "",
            isInstalling: false,
            isSessionActive: false,
            isFinalizing: true
        ) == false)

        // 5. Skipped, already installing, or same/older version -> MUST NOT pop!
        #expect(AppState.shouldPresentDesktopUpdateBanner(
            manifestVersion: "0.7.4",
            currentVersion: "0.7.2",
            lastNotifiedVersion: "",
            skippedVersion: "0.7.4",
            isInstalling: false,
            isSessionActive: false,
            isFinalizing: false
        ) == false)
        #expect(AppState.shouldPresentDesktopUpdateBanner(
            manifestVersion: "0.7.4",
            currentVersion: "0.7.2",
            lastNotifiedVersion: "",
            skippedVersion: "",
            isInstalling: true,
            isSessionActive: false,
            isFinalizing: false
        ) == false)
        #expect(AppState.shouldPresentDesktopUpdateBanner(
            manifestVersion: "0.7.4",
            currentVersion: "0.7.4",
            lastNotifiedVersion: "",
            skippedVersion: "",
            isInstalling: false,
            isSessionActive: false,
            isFinalizing: false
        ) == false)
    }

    @Test("Menu-bar red dot reflects availableUpdate, skippedUpdateVersion, and isInstallingUpdate accurately")
    @MainActor
    func menuBarUpdateDotState() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_upd_dot_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: dir, resultingItemURL: nil) }

        let state = AppState(forQAPreview: true, isolatedStorageDirectory: dir)
        state.skippedUpdateVersion = ""
        #expect(state.shouldShowMenuBarUpdateDot == false)

        let manifest = AppVersionManifest(
            ok: true,
            version: "9.9.9",
            tag: "v9.9.9",
            name: nil,
            publishedAt: nil,
            releaseNotes: nil,
            releaseUrl: nil,
            macos: nil
        )
        state.availableUpdate = manifest
        #expect(state.shouldShowMenuBarUpdateDot == true)

        state.isInstallingUpdate = true
        #expect(state.shouldShowMenuBarUpdateDot == false)

        state.isInstallingUpdate = false
        state.skippedUpdateVersion = "9.9.9"
        #expect(state.shouldShowMenuBarUpdateDot == false)
    }
}
