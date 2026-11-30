import Foundation
import AppKit
import CoreAudio
import AudioToolbox

/// Thread-safe macOS dictation media pauser + CoreAudio output muter.
/// - When dictation starts:
///   1) Immediately silences the default output device in <1ms (preventing tail bleed into the opening syllable),
///      including Bluetooth AVRCP volume-scalar ducking for AirPods/Sony/Bose;
///   2) If active music/video playback is detected (via CoreAudio `DeviceIsRunningSomewhere` or MediaRemote),
///      pauses playback cleanly (`MRMediaRemoteSendCommand(kMRPause)` with verified hardware Play/Pause key fallback)
///      so tracks/podcasts/videos truly pause instead of drifting forward silently!
/// - When dictation ends:
///   Restores output volume/mute state first (with Bluetooth A2DP re-checks at +450ms/+1200ms), then resumes
///   playback automatically ONLY if TypeZero paused it (never starts music when the Mac was originally silent).
public final class SystemAudioDucker: @unchecked Sendable {
    public enum MediaPauseStrategy: Equatable, Sendable {
        case none
        case pendingMediaRemote
        case mediaRemote
        case mediaKey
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
        private typealias GetIsPlayingFn = @convention(c) (DispatchQueue, @escaping @convention(block) (Bool) -> Void) -> Void

        private static let handle: UnsafeMutableRawPointer? = dlopen(
            "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
            RTLD_LAZY
        )

        private static let sendCommandSym: SendCommandFn? = {
            guard let h = handle, let sym = dlsym(h, "MRMediaRemoteSendCommand") else { return nil }
            return unsafeBitCast(sym, to: SendCommandFn.self)
        }()

        private static let getIsPlayingSym: GetIsPlayingFn? = {
            guard let h = handle, let sym = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") else { return nil }
            return unsafeBitCast(sym, to: GetIsPlayingFn.self)
        }()

        @discardableResult
        static func sendPause() -> Bool {
            sendCommandSym?(kMRPause, nil) ?? false
        }

        @discardableResult
        static func sendPlay() -> Bool {
            sendCommandSym?(kMRPlay, nil) ?? false
        }

        private final class OnceFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func claim() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                guard !done else { return false }
                done = true
                return true
            }
        }

        static func queryNowPlayingIsPlaying(timeoutMs: Int = 35, completion: @escaping @Sendable (Bool?) -> Void) {
            guard let fn = getIsPlayingSym else {
                completion(nil)
                return
            }
            let once = OnceFlag()
            let finish: @Sendable (Bool?) -> Void = { value in
                guard once.claim() else { return }
                completion(value)
            }
            let q = DispatchQueue.global(qos: .userInteractive)
            fn(q) { playing in
                finish(playing)
            }
            q.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) {
                finish(nil)
            }
        }

        /// Posts a synthetic macOS hardware Play/Pause media key (NX_KEYTYPE_PLAY = 16) on main thread.
        /// Used ONLY as a verified fallback when `MRMediaRemoteSendCommand(kMRPause)` does not stop an active stream.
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

    private let lock = NSLock()
    private var isSessionActive: Bool = false
    private var primarySnapshot: MutedDeviceSnapshot?
    private var secondarySnapshot: MutedDeviceSnapshot?
    private var mediaPauseStrategy: MediaPauseStrategy = .none
    private var sessionGeneration: UInt64 = 0

    public init() {}

    deinit {
        restoreIfNeeded(scheduleBluetoothRecheck: false, resumeMedia: false)
    }

    /// Pure helper: decides whether dictation should attempt to pause active system media.
    /// Combines CoreAudio hardware stream activity (immune to macOS 15.4+ MediaRemote entitlements)
    /// with MediaRemote now-playing state while never triggering on silence or TypeZero's own pet clicks.
    public static func shouldAttemptMediaPause(
        isOutputRunning: Bool,
        mediaRemoteIsPlaying: Bool?,
        ignoreOwnAudio: Bool
    ) -> Bool {
        if mediaRemoteIsPlaying == true {
            return true
        }
        return isOutputRunning && !ignoreOwnAudio
    }

    /// Pure helper: decides whether to resume playback when dictation finishes.
    /// - `.none`: never starts music if we didn't pause it.
    /// - `.pendingMediaRemote` / `.mediaRemote`: idempotent `kMRPlay` is safe even if playback already resumed.
    /// - `.mediaKey`: toggle key fires ONLY if output is still silent (prevents toggling back to paused if user resumed manually).
    public static func shouldResumeMedia(
        strategy: MediaPauseStrategy,
        isOutputCurrentlyRunning: Bool
    ) -> Bool {
        switch strategy {
        case .none:
            return false
        case .pendingMediaRemote, .mediaRemote:
            return true
        case .mediaKey:
            return !isOutputCurrentlyRunning
        }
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

    public func muteIfNeeded(ignoreMediaPause: Bool = false) {
        lock.lock()
        guard !isSessionActive else {
            lock.unlock()
            return
        }

        let deviceID = Self.defaultOutputDeviceID()
        let wasOutputRunning = (deviceID != kAudioObjectUnknown) && Self.isOutputDeviceRunning(deviceID: deviceID)
        let snap = (deviceID != kAudioObjectUnknown)
            ? Self.silenceDevice(deviceID, isOutputRunning: wasOutputRunning)
            : nil

        let shouldPauseImmediately = Self.shouldAttemptMediaPause(
            isOutputRunning: wasOutputRunning,
            mediaRemoteIsPlaying: nil,
            ignoreOwnAudio: ignoreMediaPause
        )

        sessionGeneration &+= 1
        let gen = sessionGeneration
        isSessionActive = true
        primarySnapshot = snap
        secondarySnapshot = nil
        mediaPauseStrategy = shouldPauseImmediately ? .pendingMediaRemote : .none
        lock.unlock()

        // 1. Truly pause active music / video (Apple Music, Spotify, NetEase, QQ Music, Chrome/Safari YouTube/Bilibili)
        if shouldPauseImmediately {
            triggerMediaPauseWithVerification(deviceID: deviceID, generation: gen)
        } else if !ignoreMediaPause {
            // Even during a brief track-boundary silence gap (CoreAudio temporarily idle), ask MediaRemote if a player is active
            MediaRemoteBridge.queryNowPlayingIsPlaying(timeoutMs: 35) { [weak self] isPlaying in
                guard let self, isPlaying == true else { return }
                self.lock.lock()
                guard self.isSessionActive, self.sessionGeneration == gen, self.mediaPauseStrategy == .none else {
                    self.lock.unlock()
                    return
                }
                self.mediaPauseStrategy = .pendingMediaRemote
                self.lock.unlock()
                self.triggerMediaPauseWithVerification(deviceID: deviceID, generation: gen)
            }
        }

        // 2. Closed-clamshell / Mac mini Bluetooth fallback guard:
        // If no Built-In mic exists and Bluetooth switches from A2DP (`deviceID`) to a separate HFP output
        // `AudioDeviceID` ~150–250ms into dictation, silence that newly activated HFP output device too!
        if deviceID != kAudioObjectUnknown {
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(240)) { [weak self] in
                guard let self else { return }
                let curID = Self.defaultOutputDeviceID()
                guard curID != kAudioObjectUnknown, curID != deviceID else { return }
                self.lock.lock()
                guard self.isSessionActive, self.sessionGeneration == gen, self.secondarySnapshot == nil else {
                    self.lock.unlock()
                    return
                }
                let running = Self.isOutputDeviceRunning(deviceID: curID)
                if let secondSnap = Self.silenceDevice(curID, isOutputRunning: running) {
                    self.secondarySnapshot = secondSnap
                }
                self.lock.unlock()
            }
        }
    }

    private func triggerMediaPauseWithVerification(deviceID: AudioDeviceID, generation gen: UInt64) {
        let q = DispatchQueue.global(qos: .userInteractive)
        q.async { [weak self] in
            guard let self else { return }
            _ = MediaRemoteBridge.sendPause()

            // Wait ~150ms for MediaRemote-compliant players to pause their CoreAudio output stream.
            q.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                guard self.isSessionActive, self.sessionGeneration == gen else {
                    self.lock.unlock()
                    return
                }
                self.lock.unlock()

                let stillRunning = (deviceID != kAudioObjectUnknown) && Self.isOutputDeviceRunning(deviceID: deviceID)
                if !stillRunning {
                    self.lock.lock()
                    if self.isSessionActive && self.sessionGeneration == gen {
                        self.mediaPauseStrategy = .mediaRemote
                    }
                    self.lock.unlock()
                    return
                }

                // MediaRemote did not stop the active player (e.g., restricted entitlement or legacy player):
                // fall back ONCE to synthetic hardware Play/Pause key and verify it actually stopped playback!
                MediaRemoteBridge.postSystemPlayPauseMediaKey()
                q.asyncAfter(deadline: .now() + .milliseconds(190)) { [weak self] in
                    guard let self else { return }
                    let stoppedNow = (deviceID != kAudioObjectUnknown) && !Self.isOutputDeviceRunning(deviceID: deviceID)
                    self.lock.lock()
                    if self.isSessionActive && self.sessionGeneration == gen {
                        // Only mark `.mediaKey` if the key actually paused audio; otherwise `.none` (keep CoreAudio mute only, never blind-toggle on restore!)
                        self.mediaPauseStrategy = stoppedNow ? .mediaKey : .none
                    }
                    self.lock.unlock()
                }
            }
        }
    }

    public func restoreIfNeeded(scheduleBluetoothRecheck: Bool = true, resumeMedia: Bool = true) {
        lock.lock()
        guard isSessionActive else {
            lock.unlock()
            return
        }
        let primary = primarySnapshot
        let secondary = secondarySnapshot
        let pauseStrategy = mediaPauseStrategy
        let gen = sessionGeneration
        isSessionActive = false
        primarySnapshot = nil
        secondarySnapshot = nil
        mediaPauseStrategy = .none
        lock.unlock()

        Self.applyRestore(primary: primary, secondary: secondary)

        // Resume paused music/video slightly after volume is restored (~70ms) so the first beat never clips!
        if resumeMedia && pauseStrategy != .none {
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(70)) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillSameSession = (!self.isSessionActive && self.sessionGeneration == gen)
                self.lock.unlock()
                guard stillSameSession else { return }

                let curOut = Self.defaultOutputDeviceID()
                let currentlyRunning = (curOut != kAudioObjectUnknown) && Self.isOutputDeviceRunning(deviceID: curOut)
                guard Self.shouldResumeMedia(strategy: pauseStrategy, isOutputCurrentlyRunning: currentlyRunning) else {
                    return
                }
                switch pauseStrategy {
                case .pendingMediaRemote, .mediaRemote:
                    _ = MediaRemoteBridge.sendPlay()
                case .mediaKey:
                    MediaRemoteBridge.postSystemPlayPauseMediaKey()
                case .none:
                    break
                }
            }
        }

        // When Bluetooth headphones switch back ~300–1100ms after teardown, CoreAudio can transiently drop
        // an early unmute/volume restore. Re-verify at +450ms and +1200ms ONLY if no new session started.
        if scheduleBluetoothRecheck && (primary != nil || secondary != nil) {
            for delayMs in [450, 1200] {
                DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    let stillSameSession = (!self.isSessionActive && self.sessionGeneration == gen)
                    self.lock.unlock()
                    guard stillSameSession else { return }
                    Self.applyRestoreIfStillSilenced(primary: primary, secondary: secondary)
                }
            }
        }
    }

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

    // MARK: - CoreAudio Property Helpers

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
