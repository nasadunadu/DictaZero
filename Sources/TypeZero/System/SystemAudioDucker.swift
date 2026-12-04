import Foundation
import AppKit
import CoreAudio
import AudioToolbox

/// Thread-safe macOS dictation media pauser + CoreAudio output muter.
/// - When dictation starts:
///   1) Immediately silences the default output device in <1ms via CoreAudio HAL mute + AVRCP volume ducking
///      (preventing speaker/headphone bleed into the opening syllable);
///   2) Queries public macOS 14.2+ CoreAudio per-process output activity (`kAudioHardwarePropertyProcessObjectList`),
///      ignoring TypeZero's own process/bundleID so pet sounds never masquerade as music;
///   3) If external processes are actively outputting audio, pauses cleanly via `MRMediaRemoteSendCommand(kMRPause)`.
///      Only if an allowlisted native media player (`mediaKeyPlayerAllowlist`) ignores MediaRemote after 150ms does it
///      fall back ONCE to synthetic hardware Play/Pause key (never sent to browsers or silent players!).
/// - When dictation ends:
///   Restores CoreAudio output volume/mute state first (with Bluetooth A2DP re-checks at +450ms/+1200ms), then
///   resumes playback ONLY if `strategy != .none` and none of the paused targets were already resumed manually.
public final class SystemAudioDucker: @unchecked Sendable {
    public enum MediaPauseStrategy: Equatable, Sendable {
        case none
        case mediaRemote
        case mediaKey
    }

    public enum MediaRemotePauseCheckAction: Equatable, Sendable {
        case pausedByMediaRemote(pausedBundleIDs: Set<String>)
        case fallbackToMediaKey(allowlistedTargets: Set<String>)
        case giveUpMuteOnly
    }

    private struct MutedDeviceSnapshot {
        let deviceID: AudioDeviceID
        let didSetHardwareMute: Bool
        let savedVirtualMainVolume: Float32?
        let savedChannelVolumes: [AudioObjectPropertyElement: Float32]
    }

    private enum MediaRemoteBridge {
        private static let kMRPlay: UInt32 = 0
        private static let kMRPause: UInt32 = 1

        private typealias SendCommandFn = @convention(c) (UInt32, CFDictionary?) -> Bool
        private typealias GetNowPlayingIsPlayingFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void

        private static let handle: UnsafeMutableRawPointer? = dlopen(
            "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
            RTLD_LAZY
        )

        private static let sendCommandSym: SendCommandFn? = {
            guard let h = handle, let sym = dlsym(h, "MRMediaRemoteSendCommand") else { return nil }
            return unsafeBitCast(sym, to: SendCommandFn.self)
        }()

        private static let getNowPlayingIsPlayingSym: GetNowPlayingIsPlayingFn? = {
            guard let h = handle, let sym = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") else { return nil }
            return unsafeBitCast(sym, to: GetNowPlayingIsPlayingFn.self)
        }()

        private static let probeQueue = DispatchQueue(label: "io.github.typezero.audio.ducker.mrprobe", qos: .userInteractive)

        /// Non-blocking bounded probe (`<= 25ms`) of macOS MediaRemote NowPlaying playback state.
        /// Returns `nil` when MediaRemote is unavailable or restricted by macOS privacy policy.
        static func queryNowPlayingIsPlaying(timeoutMs: Int = 25) -> Bool? {
            guard let fn = getNowPlayingIsPlayingSym else { return nil }
            final class ResultBox: @unchecked Sendable {
                let lock = NSLock()
                var value: Bool?
            }
            let box = ResultBox()
            let sema = DispatchSemaphore(value: 0)
            fn(probeQueue) { playing in
                box.lock.lock()
                box.value = playing
                box.lock.unlock()
                sema.signal()
            }
            _ = sema.wait(timeout: .now() + .milliseconds(timeoutMs))
            box.lock.lock()
            let result = box.value
            box.lock.unlock()
            return result
        }

        @discardableResult
        static func sendPause() -> Bool {
            sendCommandSym?(kMRPause, nil) ?? false
        }

        @discardableResult
        static func sendPlay() -> Bool {
            sendCommandSym?(kMRPlay, nil) ?? false
        }

        /// Posts a synthetic macOS hardware Play/Pause media key (NX_KEYTYPE_PLAY = 16) on main thread.
        /// Used ONLY as a verified fallback when `MRMediaRemoteSendCommand(kMRPause)` does not stop an allowlisted player.
        static func postSystemPlayPauseMediaKey() {
            let postBlock = {
                let keyPlay = 16 // NX_KEYTYPE_PLAY
                let downData1 = (keyPlay << 16) | (0xa << 8)
                let upData1 = (keyPlay << 16) | (0xb << 8)
                if let downEv = NSEvent.otherEvent(
                    with: .systemDefined,
                    location: .zero,
                    modifierFlags: NSEvent.ModifierFlags(rawValue: 0xa00),
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    subtype: 8,
                    data1: downData1,
                    data2: -1
                ) {
                    downEv.cgEvent?.post(tap: .cgSessionEventTap)
                }
                if let upEv = NSEvent.otherEvent(
                    with: .systemDefined,
                    location: .zero,
                    modifierFlags: NSEvent.ModifierFlags(rawValue: 0xb00),
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    subtype: 8,
                    data1: upData1,
                    data2: -1
                ) {
                    upEv.cgEvent?.post(tap: .cgSessionEventTap)
                }
            }
            if Thread.isMainThread {
                postBlock()
            } else {
                DispatchQueue.main.async(execute: postBlock)
            }
        }
    }

    public static let mediaKeyPlayerAllowlist: Set<String> = [
        "com.apple.Music",
        "com.spotify.client",
        "com.tencent.QQMusicMac",
        "com.netease.163music",
        "com.apple.podcasts",
        "com.apple.TV",
        "com.colliderli.iina",
        "org.videolan.vlc"
    ]

    /// Media players and web browsers that legitimately register macOS MediaRemote NowPlaying sessions.
    /// Non-media apps (IDEs like Antigravity/VSCode, IM apps like WeChat/Slack/Feishu, system chime helpers)
    /// are strictly excluded from `kMRPause`/`kMRPlay` so transient chimes NEVER trigger a global `kMRPlay`
    /// that launches Apple Music! (They are still silenced cleanly via CoreAudio hardware mute/ducking.)
    public static let mediaPausableBundleIDAllowlist: Set<String> = mediaKeyPlayerAllowlist.union([
        "com.google.Chrome",
        "com.apple.Safari",
        "com.apple.WebKit",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "company.thebrowser.dia",
        "org.mozilla.firefox",
        "com.brave.Browser",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi",
        "com.apple.QuickTimePlayerX",
        "com.firecore.infuse",
        "com.luna.music",
        "com.bytedance.soda",
        "com.kugou.mac",
        "cn.kuwo.KuwoMusic",
        "com.bilibili.app.mac",
        "tv.danmaku.bili",
        "com.douyu.mac",
        "com.ximalaya.ting.mac",
        "com.tidal.desktop",
        "com.deezer.deezer-desktop",
        "com.amazon.music",
        "com.plexapp.plexdesktop"
    ])

    private static let ownBundleFallbackID = "io.github.typezero.macos"
    private static let queueSpecificKey = DispatchSpecificKey<UInt8>()

    private let duckerQueue = DispatchQueue(label: "io.github.typezero.audio.ducker", qos: .userInteractive)
    private var isSessionActive: Bool = false
    private var primarySnapshot: MutedDeviceSnapshot?
    private var secondarySnapshot: MutedDeviceSnapshot?
    private var mediaPauseStrategy: MediaPauseStrategy = .none
    private var pausedBundleIDs: Set<String> = []
    private var owedResumeStrategy: MediaPauseStrategy = .none
    private var owedPausedBundleIDs: Set<String> = []
    private var sessionGeneration: UInt64 = 0

    public init() {
        duckerQueue.setSpecific(key: Self.queueSpecificKey, value: 1)
    }

    deinit {
        restoreIfNeeded(scheduleBluetoothRecheck: false, resumeMedia: false)
    }

    private func runOnDuckerQueueSync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: Self.queueSpecificKey) != nil {
            return body()
        }
        return duckerQueue.sync(execute: body)
    }

    // MARK: - Pure Testable Policies

    public static func externalActiveAudioBundleIDs(
        from activeBundleIDs: [String],
        ownBundleID: String = Bundle.main.bundleIdentifier ?? "io.github.typezero.macos"
    ) -> Set<String> {
        let ownLower = ownBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let fallbackLower = ownBundleFallbackID.lowercased()
        var out = Set<String>()
        for raw in activeBundleIDs {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            if (!ownLower.isEmpty && lower == ownLower) || lower == fallbackLower {
                continue
            }
            out.insert(trimmed)
        }
        return out
    }

    public static func isAllowlistedMediaPlayerBundleID(_ bundleID: String) -> Bool {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        for allowed in mediaKeyPlayerAllowlist {
            let allowedLower = allowed.lowercased()
            if lower == allowedLower || lower.hasPrefix(allowedLower + ".") {
                return true
            }
        }
        return false
    }

    public static func isMediaPausableBundleID(_ bundleID: String) -> Bool {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        for allowed in mediaPausableBundleIDAllowlist {
            let allowedLower = allowed.lowercased()
            if lower == allowedLower || lower.hasPrefix(allowedLower + ".") {
                return true
            }
        }
        return false
    }

    public static func pausableMediaBundleIDs(from externalActiveBundleIDs: Set<String>) -> Set<String> {
        Set(externalActiveBundleIDs.filter { isMediaPausableBundleID($0) })
    }

    public static func shouldSendInitialMediaRemotePause(
        externalActiveBundleIDs: Set<String>,
        ignoreMediaPause: Bool = false
    ) -> Bool {
        !ignoreMediaPause && !pausableMediaBundleIDs(from: externalActiveBundleIDs).isEmpty
    }

    public static func evaluatePostMediaRemotePause(
        initialTargets: Set<String>,
        currentlyRunningExternal: Set<String>
    ) -> MediaRemotePauseCheckAction {
        guard !initialTargets.isEmpty else { return .giveUpMuteOnly }
        let stillRunning = initialTargets.intersection(currentlyRunningExternal)
        if stillRunning.isEmpty {
            return .pausedByMediaRemote(pausedBundleIDs: initialTargets)
        }
        let allowlisted = stillRunning.filter { isAllowlistedMediaPlayerBundleID($0) }
        if !allowlisted.isEmpty {
            return .fallbackToMediaKey(allowlistedTargets: allowlisted)
        }
        return .giveUpMuteOnly
    }

    public static func evaluatePostMediaKeyPause(
        allowlistedTargets: Set<String>,
        currentlyRunningExternal: Set<String>
    ) -> (strategy: MediaPauseStrategy, pausedBundleIDs: Set<String>) {
        let stopped = allowlistedTargets.subtracting(currentlyRunningExternal)
        if !stopped.isEmpty {
            return (.mediaKey, stopped)
        }
        return (.none, [])
    }

    public static func shouldResumeMedia(
        strategy: MediaPauseStrategy,
        pausedBundleIDs: Set<String>,
        currentlyRunningExternal: Set<String>
    ) -> Bool {
        guard strategy != .none, !pausedBundleIDs.isEmpty else { return false }
        return pausedBundleIDs.isDisjoint(with: currentlyRunningExternal)
    }

    /// Pure helper: chooses either Master mute (`0`) or ALL settable stereo output channels (`[1, 2]`),
    /// preventing half-muted USB/Bluetooth/HDMI interfaces where channel 2 was previously skipped.
    public static func muteElementsToUpdate(hasMainSettable: Bool, settableChannels: [AudioObjectPropertyElement]) -> [AudioObjectPropertyElement] {
        if hasMainSettable {
            return [kAudioObjectPropertyElementMain]
        }
        return settableChannels
    }

    /// Pure helper: Bluetooth AVRCP / USB / external audio devices frequently accept `kAudioDevicePropertyMute = 1`
    /// in CoreAudio HAL metadata while their firmware continues playing full-volume A2DP audio unless volume scalar
    /// (`VirtualMainVolume` / `kAudioDevicePropertyVolumeScalar`) is ALSO ducked to `0.0`!
    public static func shouldAlsoDuckVolumeScalar(outputTransport: UInt32, didSetHardwareMute: Bool) -> Bool {
        return !didSetHardwareMute || outputTransport != kAudioDeviceTransportTypeBuiltIn
    }

    /// Pure helper: returns deduplicated output devices to unmute (both the originally muted device AND the
    /// current default output device in case Bluetooth HFP<->A2DP or output routing changed during dictation).
    public static func devicesToRestore(mutedDeviceID: AudioDeviceID, currentDefaultDeviceID: AudioDeviceID) -> [AudioDeviceID] {
        var result: [AudioDeviceID] = []
        if mutedDeviceID != kAudioObjectUnknown {
            result.append(mutedDeviceID)
        }
        if currentDefaultDeviceID != kAudioObjectUnknown && currentDefaultDeviceID != mutedDeviceID {
            result.append(currentDefaultDeviceID)
        }
        return result
    }

    // MARK: - Mute / Pause & Restore / Resume Lifecycle

    public func muteIfNeeded(ignoreMediaPause: Bool = false) {
        runOnDuckerQueueSync {
            guard !isSessionActive else { return }

            let deviceID = Self.defaultOutputDeviceID()
            let wasDeviceRunning = (deviceID != kAudioObjectUnknown) && Self.isOutputDeviceRunning(deviceID: deviceID)
            let snap = (deviceID != kAudioObjectUnknown)
                ? Self.silenceDevice(deviceID, isOutputRunning: wasDeviceRunning)
                : nil

            sessionGeneration &+= 1
            let gen = sessionGeneration
            isSessionActive = true
            primarySnapshot = snap
            secondarySnapshot = nil

            let externalActive = Self.activeExternalOutputBundleIDs()
            let inheritedStrategy = owedResumeStrategy
            let inheritedTargets = owedPausedBundleIDs
            owedResumeStrategy = .none
            owedPausedBundleIDs = []

            if inheritedStrategy != .none && !inheritedTargets.isEmpty {
                mediaPauseStrategy = inheritedStrategy
                pausedBundleIDs = inheritedTargets
                ContextInjector.appendInjectionTrace(
                    "ducker mute gen=\(gen) inherited=\(inheritedStrategy) targets=\(inheritedTargets.sorted().joined(separator: ","))"
                )
            } else {
                mediaPauseStrategy = .none
                pausedBundleIDs = []

                let pausableTargets = Self.pausableMediaBundleIDs(from: externalActive)
                let willPause = Self.shouldSendInitialMediaRemotePause(
                    externalActiveBundleIDs: externalActive,
                    ignoreMediaPause: ignoreMediaPause
                )
                ContextInjector.appendInjectionTrace(
                    "ducker mute gen=\(gen) extActive=\(externalActive.sorted().joined(separator: ",")) pausable=\(pausableTargets.sorted().joined(separator: ",")) ignore=\(ignoreMediaPause) willPause=\(willPause)"
                )
                if willPause {
                    duckerQueue.async { [weak self] in
                        self?.triggerMediaPauseWithVerification(initialTargets: pausableTargets, generation: gen)
                    }
                }
            }

            // Closed-clamshell / Mac mini Bluetooth fallback guard:
            // If no Built-In mic exists and Bluetooth switches from A2DP (`deviceID`) to a separate HFP output
            // `AudioDeviceID` ~150–250ms into dictation, silence that newly activated HFP output device too!
            if deviceID != kAudioObjectUnknown {
                duckerQueue.asyncAfter(deadline: .now() + .milliseconds(240)) { [weak self] in
                    guard let self else { return }
                    guard self.isSessionActive, self.sessionGeneration == gen, self.secondarySnapshot == nil else {
                        return
                    }
                    let curID = Self.defaultOutputDeviceID()
                    guard curID != kAudioObjectUnknown, curID != deviceID else { return }
                    let running = Self.isOutputDeviceRunning(deviceID: curID)
                    if let secondSnap = Self.silenceDevice(curID, isOutputRunning: running) {
                        self.secondarySnapshot = secondSnap
                    }
                }
            }
        }
    }

    private func triggerMediaPauseWithVerification(initialTargets: Set<String>, generation gen: UInt64) {
        guard isSessionActive, sessionGeneration == gen else { return }
        // Secondary guard: if MediaRemote explicitly reports NO active NowPlaying playback AND no native media player
        // is outputting audio (e.g. a browser tab played a brief notification ping), keep hardware mute only so we
        // NEVER send a global `kMRPlay` on stop that wakes Apple Music!
        let hasAllowlistedNativePlayer = initialTargets.contains { Self.isAllowlistedMediaPlayerBundleID($0) }
        if !hasAllowlistedNativePlayer,
           let nowPlayingActive = MediaRemoteBridge.queryNowPlayingIsPlaying(timeoutMs: 25),
           !nowPlayingActive {
            mediaPauseStrategy = .none
            pausedBundleIDs = []
            ContextInjector.appendInjectionTrace(
                "ducker pauseCheck gen=\(gen) strategy=none reason=nowPlayingInactive targets=\(initialTargets.sorted().joined(separator: ","))"
            )
            return
        }
        _ = MediaRemoteBridge.sendPause()

        // Wait 150ms for MediaRemote-compliant players to tear down or pause their CoreAudio output stream.
        duckerQueue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self, self.isSessionActive, self.sessionGeneration == gen else { return }

            let currentExternal = Self.activeExternalOutputBundleIDs()
            let action = Self.evaluatePostMediaRemotePause(
                initialTargets: initialTargets,
                currentlyRunningExternal: currentExternal
            )
            switch action {
            case .pausedByMediaRemote(let paused):
                self.mediaPauseStrategy = .mediaRemote
                self.pausedBundleIDs = paused
                ContextInjector.appendInjectionTrace(
                    "ducker pauseCheck gen=\(gen) strategy=mediaRemote paused=\(paused.sorted().joined(separator: ","))"
                )
            case .giveUpMuteOnly:
                self.mediaPauseStrategy = .none
                self.pausedBundleIDs = []
                ContextInjector.appendInjectionTrace(
                    "ducker pauseCheck gen=\(gen) strategy=none reason=nonAllowlistedStillRunning running=\(currentExternal.sorted().joined(separator: ","))"
                )
            case .fallbackToMediaKey(let allowlisted):
                ContextInjector.appendInjectionTrace(
                    "ducker pauseCheck gen=\(gen) action=fallbackMediaKey targets=\(allowlisted.sorted().joined(separator: ","))"
                )
                MediaRemoteBridge.postSystemPlayPauseMediaKey()
                self.verifyPostMediaKeyPause(allowlisted: allowlisted, generation: gen, allowPassiveRetry: true)
            }
        }
    }

    private func verifyPostMediaKeyPause(allowlisted: Set<String>, generation gen: UInt64, allowPassiveRetry: Bool) {
        duckerQueue.asyncAfter(deadline: .now() + .milliseconds(190)) { [weak self] in
            guard let self, self.isSessionActive, self.sessionGeneration == gen else { return }
            let curExternal = Self.activeExternalOutputBundleIDs()
            let outcome = Self.evaluatePostMediaKeyPause(
                allowlistedTargets: allowlisted,
                currentlyRunningExternal: curExternal
            )
            if outcome.strategy == .mediaKey {
                self.mediaPauseStrategy = .mediaKey
                self.pausedBundleIDs = outcome.pausedBundleIDs
                ContextInjector.appendInjectionTrace(
                    "ducker mediaKeyVerified gen=\(gen) strategy=mediaKey paused=\(outcome.pausedBundleIDs.sorted().joined(separator: ","))"
                )
            } else if allowPassiveRetry {
                // Player may still be draining its short ~200ms fade-out buffer after receiving hardware key;
                // perform ONE passive re-check without sending another toggle key!
                self.verifyPostMediaKeyPause(allowlisted: allowlisted, generation: gen, allowPassiveRetry: false)
            } else {
                self.mediaPauseStrategy = .none
                self.pausedBundleIDs = []
                ContextInjector.appendInjectionTrace(
                    "ducker mediaKeyVerified gen=\(gen) strategy=none running=\(curExternal.sorted().joined(separator: ","))"
                )
            }
        }
    }

    public func restoreIfNeeded(scheduleBluetoothRecheck: Bool = true, resumeMedia: Bool = true) {
        runOnDuckerQueueSync {
            guard isSessionActive else { return }

            let primary = primarySnapshot
            let secondary = secondarySnapshot
            let pauseStrategy = mediaPauseStrategy
            let targets = pausedBundleIDs
            let gen = sessionGeneration

            isSessionActive = false
            primarySnapshot = nil
            secondarySnapshot = nil
            mediaPauseStrategy = .none
            pausedBundleIDs = []

            if resumeMedia && pauseStrategy != .none && !targets.isEmpty && scheduleBluetoothRecheck {
                owedResumeStrategy = pauseStrategy
                owedPausedBundleIDs = targets
            } else {
                owedResumeStrategy = .none
                owedPausedBundleIDs = []
            }

            Self.applyRestore(primary: primary, secondary: secondary)

            // Resume paused music/video slightly after volume is restored (+70ms) ONLY if paused targets are still silent.
            if resumeMedia && pauseStrategy != .none && !targets.isEmpty && scheduleBluetoothRecheck {
                duckerQueue.asyncAfter(deadline: .now() + .milliseconds(70)) { [weak self] in
                    guard let self else { return }
                    let stillSameSession = (!self.isSessionActive && self.sessionGeneration == gen)
                    if stillSameSession {
                        self.owedResumeStrategy = .none
                        self.owedPausedBundleIDs = []
                    }
                    guard stillSameSession else { return }

                    let currentlyRunning = Self.activeExternalOutputBundleIDs()
                    let targetAppStillRunning = Self.hasAnyRunningTargetApp(for: targets)
                    let canResume = targetAppStillRunning && Self.shouldResumeMedia(
                        strategy: pauseStrategy,
                        pausedBundleIDs: targets,
                        currentlyRunningExternal: currentlyRunning
                    )
                    ContextInjector.appendInjectionTrace(
                        "ducker restoreResume gen=\(gen) strategy=\(pauseStrategy) targets=\(targets.sorted().joined(separator: ",")) curExt=\(currentlyRunning.sorted().joined(separator: ",")) appAlive=\(targetAppStillRunning) canResume=\(canResume)"
                    )
                    guard canResume else { return }

                    switch pauseStrategy {
                    case .mediaRemote:
                        _ = MediaRemoteBridge.sendPlay()
                    case .mediaKey:
                        MediaRemoteBridge.postSystemPlayPauseMediaKey()
                    case .none:
                        break
                    }
                }
            } else {
                ContextInjector.appendInjectionTrace(
                    "ducker restore gen=\(gen) resumeMedia=\(resumeMedia) strategy=\(pauseStrategy)"
                )
            }

            // When Bluetooth headphones switch back ~300–1100ms after teardown, CoreAudio can transiently drop
            // an early unmute/volume restore. Re-verify at +450ms and +1200ms ONLY if no new session started.
            if scheduleBluetoothRecheck && (primary != nil || secondary != nil) {
                for delayMs in [450, 1200] {
                    duckerQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                        guard let self else { return }
                        guard !self.isSessionActive, self.sessionGeneration == gen else { return }
                        Self.applyRestoreIfStillSilenced(primary: primary, secondary: secondary)
                    }
                }
            }
        }
    }

    // MARK: - CoreAudio Per-Process Output Detection (macOS 14.2+)

    private static func hasAnyRunningTargetApp(for targetBundleIDs: Set<String>) -> Bool {
        guard !targetBundleIDs.isEmpty else { return false }
        let runningIDs: [String] = NSWorkspace.shared.runningApplications.compactMap {
            $0.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        for rawTarget in targetBundleIDs {
            let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !target.isEmpty else { continue }
            for running in runningIDs {
                if running == target || target.hasPrefix(running + ".") || running.hasPrefix(target + ".") {
                    return true
                }
            }
        }
        return false
    }

    public static func activeExternalOutputBundleIDs() -> Set<String> {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let rawIDs = queryRunningOutputProcessBundleIDs(excludingPID: ownPID)
        return externalActiveAudioBundleIDs(from: rawIDs)
    }

    private static func queryRunningOutputProcessBundleIDs(excludingPID ownPID: pid_t) -> [String] {
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddr,
            0,
            nil,
            &size
        ) == noErr,
        size >= UInt32(MemoryLayout<AudioObjectID>.size) else {
            return []
        }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var processObjectIDs = [AudioObjectID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddr,
            0,
            nil,
            &size,
            &processObjectIDs
        ) == noErr else {
            return []
        }

        var result: [String] = []
        for objID in processObjectIDs where objID != kAudioObjectUnknown {
            guard isProcessRunningOutput(objectID: objID) else { continue }
            let pid = readProcessPID(objectID: objID)
            if pid > 0 && pid == ownPID {
                continue
            }
            let bundleID = readProcessBundleID(objectID: objID).trimmingCharacters(in: .whitespacesAndNewlines)
            if !bundleID.isEmpty {
                result.append(bundleID)
            } else if pid > 0 {
                result.append("pid:\(pid)")
            }
        }
        return result
    }

    private static func isProcessRunningOutput(objectID: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &running) == noErr else {
            return false
        }
        return running != 0
    }

    private static func readProcessPID(objectID: AudioObjectID) -> pid_t {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &pid) == noErr else {
            return 0
        }
        return pid
    }

    private static func readProcessBundleID(objectID: AudioObjectID) -> String {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyBundleID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rawPtr: UnsafeRawPointer? = nil
        var size = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
        let status = withUnsafeMutablePointer(to: &rawPtr) { ptr in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let validPtr = rawPtr else { return "" }
        return Unmanaged<CFString>.fromOpaque(validPtr).takeRetainedValue() as String
    }

    // MARK: - CoreAudio Mute & Volume Scalar Helpers

    private static func silenceDevice(_ deviceID: AudioDeviceID, isOutputRunning: Bool) -> MutedDeviceSnapshot? {
        let origVirtualVol = getVirtualMainVolume(deviceID: deviceID)
        let origChannelVols = getSettableChannelVolumes(deviceID: deviceID)
        let maxVol = max(origVirtualVol ?? 0.0, origChannelVols.values.max() ?? 0.0)

        if let currentMute = getMuteState(deviceID: deviceID), currentMute != 0 {
            // Already muted by user — unless Bluetooth AVRCP left stale mute=1 while audio is actively playing with non-zero volume!
            if !isOutputRunning || maxVol <= 0.001 {
                return nil
            }
        }

        if getMuteState(deviceID: deviceID) == nil && maxVol <= 0.001 {
            // Already at 0 volume by user — do nothing and never raise volume later!
            return nil
        }

        let didMute = setMuteState(deviceID: deviceID, muted: true)
        let transport = outputTransportType(deviceID: deviceID)

        var savedVirtual: Float32? = nil
        var savedChannels: [AudioObjectPropertyElement: Float32] = [:]

        if shouldAlsoDuckVolumeScalar(outputTransport: transport, didSetHardwareMute: didMute) {
            if let v = origVirtualVol, v > 0.001, setVirtualMainVolume(deviceID: deviceID, volume: 0.0) {
                savedVirtual = v
            }
            for (elem, vol) in origChannelVols where vol > 0.001 {
                if setChannelVolumeScalar(deviceID: deviceID, element: elem, volume: 0.0) {
                    savedChannels[elem] = vol
                }
            }
        }

        guard didMute || savedVirtual != nil || !savedChannels.isEmpty else {
            return nil
        }
        return MutedDeviceSnapshot(
            deviceID: deviceID,
            didSetHardwareMute: didMute,
            savedVirtualMainVolume: savedVirtual,
            savedChannelVolumes: savedChannels
        )
    }

    private static func restoreSingleSnapshot(_ snap: MutedDeviceSnapshot, on targetID: AudioDeviceID) {
        for (elem, vol) in snap.savedChannelVolumes {
            _ = setChannelVolumeScalar(deviceID: targetID, element: elem, volume: vol)
        }
        if let v = snap.savedVirtualMainVolume {
            _ = setVirtualMainVolume(deviceID: targetID, volume: v)
        }
        if snap.didSetHardwareMute {
            _ = setMuteState(deviceID: targetID, muted: false)
        }
    }

    private static func applyRestore(primary: MutedDeviceSnapshot?, secondary: MutedDeviceSnapshot?) {
        let currentDefault = defaultOutputDeviceID()
        if let p = primary {
            for target in devicesToRestore(mutedDeviceID: p.deviceID, currentDefaultDeviceID: currentDefault) {
                restoreSingleSnapshot(p, on: target)
            }
        }
        if let s = secondary, s.deviceID != primary?.deviceID {
            restoreSingleSnapshot(s, on: s.deviceID)
        }
    }

    private static func applyRestoreIfStillSilenced(primary: MutedDeviceSnapshot?, secondary: MutedDeviceSnapshot?) {
        let currentDefault = defaultOutputDeviceID()
        let snapshots = [primary, secondary].compactMap { $0 }
        for snap in snapshots {
            for target in devicesToRestore(mutedDeviceID: snap.deviceID, currentDefaultDeviceID: currentDefault) {
                for (elem, savedVol) in snap.savedChannelVolumes {
                    if let cur = getChannelVolumeScalar(deviceID: target, element: elem), cur < 0.005 {
                        _ = setChannelVolumeScalar(deviceID: target, element: elem, volume: savedVol)
                    }
                }
                if let savedVol = snap.savedVirtualMainVolume,
                   let cur = getVirtualMainVolume(deviceID: target), cur < 0.005 {
                    _ = setVirtualMainVolume(deviceID: target, volume: savedVol)
                }
                if snap.didSetHardwareMute, let curMute = getMuteState(deviceID: target), curMute != 0 {
                    _ = setMuteState(deviceID: target, muted: false)
                }
            }
        }
    }

    private static func defaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    private static func isOutputDeviceRunning(deviceID: AudioDeviceID) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &running) == noErr else {
            return false
        }
        return running != 0
    }

    private static func outputTransportType(deviceID: AudioDeviceID) -> UInt32 {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &transport) == noErr else {
            return 0
        }
        return transport
    }

    private static func mutePropertyAddress(element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
    }

    private static func volumeScalarAddress(element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
    }

    private static func isMuteSettable(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var addr = mutePropertyAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr && settable.boolValue
    }

    private static func getMuteState(deviceID: AudioDeviceID) -> UInt32? {
        var mainAddr = mutePropertyAddress(element: kAudioObjectPropertyElementMain)
        if AudioObjectHasProperty(deviceID, &mainAddr) {
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &mainAddr, 0, nil, &size, &muted) == noErr {
                return muted
            }
        }
        var foundChannel = false
        var anyUnmuted = false
        for elem: AudioObjectPropertyElement in [1, 2] {
            var addr = mutePropertyAddress(element: elem)
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var muted: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &muted) == noErr {
                foundChannel = true
                if muted == 0 { anyUnmuted = true }
            }
        }
        guard foundChannel else { return nil }
        return anyUnmuted ? 0 : 1
    }

    private static func setMuteState(deviceID: AudioDeviceID, muted: Bool) -> Bool {
        let hasMain = isMuteSettable(deviceID: deviceID, element: kAudioObjectPropertyElementMain)
        let channels = hasMain ? [] : ([1, 2] as [AudioObjectPropertyElement]).filter {
            isMuteSettable(deviceID: deviceID, element: $0)
        }
        let elements = muteElementsToUpdate(hasMainSettable: hasMain, settableChannels: channels)
        guard !elements.isEmpty else { return false }

        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var anySucceeded = false
        for elem in elements {
            var addr = mutePropertyAddress(element: elem)
            if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &value) == noErr {
                anySucceeded = true
            }
        }
        return anySucceeded
    }

    private static func getChannelVolumeScalar(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Float32? {
        var addr = volumeScalarAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var vol: Float32 = 0.0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &vol) == noErr ? vol : nil
    }

    private static func getSettableChannelVolumes(deviceID: AudioDeviceID) -> [AudioObjectPropertyElement: Float32] {
        var result: [AudioObjectPropertyElement: Float32] = [:]
        for elem: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = volumeScalarAddress(element: elem)
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue else { continue }
            if let v = getChannelVolumeScalar(deviceID: deviceID, element: elem) {
                result[elem] = v
                if elem == kAudioObjectPropertyElementMain {
                    break
                }
            }
        }
        return result
    }

    private static func setChannelVolumeScalar(deviceID: AudioDeviceID, element: AudioObjectPropertyElement, volume: Float32) -> Bool {
        var addr = volumeScalarAddress(element: element)
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue else { return false }
        var v = max(0.0, min(1.0, volume))
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &v) == noErr
    }

    private static func getVirtualMainVolume(deviceID: AudioDeviceID) -> Float32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var volume: Float32 = 0.0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &volume) == noErr ? volume : nil
    }

    private static func setVirtualMainVolume(deviceID: AudioDeviceID, volume: Float32) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue else { return false }
        var v = max(0.0, min(1.0, volume))
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &v) == noErr
    }
}
