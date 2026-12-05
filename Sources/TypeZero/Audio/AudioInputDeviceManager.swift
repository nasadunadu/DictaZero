import Foundation
import CoreAudio
import Combine

/// Classification of macOS CoreAudio input hardware for clear grouped selection UI.
public enum AudioInputDeviceCategory: String, CaseIterable, Sendable {
    case builtIn
    case recordingMic
    case headset
    case other

    public var sectionTitle: String {
        switch self {
        case .builtIn: return L10n.t("mic.cat.builtIn")
        case .recordingMic: return L10n.t("mic.cat.recordingMic")
        case .headset: return L10n.t("mic.cat.headset")
        case .other: return L10n.t("mic.cat.other")
        }
    }

    public var sfSymbol: String {
        switch self {
        case .builtIn: return "laptopcomputer"
        case .recordingMic: return "music.mic"
        case .headset: return "headphones"
        case .other: return "video"
        }
    }

    public var sortRank: Int {
        switch self {
        case .builtIn: return 0
        case .recordingMic: return 1
        case .headset: return 2
        case .other: return 3
        }
    }
}

/// Snapshot of a live macOS CoreAudio input device.
public struct AudioInputDevice: Identifiable, Equatable, Sendable {
    public let deviceID: AudioDeviceID
    public let uid: String
    public let name: String
    public let transportType: UInt32
    public let sampleRate: Double
    public let channelCount: Int
    public let category: AudioInputDeviceCategory
    public let isSystemDefault: Bool

    public var id: String { uid }

    public var isBluetooth: Bool {
        transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE
    }

    public var isBuiltIn: Bool {
        transportType == kAudioDeviceTransportTypeBuiltIn
    }

    public var sampleRateLabel: String {
        guard sampleRate > 0 else { return "" }
        let khz = sampleRate / 1000.0
        if abs(khz.rounded() - khz) < 0.05 {
            return "\(Int(khz.rounded()))kHz"
        }
        return String(format: "%.1fkHz", khz)
    }

    public init(
        deviceID: AudioDeviceID,
        uid: String,
        name: String,
        transportType: UInt32,
        sampleRate: Double,
        channelCount: Int,
        category: AudioInputDeviceCategory,
        isSystemDefault: Bool
    ) {
        self.deviceID = deviceID
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.category = category
        self.isSystemDefault = isSystemDefault
    }
}

/// Reason why the audio capture router selected a specific input device.
public enum MicRouteReason: Equatable, Sendable {
    case builtInDirect
    case bluetoothA2DPBypass
    case explicitUserSelection
    case systemDefault
}

/// Pure routing resolution result shared by UI status copy, mic test, and live AUHAL capture.
public struct MicRouteResolution: Equatable, Sendable {
    public let directDeviceID: AudioDeviceID?
    public let effectiveDevice: AudioInputDevice?
    public let reason: MicRouteReason
    public let isPreferredDisconnected: Bool
    public let allowsZeroImpactStandby: Bool

    public init(
        directDeviceID: AudioDeviceID?,
        effectiveDevice: AudioInputDevice?,
        reason: MicRouteReason,
        isPreferredDisconnected: Bool,
        allowsZeroImpactStandby: Bool
    ) {
        self.directDeviceID = directDeviceID
        self.effectiveDevice = effectiveDevice
        self.reason = reason
        self.isPreferredDisconnected = isPreferredDisconnected
        self.allowsZeroImpactStandby = allowsZeroImpactStandby
    }
}

/// Manages CoreAudio input device enumeration, hot-plug listeners, pure route resolution, and on-demand mic metering.
@MainActor
public final class AudioInputDeviceManager: ObservableObject {
    @Published public private(set) var devices: [AudioInputDevice] = []
    @Published public private(set) var isTestingMic: Bool = false
    @Published public private(set) var testLevel: Float = 0.0

    private var devicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private let listenerQueue = DispatchQueue(label: "io.github.typezero.audiodevices.listener", qos: .utility)
    private var pendingRefreshWorkItem: DispatchWorkItem?

    private let testAudioQueue = DispatchQueue(label: "io.github.typezero.audiodevices.mictest", qos: .userInitiated)
    private var activeTestCapture: DirectAUHALMicCapture?
    private var testAutoStopWorkItem: DispatchWorkItem?
    private var lastMeterEmitTime: TimeInterval = 0

    public init() {
        refreshDevices()
        installCoreAudioListeners()
    }

    deinit {
        removeCoreAudioListeners()
        pendingRefreshWorkItem?.cancel()
        testAutoStopWorkItem?.cancel()
        if let capture = activeTestCapture {
            testAudioQueue.async {
                capture.stopAndDispose()
            }
        }
    }

    // MARK: - Strict Visibility Policy (Hide Picker When Single Device)

    /// Strict rule: only reveal the multi-device selector when 2+ live input devices exist,
    /// OR when a previously selected external device is disconnected so the user can switch back to "自动".
    nonisolated public static func shouldShowMicDevicePicker(
        availableCount: Int,
        hasDisconnectedPreferredDevice: Bool
    ) -> Bool {
        availableCount >= 2 || hasDisconnectedPreferredDevice
    }

    // MARK: - Deterministic Device Classification & Routing

    nonisolated public static func classifyCategory(transportType: UInt32, name: String) -> AudioInputDeviceCategory {
        if transportType == kAudioDeviceTransportTypeBuiltIn {
            return .builtIn
        }
        if transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE {
            return .headset
        }
        let lower = name.lowercased()
        let headsetTokens = [
            "airpods", "headset", "headphone", "earpods", "earbud", "buds",
            "beats", "jabra", "plantronics", "耳机", "耳麦", "听筒"
        ]
        if headsetTokens.contains(where: { lower.contains($0) }) {
            return .headset
        }
        let otherTokens = [
            "camera", "webcam", "brio", "c920", "c922", "faceTime", "iphone", "ipad",
            "continuity", "virtual", "blackhole", "loopback", "soundflower", "obs",
            "zoomaudio", "teams", "krisp", "摄像头", "相机", "连续互通"
        ]
        if otherTokens.contains(where: { lower.contains($0.lowercased()) })
            || transportType == kAudioDeviceTransportTypeVirtual
            || transportType == kAudioDeviceTransportTypeAggregate
            || transportType == kAudioDeviceTransportTypeAirPlay {
            return .other
        }
        if transportType == kAudioDeviceTransportTypeUSB
            || transportType == kAudioDeviceTransportTypeThunderbolt
            || transportType == kAudioDeviceTransportTypeFireWire
            || transportType == kAudioDeviceTransportTypePCI
            || transportType == kAudioDeviceTransportTypeDisplayPort
            || transportType == kAudioDeviceTransportTypeHDMI {
            return .recordingMic
        }
        return .other
    }

    nonisolated public static func resolveEffectiveInputDevice(
        preferredUID: String,
        devices: [AudioInputDevice],
        defaultDeviceID: AudioDeviceID?,
        isClamshellClosed: Bool
    ) -> MicRouteResolution {
        let cleanUID = preferredUID.trimmingCharacters(in: .whitespacesAndNewlines)

        func resolveAutoRoute(disconnectedPreferred: Bool) -> MicRouteResolution {
            let defaultDev = devices.first(where: { $0.deviceID == defaultDeviceID })
                ?? devices.first(where: { $0.isSystemDefault })
                ?? devices.first
            let builtInDev = devices.first(where: { $0.transportType == kAudioDeviceTransportTypeBuiltIn })

            if !isClamshellClosed, let builtIn = builtInDev {
                if defaultDev?.isBluetooth == true {
                    return MicRouteResolution(
                        directDeviceID: builtIn.deviceID,
                        effectiveDevice: builtIn,
                        reason: .bluetoothA2DPBypass,
                        isPreferredDisconnected: disconnectedPreferred,
                        allowsZeroImpactStandby: true
                    )
                }
                if defaultDev?.transportType == kAudioDeviceTransportTypeBuiltIn {
                    return MicRouteResolution(
                        directDeviceID: builtIn.deviceID,
                        effectiveDevice: builtIn,
                        reason: .builtInDirect,
                        isPreferredDisconnected: disconnectedPreferred,
                        allowsZeroImpactStandby: true
                    )
                }
            }

            let canKeepWarm = (defaultDev?.transportType == kAudioDeviceTransportTypeBuiltIn) && !isClamshellClosed
            return MicRouteResolution(
                directDeviceID: nil,
                effectiveDevice: defaultDev,
                reason: .systemDefault,
                isPreferredDisconnected: disconnectedPreferred,
                allowsZeroImpactStandby: canKeepWarm
            )
        }

        if cleanUID.isEmpty || cleanUID == "auto" {
            return resolveAutoRoute(disconnectedPreferred: false)
        }

        if let matched = devices.first(where: { $0.uid == cleanUID }) {
            let allowStandby = (matched.transportType == kAudioDeviceTransportTypeBuiltIn) && !isClamshellClosed
            return MicRouteResolution(
                directDeviceID: matched.deviceID,
                effectiveDevice: matched,
                reason: .explicitUserSelection,
                isPreferredDisconnected: false,
                allowsZeroImpactStandby: allowStandby
            )
        }

        // User's saved external device was unplugged — retain preference UID and gracefully fall back!
        return resolveAutoRoute(disconnectedPreferred: true)
    }

    // MARK: - CoreAudio Enumeration

    nonisolated public static func currentDefaultInputDeviceID() -> AudioDeviceID? {
        var devID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID) == noErr,
              devID != kAudioObjectUnknown else {
            return nil
        }
        return devID
    }

    nonisolated public static func enumerateLiveInputDevices() -> [AudioInputDevice] {
        var propSize: UInt32 = 0
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, 0, nil, &propSize) == noErr,
              propSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else {
            return []
        }

        let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, 0, nil, &propSize, &deviceIDs) == noErr else {
            return []
        }

        let defaultID = currentDefaultInputDeviceID()
        var results: [AudioInputDevice] = []
        results.reserveCapacity(deviceIDs.count)

        for devID in deviceIDs where devID != kAudioObjectUnknown {
            // Skip disconnected/dead devices
            var alive: UInt32 = 1
            var aliveSize = UInt32(MemoryLayout<UInt32>.size)
            var aliveAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectGetPropertyData(devID, &aliveAddr, 0, nil, &aliveSize, &alive) == noErr, alive == 0 {
                continue
            }

            // Ensure device has at least one input channel
            let channels = inputChannelCount(for: devID)
            guard channels > 0 else { continue }

            guard let uid = stringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceUID),
                  !uid.isEmpty else {
                continue
            }
            let name = stringProperty(deviceID: devID, selector: kAudioObjectPropertyName) ?? "未命名麦克风"
            let transport = transportType(for: devID)
            let rate = nominalSampleRate(for: devID)
            let category = classifyCategory(transportType: transport, name: name)

            results.append(
                AudioInputDevice(
                    deviceID: devID,
                    uid: uid,
                    name: name,
                    transportType: transport,
                    sampleRate: rate,
                    channelCount: channels,
                    category: category,
                    isSystemDefault: (devID == defaultID)
                )
            )
        }

        return results.sorted { lhs, rhs in
            if lhs.category.sortRank != rhs.category.sortRank {
                return lhs.category.sortRank < rhs.category.sortRank
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    public func refreshDevices() {
        devices = Self.enumerateLiveInputDevices()
    }

    // MARK: - On-Demand Mic Level Tester (Auto-stops after 6s so mic dot & A2DP never stay hijacked)

    public func toggleMicTest(preferredUID: String, isDictationActive: Bool) {
        if isTestingMic {
            stopMicTest()
        } else {
            startMicTest(preferredUID: preferredUID, isDictationActive: isDictationActive)
        }
    }

    public func startMicTest(preferredUID: String, isDictationActive: Bool) {
        guard !isDictationActive, StreamingASREngine.isMicrophoneAuthorized else { return }
        stopMicTest()
        refreshDevices()

        let route = Self.resolveEffectiveInputDevice(
            preferredUID: preferredUID,
            devices: devices,
            defaultDeviceID: Self.currentDefaultInputDeviceID(),
            isClamshellClosed: StreamingASREngine.isMacBookClamshellClosed()
        )
        guard let targetDeviceID = route.directDeviceID
            ?? route.effectiveDevice?.deviceID
            ?? Self.currentDefaultInputDeviceID() else {
            return
        }

        isTestingMic = true
        testLevel = 0.04
        lastMeterEmitTime = 0

        let meterQueue = testAudioQueue
        meterQueue.async { [weak self] in
            guard let self else { return }
            do {
                let capture = try DirectAUHALMicCapture(deviceID: targetDeviceID) { [weak self] ptr, count in
                    guard let self, count > 0 else { return }
                    var sumSq: Float = 0
                    for i in 0..<count {
                        let s = ptr[i]
                        sumSq += s * s
                    }
                    let rms = sqrt(sumSq / Float(count))
                    let db = 20.0 * log10(max(rms, 1e-6))
                    let normalized = max(0.03, min(1.0, (db + 52.0) / 42.0))
                    let now = CFAbsoluteTimeGetCurrent()
                    Task { @MainActor [weak self] in
                        guard let self, self.isTestingMic else { return }
                        guard now - self.lastMeterEmitTime >= 0.045 else { return }
                        self.lastMeterEmitTime = now
                        self.testLevel = self.testLevel * 0.40 + normalized * 0.60
                    }
                }
                try capture.start()
                Task { @MainActor [weak self] in
                    guard let self else {
                        meterQueue.async { capture.stopAndDispose() }
                        return
                    }
                    if !self.isTestingMic {
                        meterQueue.async { capture.stopAndDispose() }
                        return
                    }
                    self.activeTestCapture = capture
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.stopMicTest()
                    self?.refreshDevices()
                }
            }
        }

        let autoStop = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.stopMicTest()
            }
        }
        testAutoStopWorkItem = autoStop
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: autoStop)
    }

    public func stopMicTest() {
        testAutoStopWorkItem?.cancel()
        testAutoStopWorkItem = nil
        isTestingMic = false
        testLevel = 0.0
        if let capture = activeTestCapture {
            activeTestCapture = nil
            testAudioQueue.async {
                capture.stopAndDispose()
            }
        }
    }

    // MARK: - CoreAudio Property Listeners & Low-Level Readers

    private func installCoreAudioListeners() {
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.scheduleCoalescedRefresh()
            }
        }
        devicesListenerBlock = devBlock
        _ = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddr,
            listenerQueue,
            devBlock
        )

        var defaultAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.scheduleCoalescedRefresh()
            }
        }
        defaultInputListenerBlock = defBlock
        _ = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultAddr,
            listenerQueue,
            defBlock
        )
    }

    nonisolated private func removeCoreAudioListeners() {
        // Listeners are attached for app lifetime alongside AppState; best-effort cleanup if deallocated.
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let devBlock = self.devicesListenerBlock {
                var devicesAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyDevices,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                _ = AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &devicesAddr,
                    self.listenerQueue,
                    devBlock
                )
                self.devicesListenerBlock = nil
            }
            if let defBlock = self.defaultInputListenerBlock {
                var defaultAddr = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyDefaultInputDevice,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                _ = AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &defaultAddr,
                    self.listenerQueue,
                    defBlock
                )
                self.defaultInputListenerBlock = nil
            }
        }
    }

    private func scheduleCoalescedRefresh() {
        pendingRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshDevices()
            }
        }
        pendingRefreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    nonisolated private static func inputChannelCount(for deviceID: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioBufferList>.size) else {
            return 0
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, raw) == noErr else {
            return 0
        }
        let abl = raw.assumingMemoryBound(to: AudioBufferList.self)
        let buffers = UnsafeMutableAudioBufferListPointer(abl)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    nonisolated private static func stringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfStr) == noErr,
              let retained = cfStr?.takeRetainedValue() else {
            return nil
        }
        return (retained as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func transportType(for deviceID: AudioDeviceID) -> UInt32 {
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

    nonisolated private static func nominalSampleRate(for deviceID: AudioDeviceID) -> Double {
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &rate) == noErr else {
            return 0
        }
        return Double(rate)
    }
}
