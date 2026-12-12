import Foundation
import AppKit
import CoreGraphics
import Carbon.HIToolbox

public enum RecordedShortcutResult: Equatable, Sendable {
    case preset(TriggerKeyOption)
    case custom(CustomHotkeySpec)
    case cancelled
}

public enum HotkeyChannel: String, Equatable, Sendable {
    case dictate
    case translate
}

/// Supports all Left & Right macOS single-modifier keys (`Fn`, `Left/Right Option`, `Left/Right Command`,
/// `Left/Right Control`, `Left/Right Shift`), `Option + Space`, and arbitrary custom Carbon combos,
/// in both Tap-to-Toggle and Hold-to-Talk modes, while ignoring TypeZero's own synthetic typewriter keystrokes (`0x545A_5359`).
public final class HotkeyMonitor {
    /// Magic marker stamped onto every synthetic CGEvent emitted by TypeZero so HotkeyMonitor NEVER confuses live typing with user combo keys!
    public static let syntheticEventMarker: Int64 = 0x545A_5359

    // IOKit `<IOKit/hidsystem/IOLLEvent.h>` device-dependent Left / Right modifier bitmasks
    public static let nxDeviceLeftCtrlMask: UInt   = 0x0000_0001
    public static let nxDeviceLeftShiftMask: UInt  = 0x0000_0002
    public static let nxDeviceRightShiftMask: UInt = 0x0000_0004
    public static let nxDeviceLeftCmdMask: UInt    = 0x0000_0008
    public static let nxDeviceRightCmdMask: UInt   = 0x0000_0010
    public static let nxDeviceLeftAltMask: UInt    = 0x0000_0020
    public static let nxDeviceRightAltMask: UInt   = 0x0000_0040
    public static let nxDeviceRightCtrlMask: UInt  = 0x0000_2000

    public var triggerOption: TriggerKeyOption = .fnKey {
        didSet {
            resetTransientKeyState()
            if isStarted {
                refreshCarbonHotKeyRegistration()
            }
        }
    }

    public var customSpec: CustomHotkeySpec = .default {
        didSet {
            if isStarted && triggerOption == .custom {
                refreshCarbonHotKeyRegistration()
            }
        }
    }

    public var translateEnabled: Bool = true {
        didSet {
            if isStarted {
                refreshCarbonHotKeyRegistration()
            }
        }
    }

    public var translateTriggerOption: TriggerKeyOption = .rightOption {
        didSet {
            resetTransientKeyState()
            if isStarted {
                refreshCarbonHotKeyRegistration()
            }
        }
    }

    public var translateCustomSpec: CustomHotkeySpec = CustomHotkeySpec(keyCode: 17, carbonModifiers: UInt32(optionKey), label: "⌥ + T") {
        didSet {
            if isStarted && translateTriggerOption == .custom {
                refreshCarbonHotKeyRegistration()
            }
        }
    }

    public var behavior: TriggerBehavior = .tapToggle {
        didSet {
            resetTransientKeyState()
        }
    }

    public var onPrewarmMic: (() -> Void)?
    public var onTriggerStart: (() -> Void)?
    public var onTriggerStop: (() -> Void)?
    public var onTriggerChannelStart: ((HotkeyChannel) -> Void)?
    public var onTriggerChannelStop: ((HotkeyChannel) -> Void)?
    public var onCancel: (() -> Void)?
    /// Fires when the user physically presses bare `Return` / `Numpad Enter` / `Cmd+Return` (not Shift/Opt newline),
    /// allowing TypeZero to immediately abort post-polish pasting if the user already sent the message!
    public var onUserSubmitKeyPressed: (() -> Void)?
    /// Lightweight post-dictation activity hooks (enabled ONLY during an active AutoLearn observation window).
    public var onUserKeyActivity: (() -> Void)?
    public var onUserMouseDownActivity: (() -> Void)?
    /// Fires if Carbon `RegisterEventHotKey` returns an error (e.g. shortcut conflict with macOS or another app).
    public var onRegistrationFailed: ((String) -> Void)?
    /// Fires if macOS denied global event monitoring on `start()` (e.g. Accessibility permission not yet active).
    public var onGlobalMonitorUnavailable: (() -> Void)?

    public private(set) var isGlobalMonitoringActive: Bool = false
    public private(set) var restartCount: Int = 0

    private let activityFlagLock = NSLock()
    private var autoLearnActivityTracking: Bool = false

    public func setAutoLearnActivityTracking(_ enabled: Bool) {
        activityFlagLock.lock()
        autoLearnActivityTracking = enabled
        activityFlagLock.unlock()
    }

    private var isAutoLearnActivityTrackingEnabled: Bool {
        activityFlagLock.lock()
        let v = autoLearnActivityTracking
        activityFlagLock.unlock()
        return v
    }

    private var isStarted: Bool = false
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    private var carbonHotKeyRef: EventHotKeyRef?
    private var translateCarbonHotKeyRef: EventHotKeyRef?
    private var carbonEventHandlerRef: EventHandlerRef?

    private var isModifierPhysicallyDown: Bool = false
    private var activeDownChannel: HotkeyChannel?
    private var activeRecordingChannel: HotkeyChannel?
    private var otherKeyPressedDuringHold: Bool = false
    private var isRecordingToggledOn: Bool = false
    private var holdDidFireStart: Bool = false
    private var pendingHoldStartWorkItem: DispatchWorkItem?
    /// Prevents the release edge of a "stop press" from accidentally starting a new recording
    private var swallowNextReleaseAfterInstantStop: Bool = false

    // Interactive shortcut recorder state
    private var isCapturingShortcut: Bool = false
    private var captureLocalKeyMonitor: Any?
    private var captureLocalFlagsMonitor: Any?
    private var captureCandidateSingleModifier: TriggerKeyOption?
    private var captureSawOtherKey: Bool = false

    public init() {}

    deinit {
        stop()
    }

    public func syncRecordingState(_ active: Bool) {
        isRecordingToggledOn = active
        if !active {
            isModifierPhysicallyDown = false
            activeDownChannel = nil
            activeRecordingChannel = nil
            holdDidFireStart = false
            pendingHoldStartWorkItem?.cancel()
            pendingHoldStartWorkItem = nil
        }
    }

    private func resetTransientKeyState() {
        pendingHoldStartWorkItem?.cancel()
        pendingHoldStartWorkItem = nil
        isModifierPhysicallyDown = false
        activeDownChannel = nil
        otherKeyPressedDuringHold = false
        holdDidFireStart = false
        swallowNextReleaseAfterInstantStop = false
    }

    private func fireStart(channel: HotkeyChannel) {
        if let cb = onTriggerChannelStart {
            cb(channel)
        } else if channel == .dictate {
            onTriggerStart?()
        }
    }

    private func fireStop(channel: HotkeyChannel) {
        if let cb = onTriggerChannelStop {
            cb(channel)
        } else {
            onTriggerStop?()
        }
    }

    private func option(for channel: HotkeyChannel) -> TriggerKeyOption {
        channel == .translate ? translateTriggerOption : triggerOption
    }

    private var hasDistinctTranslateSingleModifier: Bool {
        translateEnabled
            && translateTriggerOption.isSingleModifierKey
            && !Self.triggersConflict(
                optionA: triggerOption,
                customA: customSpec,
                optionB: translateTriggerOption,
                customB: translateCustomSpec
            )
    }

    private func matchedSingleModifierPressChannel(keyCode: UInt16, rawFlags: UInt) -> HotkeyChannel? {
        if triggerOption.isSingleModifierKey,
           Self.matchesSingleModifierPress(option: triggerOption, keyCode: keyCode, rawFlags: rawFlags) {
            return .dictate
        }
        if hasDistinctTranslateSingleModifier,
           Self.matchesSingleModifierPress(option: translateTriggerOption, keyCode: keyCode, rawFlags: rawFlags) {
            return .translate
        }
        return nil
    }

    public static func triggersConflict(
        optionA: TriggerKeyOption,
        customA: CustomHotkeySpec,
        optionB: TriggerKeyOption,
        customB: CustomHotkeySpec
    ) -> Bool {
        func resolvedComboSpec(_ opt: TriggerKeyOption, _ custom: CustomHotkeySpec) -> CustomHotkeySpec? {
            switch opt {
            case .optionSpace:
                return CustomHotkeySpec(keyCode: 49, carbonModifiers: UInt32(optionKey), label: "⌥ + Space")
            case .custom:
                return custom
            default:
                return nil
            }
        }
        if optIsSingle(optionA) && optIsSingle(optionB) {
            return optionA == optionB
        }
        if let comboA = resolvedComboSpec(optionA, customA),
           let comboB = resolvedComboSpec(optionB, customB) {
            return comboA.keyCode == comboB.keyCode && comboA.carbonModifiers == comboB.carbonModifiers
        }
        return false
    }

    private static func optIsSingle(_ option: TriggerKeyOption) -> Bool {
        option.isSingleModifierKey
    }

    public static func recommendedNonConflictingTranslateTrigger(
        for dictateOption: TriggerKeyOption,
        dictateCustom: CustomHotkeySpec
    ) -> (TriggerKeyOption, CustomHotkeySpec) {
        let fallbackSpec = CustomHotkeySpec(keyCode: 17, carbonModifiers: UInt32(optionKey), label: "⌥ + T")
        let candidates: [(TriggerKeyOption, CustomHotkeySpec)] = [
            (.rightOption, fallbackSpec),
            (.rightCommand, fallbackSpec),
            (.custom, fallbackSpec),
            (.custom, CustomHotkeySpec(keyCode: 17, carbonModifiers: UInt32(controlKey), label: "⌃ + T"))
        ]
        for cand in candidates {
            if !triggersConflict(optionA: dictateOption, customA: dictateCustom, optionB: cand.0, customB: cand.1) {
                return cand
            }
        }
        return (.custom, fallbackSpec)
    }

    public func start() {
        stop()
        isStarted = true
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleRegularKeyDown(event)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleRegularKeyDown(event)
            return event
        }
        let mouseMask: NSEvent.EventTypeMask = [
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .scrollWheel
        ]
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseMask) { [weak self] event in
            guard let self else { return }
            self.handleMouseChordActivity()
            if event.type == .leftMouseDown && self.isAutoLearnActivityTrackingEnabled {
                DispatchQueue.main.async { self.onUserMouseDownActivity?() }
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseMask) { [weak self] event in
            if let self {
                self.handleMouseChordActivity()
                if event.type == .leftMouseDown && self.isAutoLearnActivityTrackingEnabled {
                    DispatchQueue.main.async { self.onUserMouseDownActivity?() }
                }
            }
            return event
        }
        installCarbonEventHandlerIfNeeded()
        refreshCarbonHotKeyRegistration()
        isGlobalMonitoringActive = (globalFlagsMonitor != nil && globalKeyMonitor != nil)
        if !isGlobalMonitoringActive {
            DispatchQueue.main.async { [weak self] in
                self?.onGlobalMonitorUnavailable?()
            }
        }
    }

    /// Safely tears down and re-installs global NSEvent monitors + Carbon HotKeys after permission grant,
    /// macOS sleep/wake, or screen unlock while preserving active recording state.
    public func restartIfStarted() {
        guard isStarted, !isCapturingShortcut else { return }
        let wasRecording = isRecordingToggledOn
        let prevChannel = activeRecordingChannel
        start()
        isRecordingToggledOn = wasRecording
        activeRecordingChannel = wasRecording ? prevChannel : nil
        restartCount += 1
    }

    /// Pure state recovery guard: if a previous release edge was lost during Secure Input / screen lock,
    /// clear stuck transient modifier locks whenever a fresh event arrives with no held target modifier.
    @discardableResult
    public func recoverStaleTransientStateIfNeeded(keyCode: UInt16, rawFlags: UInt) -> Bool {
        var recovered = false
        if swallowNextReleaseAfterInstantStop {
            let downChan = activeDownChannel ?? activeRecordingChannel ?? .dictate
            let downOpt = option(for: downChan)
            if downOpt.isSingleModifierKey,
               Self.matchesSingleModifierRelease(option: downOpt, keyCode: keyCode, rawFlags: rawFlags) {
                swallowNextReleaseAfterInstantStop = false
                isModifierPhysicallyDown = false
                activeDownChannel = nil
                recovered = true
            }
        } else if isModifierPhysicallyDown {
            let downChan = activeDownChannel ?? .dictate
            let opt = option(for: downChan)
            let isDownKey = opt.isSingleModifierKey
                && Self.matchesSingleModifierPress(option: opt, keyCode: keyCode, rawFlags: rawFlags)
            if isDownKey {
                // Received a fresh press while still marked down -> previous release was dropped!
                resetTransientKeyState()
                recovered = true
            }
        }
        return recovered
    }

    public func stop() {
        cancelInteractiveCapture()
        isStarted = false
        isGlobalMonitoringActive = false
        if let globalFlagsMonitor { NSEvent.removeMonitor(globalFlagsMonitor) }
        if let localFlagsMonitor { NSEvent.removeMonitor(localFlagsMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        if let globalMouseMonitor { NSEvent.removeMonitor(globalMouseMonitor) }
        if let localMouseMonitor { NSEvent.removeMonitor(localMouseMonitor) }
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        globalKeyMonitor = nil
        localKeyMonitor = nil
        globalMouseMonitor = nil
        localMouseMonitor = nil
        unregisterCarbonHotKey()
        if let handler = carbonEventHandlerRef {
            RemoveEventHandler(handler)
            carbonEventHandlerRef = nil
        }
        resetTransientKeyState()
        isRecordingToggledOn = false
    }

    // MARK: - Interactive Shortcut Recorder (Single Left/Right Modifier OR Combo Key)

    public func beginInteractiveCapture(completion: @escaping (RecordedShortcutResult) -> Void) {
        cancelInteractiveCapture()
        isCapturingShortcut = true
        captureCandidateSingleModifier = nil
        captureSawOtherKey = false

        captureLocalFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self, self.isCapturingShortcut else { return event }
            let raw = event.modifierFlags.rawValue
            let activeFamilies = event.modifierFlags.intersection([.command, .option, .control, .shift, .function])

            if !activeFamilies.isEmpty {
                if !self.captureSawOtherKey,
                   let singleOpt = Self.singleModifierOption(forKeyCode: event.keyCode, rawFlags: raw),
                   !Self.hasConflictingModifiers(option: singleOpt, rawFlags: raw) {
                    self.captureCandidateSingleModifier = singleOpt
                } else {
                    // Multiple modifiers held together -> wait for regular key combo
                    self.captureCandidateSingleModifier = nil
                    self.captureSawOtherKey = true
                }
            } else {
                // All modifiers released! If a clean single modifier was tapped alone, commit it immediately!
                if let chosenSingle = self.captureCandidateSingleModifier, !self.captureSawOtherKey {
                    self.finishInteractiveCapture(with: .preset(chosenSingle), completion: completion)
                } else {
                    self.captureCandidateSingleModifier = nil
                    self.captureSawOtherKey = false
                }
            }
            return nil
        }

        captureLocalKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isCapturingShortcut else { return event }
            self.captureSawOtherKey = true
            self.captureCandidateSingleModifier = nil

            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // Bare Esc cancels shortcut capture
            if event.keyCode == 53 && mods.isEmpty {
                self.finishInteractiveCapture(with: .cancelled, completion: completion)
                return nil
            }

            let isStandaloneFunctionKey = Self.isFunctionKey(event.keyCode)
            guard !mods.isEmpty || isStandaloneFunctionKey else {
                // Ignore bare letter/number press without modifier so user doesn't accidentally bind plain 'A'
                return nil
            }

            let carbonMods = Self.carbonModifiers(from: mods)
            if event.keyCode == 49 && carbonMods == UInt32(optionKey) {
                self.finishInteractiveCapture(with: .preset(.optionSpace), completion: completion)
                return nil
            }

            let label = Self.formatComboLabel(keyCode: event.keyCode, carbonModifiers: carbonMods)
            let spec = CustomHotkeySpec(keyCode: event.keyCode, carbonModifiers: carbonMods, label: label)
            self.finishInteractiveCapture(with: .custom(spec), completion: completion)
            return nil
        }
    }

    public func cancelInteractiveCapture() {
        isCapturingShortcut = false
        if let m = captureLocalFlagsMonitor { NSEvent.removeMonitor(m) }
        if let m = captureLocalKeyMonitor { NSEvent.removeMonitor(m) }
        captureLocalFlagsMonitor = nil
        captureLocalKeyMonitor = nil
        captureCandidateSingleModifier = nil
        captureSawOtherKey = false
    }

    private func finishInteractiveCapture(
        with result: RecordedShortcutResult,
        completion: @escaping (RecordedShortcutResult) -> Void
    ) {
        cancelInteractiveCapture()
        DispatchQueue.main.async {
            completion(result)
        }
    }

    // MARK: - Carbon Global Combo HotKey (`⌥ + Space` & Custom Combos — Zero Leaked Keystrokes)

    private func installCarbonEventHandlerIfNeeded() {
        guard carbonEventHandlerRef == nil else { return }
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let selfPtr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userData).takeUnretainedValue()
                var receivedID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &receivedID
                )
                guard status == noErr,
                      receivedID.signature == OSType(0x545A_484B) else {
                    return OSStatus(eventNotHandledErr)
                }
                let channel: HotkeyChannel
                switch receivedID.id {
                case 1:
                    channel = .dictate
                case 2:
                    channel = .translate
                default:
                    return OSStatus(eventNotHandledErr)
                }
                let kind = GetEventKind(eventRef)
                monitor.handleCarbonHotKeyEvent(channel: channel, kind: kind)
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            selfPtr,
            &carbonEventHandlerRef
        )
    }

    private func unregisterCarbonHotKey() {
        if let ref = carbonHotKeyRef {
            UnregisterEventHotKey(ref)
            carbonHotKeyRef = nil
        }
        if let ref = translateCarbonHotKeyRef {
            UnregisterEventHotKey(ref)
            translateCarbonHotKeyRef = nil
        }
    }

    private func comboSpec(for option: TriggerKeyOption, custom: CustomHotkeySpec) -> CustomHotkeySpec? {
        switch option {
        case .optionSpace:
            return CustomHotkeySpec(keyCode: 49, carbonModifiers: UInt32(optionKey), label: "⌥ + Space")
        case .custom:
            return custom
        default:
            return nil
        }
    }

    private func refreshCarbonHotKeyRegistration() {
        unregisterCarbonHotKey()

        if !triggerOption.isSingleModifierKey,
           let targetSpec = comboSpec(for: triggerOption, custom: customSpec) {
            let hotKeyID = EventHotKeyID(signature: OSType(0x545A_484B), id: 1) // 'TZHK' #1 Dictate
            let status = RegisterEventHotKey(
                UInt32(targetSpec.keyCode),
                targetSpec.carbonModifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &carbonHotKeyRef
            )
            if status != noErr {
                let label = targetSpec.label
                DispatchQueue.main.async { [weak self] in
                    self?.onRegistrationFailed?(label)
                }
            }
        }

        if translateEnabled,
           !translateTriggerOption.isSingleModifierKey,
           !Self.triggersConflict(optionA: triggerOption, customA: customSpec, optionB: translateTriggerOption, customB: translateCustomSpec),
           let translateSpec = comboSpec(for: translateTriggerOption, custom: translateCustomSpec) {
            let translateID = EventHotKeyID(signature: OSType(0x545A_484B), id: 2) // 'TZHK' #2 Translate
            let status = RegisterEventHotKey(
                UInt32(translateSpec.keyCode),
                translateSpec.carbonModifiers,
                translateID,
                GetApplicationEventTarget(),
                0,
                &translateCarbonHotKeyRef
            )
            if status != noErr {
                let label = translateSpec.label
                DispatchQueue.main.async { [weak self] in
                    self?.onRegistrationFailed?(label)
                }
            }
        }
    }

    private func handleCarbonHotKeyEvent(channel: HotkeyChannel, kind: UInt32) {
        let opt = option(for: channel)
        guard !isCapturingShortcut, !opt.isSingleModifierKey else { return }
        if channel == .translate && !translateEnabled { return }

        if kind == UInt32(kEventHotKeyPressed) {
            switch behavior {
            case .tapToggle:
                if isRecordingToggledOn {
                    isRecordingToggledOn = false
                    let stopChan = activeRecordingChannel ?? channel
                    activeRecordingChannel = nil
                    DispatchQueue.main.async { self.fireStop(channel: stopChan) }
                } else {
                    isRecordingToggledOn = true
                    activeRecordingChannel = channel
                    DispatchQueue.main.async { self.fireStart(channel: channel) }
                }
            case .holdToTalk:
                if !isModifierPhysicallyDown {
                    isModifierPhysicallyDown = true
                    activeDownChannel = channel
                    holdDidFireStart = true
                    isRecordingToggledOn = true
                    activeRecordingChannel = channel
                    DispatchQueue.main.async { self.fireStart(channel: channel) }
                }
            }
        } else if kind == UInt32(kEventHotKeyReleased) {
            if behavior == .holdToTalk, isModifierPhysicallyDown, activeDownChannel == channel {
                isModifierPhysicallyDown = false
                activeDownChannel = nil
                if holdDidFireStart {
                    holdDidFireStart = false
                    isRecordingToggledOn = false
                    let stopChan = activeRecordingChannel ?? channel
                    activeRecordingChannel = nil
                    DispatchQueue.main.async { self.fireStop(channel: stopChan) }
                }
            }
        }
    }

    // MARK: - Single-Modifier Event Handling (`flagsChanged` + `Esc` & Combo Cancellation)

    private func handleRegularKeyDown(_ event: NSEvent) {
        guard !isCapturingShortcut else { return }
        if let cg = event.cgEvent,
           cg.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMarker {
            return
        }

        if isModifierPhysicallyDown {
            otherKeyPressedDuringHold = true
            // If user pressed `⌘+C` or `⇧+A` during hold-to-talk, abort cleanly so normal shortcut works uninterrupted!
            if behavior == .holdToTalk {
                pendingHoldStartWorkItem?.cancel()
                pendingHoldStartWorkItem = nil
                if holdDidFireStart {
                    holdDidFireStart = false
                    isRecordingToggledOn = false
                    DispatchQueue.main.async { self.onCancel?() }
                }
                return
            }
        }

        if event.keyCode == 53 && isRecordingToggledOn {
            isRecordingToggledOn = false
            holdDidFireStart = false
            swallowNextReleaseAfterInstantStop = false
            DispatchQueue.main.async { self.onCancel?() }
            return
        }

        if Self.isUserSubmitEnterKey(keyCode: event.keyCode, modifiers: event.modifierFlags) {
            DispatchQueue.main.async { self.onUserSubmitKeyPressed?() }
        } else if isAutoLearnActivityTrackingEnabled {
            DispatchQueue.main.async { self.onUserKeyActivity?() }
        }
    }

    public static func isUserSubmitEnterKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard keyCode == 36 || keyCode == 76 else { return false }
        // Shift+Enter / Option+Enter / Control+Enter are soft newlines inside chat boxes, not message send!
        if !modifiers.intersection([.shift, .option, .control]).isEmpty {
            return false
        }
        return true
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let anySingleModifier = triggerOption.isSingleModifierKey || hasDistinctTranslateSingleModifier
        guard !isCapturingShortcut, anySingleModifier else { return }
        if let cg = event.cgEvent,
           cg.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMarker {
            return
        }

        switch behavior {
        case .tapToggle:
            handleTapToggle(event)
        case .holdToTalk:
            handleHoldToTalk(event)
        }
    }

    /// Cancels modifier-only trigger whenever the user performs `Option + Click` / `Option + Drag` / `Option + Scroll`!
    private func handleMouseChordActivity() {
        guard isModifierPhysicallyDown else { return }
        otherKeyPressedDuringHold = true
        pendingHoldStartWorkItem?.cancel()
        pendingHoldStartWorkItem = nil
        if behavior == .holdToTalk && holdDidFireStart {
            holdDidFireStart = false
            isRecordingToggledOn = false
            activeRecordingChannel = nil
            DispatchQueue.main.async { self.onCancel?() }
        }
    }

    internal func simulateStuckTransientModifierForTesting(
        channel: HotkeyChannel = .dictate,
        physicallyDown: Bool,
        swallowNextRelease: Bool
    ) {
        isModifierPhysicallyDown = physicallyDown
        activeDownChannel = physicallyDown ? channel : nil
        swallowNextReleaseAfterInstantStop = swallowNextRelease
    }

    internal var isTransientModifierStuckForTesting: Bool {
        isModifierPhysicallyDown || swallowNextReleaseAfterInstantStop
    }

    private func handleTapToggle(_ event: NSEvent) {
        let rawFlags = event.modifierFlags.rawValue
        if swallowNextReleaseAfterInstantStop {
            let downChan = activeDownChannel ?? activeRecordingChannel ?? .dictate
            let downOpt = option(for: downChan)
            if downOpt.isSingleModifierKey,
               Self.matchesSingleModifierRelease(option: downOpt, keyCode: event.keyCode, rawFlags: rawFlags) {
                swallowNextReleaseAfterInstantStop = false
                isModifierPhysicallyDown = false
                activeDownChannel = nil
                return
            }
            if downOpt.isSingleModifierKey,
               Self.matchesSingleModifierPress(option: downOpt, keyCode: event.keyCode, rawFlags: rawFlags) {
                // Previous release edge was dropped (e.g. Secure Input / screen lock); recover and treat as fresh press!
                swallowNextReleaseAfterInstantStop = false
                isModifierPhysicallyDown = false
                activeDownChannel = nil
            } else {
                return
            }
        }

        // Self-heal if macOS dropped a previous release event during Secure Input / lock screen.
        _ = recoverStaleTransientStateIfNeeded(keyCode: event.keyCode, rawFlags: rawFlags)

        if !isModifierPhysicallyDown {
            guard NSEvent.pressedMouseButtons == 0,
                  let matchedChannel = matchedSingleModifierPressChannel(keyCode: event.keyCode, rawFlags: rawFlags) else {
                return
            }
            isModifierPhysicallyDown = true
            activeDownChannel = matchedChannel
            otherKeyPressedDuringHold = false

            if isRecordingToggledOn {
                isRecordingToggledOn = false
                swallowNextReleaseAfterInstantStop = true
                let stopChan = activeRecordingChannel ?? matchedChannel
                activeRecordingChannel = nil
                DispatchQueue.main.async { self.fireStop(channel: stopChan) }
            } else {
                // KeyDown zero-wait mic pre-roll: wake hardware mic & fill pre-roll ring buffer BEFORE key release!
                DispatchQueue.main.async { self.onPrewarmMic?() }
            }
        } else {
            let downChan = activeDownChannel ?? .dictate
            let opt = option(for: downChan)
            if Self.hasConflictingModifiers(option: opt, rawFlags: rawFlags) || NSEvent.pressedMouseButtons != 0 {
                otherKeyPressedDuringHold = true
            }
            guard Self.matchesSingleModifierRelease(option: opt, keyCode: event.keyCode, rawFlags: rawFlags) else { return }
            isModifierPhysicallyDown = false
            activeDownChannel = nil

            guard !otherKeyPressedDuringHold, NSEvent.pressedMouseButtons == 0 else { return }

            if !isRecordingToggledOn {
                isRecordingToggledOn = true
                activeRecordingChannel = downChan
                DispatchQueue.main.async { self.fireStart(channel: downChan) }
            }
        }
    }

    private func handleHoldToTalk(_ event: NSEvent) {
        let rawFlags = event.modifierFlags.rawValue
        _ = recoverStaleTransientStateIfNeeded(keyCode: event.keyCode, rawFlags: rawFlags)
        if !isModifierPhysicallyDown {
            guard NSEvent.pressedMouseButtons == 0,
                  let matchedChannel = matchedSingleModifierPressChannel(keyCode: event.keyCode, rawFlags: rawFlags) else {
                return
            }
            let opt = option(for: matchedChannel)
            isModifierPhysicallyDown = true
            activeDownChannel = matchedChannel
            otherKeyPressedDuringHold = false
            holdDidFireStart = false
            pendingHoldStartWorkItem?.cancel()
            pendingHoldStartWorkItem = nil

            if opt.isComboProneLeftModifier {
                // Wake mic immediately on KeyDown so 180ms combo-debounce never clips the opening syllable!
                DispatchQueue.main.async { self.onPrewarmMic?() }
                // 180ms intentional-hold guard on Left Cmd/Shift/Opt/Ctrl so thumb grazes & `⌘+C` / `⌥+Click` NEVER trigger!
                let work = DispatchWorkItem { [weak self] in
                    guard let self,
                          self.isModifierPhysicallyDown,
                          self.activeDownChannel == matchedChannel,
                          !self.otherKeyPressedDuringHold,
                          NSEvent.pressedMouseButtons == 0 else { return }
                    self.holdDidFireStart = true
                    self.isRecordingToggledOn = true
                    self.activeRecordingChannel = matchedChannel
                    self.fireStart(channel: matchedChannel)
                }
                pendingHoldStartWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
            } else {
                holdDidFireStart = true
                isRecordingToggledOn = true
                activeRecordingChannel = matchedChannel
                DispatchQueue.main.async { self.fireStart(channel: matchedChannel) }
            }
        } else {
            let downChan = activeDownChannel ?? .dictate
            let opt = option(for: downChan)
            if Self.hasConflictingModifiers(option: opt, rawFlags: rawFlags) {
                otherKeyPressedDuringHold = true
                pendingHoldStartWorkItem?.cancel()
                pendingHoldStartWorkItem = nil
                if holdDidFireStart {
                    holdDidFireStart = false
                    isRecordingToggledOn = false
                    activeRecordingChannel = nil
                    DispatchQueue.main.async { self.onCancel?() }
                }
            }
            guard Self.matchesSingleModifierRelease(option: opt, keyCode: event.keyCode, rawFlags: rawFlags) else { return }
            pendingHoldStartWorkItem?.cancel()
            pendingHoldStartWorkItem = nil
            isModifierPhysicallyDown = false
            activeDownChannel = nil

            if holdDidFireStart && !otherKeyPressedDuringHold {
                holdDidFireStart = false
                isRecordingToggledOn = false
                let stopChan = activeRecordingChannel ?? downChan
                activeRecordingChannel = nil
                DispatchQueue.main.async { self.fireStop(channel: stopChan) }
            } else {
                holdDidFireStart = false
            }
        }
    }

    // MARK: - Deterministic Pure Static Key Matchers (Left / Right Isolated & Self-Testable)

    public static func singleModifierOption(forKeyCode keyCode: UInt16, rawFlags: UInt) -> TriggerKeyOption? {
        let flags = NSEvent.ModifierFlags(rawValue: rawFlags)
        switch keyCode {
        case 63, 179:
            return flags.contains(.function) ? .fnKey : nil
        case 58:
            return flags.contains(.option) ? .leftOption : nil
        case 61:
            return flags.contains(.option) ? .rightOption : nil
        case 55:
            return flags.contains(.command) ? .leftCommand : nil
        case 54:
            return flags.contains(.command) ? .rightCommand : nil
        case 59:
            return flags.contains(.control) ? .leftControl : nil
        case 62:
            return flags.contains(.control) ? .rightControl : nil
        case 56:
            return flags.contains(.shift) ? .leftShift : nil
        case 60:
            return flags.contains(.shift) ? .rightShift : nil
        default:
            return nil
        }
    }

    public static func hasConflictingModifiers(option: TriggerKeyOption, rawFlags: UInt) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: rawFlags)
        switch option {
        case .fnKey:
            return !flags.intersection([.command, .option, .control, .shift]).isEmpty
        case .leftOption:
            return !flags.intersection([.command, .control, .shift]).isEmpty || (rawFlags & nxDeviceRightAltMask) != 0
        case .rightOption:
            return !flags.intersection([.command, .control, .shift]).isEmpty || (rawFlags & nxDeviceLeftAltMask) != 0
        case .leftCommand:
            return !flags.intersection([.option, .control, .shift]).isEmpty || (rawFlags & nxDeviceRightCmdMask) != 0
        case .rightCommand:
            return !flags.intersection([.option, .control, .shift]).isEmpty || (rawFlags & nxDeviceLeftCmdMask) != 0
        case .leftControl:
            return !flags.intersection([.command, .option, .shift]).isEmpty || (rawFlags & nxDeviceRightCtrlMask) != 0
        case .rightControl:
            return !flags.intersection([.command, .option, .shift]).isEmpty || (rawFlags & nxDeviceLeftCtrlMask) != 0
        case .leftShift:
            return !flags.intersection([.command, .option, .control]).isEmpty || (rawFlags & nxDeviceRightShiftMask) != 0
        case .rightShift:
            return !flags.intersection([.command, .option, .control]).isEmpty || (rawFlags & nxDeviceLeftShiftMask) != 0
        case .optionSpace, .custom:
            return false
        }
    }

    public static func matchesSingleModifierPress(option: TriggerKeyOption, keyCode: UInt16, rawFlags: UInt) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: rawFlags)
        guard !hasConflictingModifiers(option: option, rawFlags: rawFlags) else { return false }
        switch option {
        case .fnKey:
            return flags.contains(.function) && !flags.contains(.numericPad)
        case .leftOption:
            return keyCode == 58 && flags.contains(.option)
        case .rightOption:
            return keyCode == 61 && flags.contains(.option)
        case .leftCommand:
            return keyCode == 55 && flags.contains(.command)
        case .rightCommand:
            return keyCode == 54 && flags.contains(.command)
        case .leftControl:
            return keyCode == 59 && flags.contains(.control)
        case .rightControl:
            return keyCode == 62 && flags.contains(.control)
        case .leftShift:
            return keyCode == 56 && flags.contains(.shift)
        case .rightShift:
            return keyCode == 60 && flags.contains(.shift)
        case .optionSpace, .custom:
            return false
        }
    }

    public static func matchesSingleModifierRelease(option: TriggerKeyOption, keyCode: UInt16, rawFlags: UInt) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: rawFlags)
        switch option {
        case .fnKey:
            return !flags.contains(.function)
        case .leftOption:
            return !flags.contains(.option) || (keyCode == 58 && (rawFlags & nxDeviceLeftAltMask) == 0)
        case .rightOption:
            return !flags.contains(.option) || (keyCode == 61 && (rawFlags & nxDeviceRightAltMask) == 0)
        case .leftCommand:
            return !flags.contains(.command) || (keyCode == 55 && (rawFlags & nxDeviceLeftCmdMask) == 0)
        case .rightCommand:
            return !flags.contains(.command) || (keyCode == 54 && (rawFlags & nxDeviceRightCmdMask) == 0)
        case .leftControl:
            return !flags.contains(.control) || (keyCode == 59 && (rawFlags & nxDeviceLeftCtrlMask) == 0)
        case .rightControl:
            return !flags.contains(.control) || (keyCode == 62 && (rawFlags & nxDeviceRightCtrlMask) == 0)
        case .leftShift:
            return !flags.contains(.shift) || (keyCode == 56 && (rawFlags & nxDeviceLeftShiftMask) == 0)
        case .rightShift:
            return !flags.contains(.shift) || (keyCode == 60 && (rawFlags & nxDeviceRightShiftMask) == 0)
        case .optionSpace, .custom:
            return false
        }
    }

    // MARK: - Shortcut Formatting Helpers

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option)  { mask |= UInt32(optionKey) }
        if flags.contains(.shift)   { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    public static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        let fKeyCodes: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
        return fKeyCodes.contains(keyCode)
    }

    public static func formatComboLabel(keyCode: UInt16, carbonModifiers: UInt32) -> String {
        var parts: [String] = []
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts.append("⌃") }
        if (carbonModifiers & UInt32(optionKey)) != 0  { parts.append("⌥") }
        if (carbonModifiers & UInt32(shiftKey)) != 0   { parts.append("⇧") }
        if (carbonModifiers & UInt32(cmdKey)) != 0     { parts.append("⌘") }
        parts.append(keyName(for: keyCode))
        return parts.joined(separator: " + ")
    }

    public static func keyName(for keyCode: UInt16) -> String {
        let table: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
            20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
            29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "Return",
            37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N",
            46: "M", 47: ".", 48: "Tab", 49: "Space", 50: "`", 51: "Delete",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
            100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13",
            107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
            123: "←", 124: "→", 125: "↓", 126: "↑"
        ]
        return table[keyCode] ?? "Key\(keyCode)"
    }
}
