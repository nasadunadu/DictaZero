import Foundation
import AppKit
import Testing
@testable import TypeZeroKit

private final class CountingRejectURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestCount: Int = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCount += 1
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }

    override func stopLoading() {}
}

@Suite("Updater Pre-Flight SHA-256 & Hotkey Self-Healing Reliability", .tags(.t1, .flow, .boundary))
struct ReliabilityHardeningTests {
    @Test("AppUpdater.isValidSHA256 enforces exact 64-char hex digest")
    func sha256Validation() {
        #expect(AppUpdater.isValidSHA256(String(repeating: "a", count: 64)) == true)
        #expect(AppUpdater.isValidSHA256("  " + String(repeating: "F", count: 64) + "\n") == true)
        #expect(AppUpdater.isValidSHA256("") == false)
        #expect(AppUpdater.isValidSHA256(nil) == false)
        #expect(AppUpdater.isValidSHA256(String(repeating: "a", count: 63)) == false)
        #expect(AppUpdater.isValidSHA256(String(repeating: "z", count: 64)) == false)
    }

    @Test("AppUpdater rejects missing SHA-256 BEFORE initiating any DMG download request")
    func preflightRejectsMissingShaBeforeDownload() async {
        CountingRejectURLProtocol.requestCount = 0
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [CountingRejectURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)

        let manifest = AppVersionManifest(
            ok: true,
            version: "0.7.5",
            tag: "v0.7.5",
            name: "DictaZero v0.7.5",
            publishedAt: nil,
            releaseNotes: nil,
            releaseUrl: nil,
            macos: MacOSReleaseAsset(
                dmgUrl: "https://dictazero.mykkai.com/downloads/DictaZero-v0.7.5-macOS-arm64.dmg",
                fallbackDmgUrl: nil,
                fileName: "DictaZero-v0.7.5-macOS-arm64.dmg",
                sizeBytes: 20_000_000,
                sha256: ""
            )
        )

        var threwMissingSha = false
        do {
            _ = try await AppUpdater.downloadAndInstallMacOSUpdate(
                manifest: manifest,
                urlSession: mockSession,
                onProgress: { _, _ in }
            )
        } catch let err as AppUpdaterError {
            if case .downloadFailed(let msg) = err, msg.contains("SHA-256") {
                threwMissingSha = true
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(threwMissingSha == true)
        #expect(CountingRejectURLProtocol.requestCount == 0)
    }

    @Test("HotkeyMonitor.restartIfStarted is safe when stopped and increments restartCount when started")
    @MainActor
    func hotkeyRestartLifecycle() {
        let monitor = HotkeyMonitor()
        monitor.triggerOption = .rightOption

        // Calling restartIfStarted before start() must remain a safe no-op
        monitor.restartIfStarted()
        #expect(monitor.restartCount == 0)

        monitor.start()
        monitor.restartIfStarted()
        #expect(monitor.restartCount == 1)

        monitor.stop()
        monitor.restartIfStarted()
        #expect(monitor.restartCount == 1)
    }

    @Test("HotkeyMonitor recovers cleanly when a modifier release event was dropped")
    @MainActor
    func hotkeyRecoversDroppedReleaseEdge() {
        let monitor = HotkeyMonitor()
        monitor.triggerOption = .rightOption

        // Simulate dropped release while physicallyDown = true, then receive a fresh Right Option press
        monitor.simulateStuckTransientModifierForTesting(channel: .dictate, physicallyDown: true, swallowNextRelease: false)
        let pressFlags = NSEvent.ModifierFlags.option.rawValue | HotkeyMonitor.nxDeviceRightAltMask
        let recoveredPress = monitor.recoverStaleTransientStateIfNeeded(keyCode: 61, rawFlags: pressFlags)
        #expect(recoveredPress == true)
        #expect(monitor.isTransientModifierStuckForTesting == false)

        // Simulate stuck swallowNextReleaseAfterInstantStop, then receive release flags
        monitor.simulateStuckTransientModifierForTesting(channel: .dictate, physicallyDown: true, swallowNextRelease: true)
        let recoveredRelease = monitor.recoverStaleTransientStateIfNeeded(keyCode: 61, rawFlags: 0)
        #expect(recoveredRelease == true)
        #expect(monitor.isTransientModifierStuckForTesting == false)
    }
}
