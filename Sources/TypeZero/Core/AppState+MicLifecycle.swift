import Foundation
import AppKit

extension AppState {
    /// Immediately releases Built-In mic warm standby whenever the Mac sleeps, display sleeps, screen locks,
    /// or user switches away (never silently re-opens the mic without explicit dictation).
    func installMicLifecyclePrivacyGuards() {
        guard lifecycleMicObservers.isEmpty else { return }
        let wsCenter = NSWorkspace.shared.notificationCenter
        let releaseNames: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]
        for name in releaseNames {
            let obs = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if self.isSessionActive {
                        self.cancelDictationSession()
                    }
                    self.asrEngine.shutdownHardwareImmediately()
                }
            }
            lifecycleMicObservers.append(obs)
        }

        let distCenter = DistributedNotificationCenter.default()
        let lockObs = distCenter.addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isSessionActive {
                    self.cancelDictationSession()
                }
                self.asrEngine.shutdownHardwareImmediately()
            }
        }
        lifecycleMicObservers.append(lockObs)
    }
}
