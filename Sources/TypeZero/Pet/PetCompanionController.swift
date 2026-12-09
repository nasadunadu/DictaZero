import Foundation
import AppKit
import SwiftUI
import CoreAudio
import UniformTypeIdentifiers

/// Central @MainActor lifecycle & state coordinator for TypeZero's independent Desktop Cat Companion.
/// Combines:
/// 1) `chanke17/KuroCat` 2.5D sticker cat + NKRO hardware input + rich easter eggs & skins
/// 2) `Chingyim/Clack-Clack` 10.58s forehead-butting shift handover + authentic mechanical keyboard/mouse WAV audio + privacy/pause sync
/// 3) `TypeZero` Cloud Voice -> Pinyin Keystroke -> Text choreography (`PetVoiceBridge`) while keeping `FloatingPillPanel` 100% separate
@MainActor
public final class PetCompanionController: ObservableObject {
    private enum RenderCadence {
        case paused
        case fullscreenHidden // 2 Hz while hidden behind fullscreen app
        case asleep           // 15 Hz while sleeping
        case idle             // 30 Hz while awake at rest
        case active           // 60 Hz during input, voice typing, or shift handover

        var interval: TimeInterval {
            switch self {
            case .paused:           return 0
            case .fullscreenHidden: return 0.5
            case .asleep:           return 1.0 / 15.0
            case .idle:             return 1.0 / 30.0
            case .active:           return 1.0 / 60.0
            }
        }

        var tolerance: TimeInterval {
            switch self {
            case .paused:           return 0
            case .fullscreenHidden: return 0.15
            case .asleep:           return 0.012
            case .idle:             return 0.004
            case .active:           return 0.002
            }
        }
    }

    public static let shared = PetCompanionController()
    nonisolated(unsafe) private(set) static var sharedIfInitialized: PetCompanionController?

    // Published SwiftUI state for PetCompanionView & MainDashboardView
    @Published public private(set) var isEnabled: Bool
    @Published public private(set) var visualStyle: PetVisualStyle
    @Published private(set) var coatTheme: CatCoatTheme
    @Published private(set) var customSkinID: String
    @Published public private(set) var scale: CGFloat
    @Published public private(set) var fullClickThrough: Bool
    @Published public private(set) var fullScreenOverlay: Bool
    @Published public private(set) var autoHideFullscreen: Bool
    @Published public private(set) var whiteOutline: Bool
    @Published public private(set) var flipHorizontal: Bool
    @Published public private(set) var rotationDeg: CGFloat
    @Published private(set) var eyeTheme: EyeColorTheme
    @Published public private(set) var overrideSkinIris: Bool
    @Published private(set) var keyboardTheme: KeyboardTheme
    @Published public private(set) var customKeyboardID: String
    @Published public private(set) var keyboardMarquee: Bool
    @Published private(set) var marqueeMode: KeyboardMarqueeMode
    @Published public private(set) var keyboardKeyGlow: Bool
    @Published public private(set) var showKeyLegends: Bool
    @Published public private(set) var levelKeyboard: Bool
    @Published public private(set) var showKeyBadges: Bool
    @Published public private(set) var showMouseBadges: Bool
    @Published public private(set) var enableAnger: Bool
    @Published public private(set) var enableDragAnimation: Bool
    @Published public private(set) var petInteraction: Bool
    @Published public private(set) var footEasterEgg: Bool
    @Published public private(set) var tailEasterEgg: Bool
    @Published public private(set) var tabletMode: Int
    @Published public private(set) var autoHeadphonesOnMusic: Bool
    @Published public private(set) var hourlyAnnouncement: Bool
    @Published public private(set) var showOccasionalNameBubble: Bool
    @Published public private(set) var nameBubbleIntervalMinutes: Int
    @Published public private(set) var activeCatDisplayName: String
    @Published public private(set) var pauseInputSync: Bool
    @Published public private(set) var privacyMode: Bool
    @Published public private(set) var reducedMotion: Bool
    @Published public private(set) var obsCaptureMode: Int
    @Published public private(set) var obsHideDesktop: Bool

    // Voice typing & Handover & Sound Effects
    @Published public private(set) var enableVoiceTyping: Bool
    @Published public private(set) var voiceBadgeMode: PetVoiceBadgeMode
    @Published public private(set) var enableHandoverAnimation: Bool
    @Published public private(set) var enableHandoverSound: Bool
    @Published public private(set) var duelVoiceStyle: PetDuelVoiceStyle
    @Published public private(set) var duelVolume: Int
    @Published public private(set) var keyboardSound: Bool
    @Published public private(set) var voiceTypingSound: Bool
    @Published public private(set) var keyboardTone: PetKeyboardTone
    @Published public private(set) var keyboardVolume: Int
    @Published public private(set) var mouseSound: Bool
    @Published public private(set) var mouseTone: PetMouseTone
    @Published public private(set) var mouseVolume: Int

    // Live metrics
    @Published public private(set) var todayPhysicalKeys: Int = 0
    @Published public private(set) var todayVoiceKeys: Int = 0
    @Published public private(set) var currentKPM: Int = 0
    @Published public private(set) var petTouchCount: Int = 0
    @Published public private(set) var isHandoverRunning: Bool = false
    @Published public private(set) var inputStatusText: String = InputEngine.shared.status.rawValue
    @Published public private(set) var inputNeedsPermission: Bool = InputEngine.shared.status.needsAttention
    @Published public var statusNotice: String = ""
    private var lastMetricsPublishTime: CFTimeInterval = 0

    public var onOpenPetSettingsTab: (() -> Void)?

    private var overlayWindow: PetOverlayWindow?
    private var renderTimer: Timer?
    private var renderCadence: RenderCadence = .paused
    private var minuteTimer: Timer?
    private var lastAnnouncedHour: Int = -1
    private var nextAmbientNameBubbleTime: CFTimeInterval = CACurrentMediaTime() + 95.0
    private var lastFrameTime: CFTimeInterval = CACurrentMediaTime()
    private var screensAsleep = false
    private var hiddenByFullscreen = false
    private var lastFullscreenCheckTime: CFTimeInterval = 0
    private var fullscreenCheckInFlight = false
    private let fullscreenCheckQueue = DispatchQueue(label: "io.github.typezero.pet.fullscreen", qos: .utility)
    private var lastMusicCheckTime: CFTimeInterval = 0
    private var musicAudioSustainedSince: CFTimeInterval = 0
    private var cachedMusicPlaying = false
    private let musicCheckQueue = DispatchQueue(label: "io.github.typezero.pet.music", qos: .utility)
    private var workspaceObservers: [NSObjectProtocol] = []
    private var defaultCenterObservers: [NSObjectProtocol] = []
    private var pendingScreenRecheckWork: DispatchWorkItem?
    private var isEngineAttached = false

    var physics: CatPhysics? {
        overlayWindow?.catView.physics
    }

    public var typingLimbMode: Int {
        footEasterEgg ? (tailEasterEgg ? 0 : 1) : (tailEasterEgg ? 2 : 3)
    }

    private init() {
        let s = CatSettings.shared
        self.isEnabled = s.isEnabled
        self.visualStyle = s.visualStyle
        self.coatTheme = s.coatTheme
        self.customSkinID = s.customSkin
        self.scale = s.scale
        self.fullClickThrough = s.fullClickThrough
        self.fullScreenOverlay = s.fullScreenOverlay
        self.autoHideFullscreen = s.autoHideFullscreen
        self.whiteOutline = s.whiteOutline
        self.flipHorizontal = s.flipHorizontal
        self.rotationDeg = s.rotationDeg
        self.eyeTheme = s.eyeTheme
        self.overrideSkinIris = s.overrideSkinIris
        self.keyboardTheme = s.keyboardTheme
        self.customKeyboardID = s.customKeyboard
        self.keyboardMarquee = s.keyboardMarquee
        self.marqueeMode = s.marqueeMode
        self.keyboardKeyGlow = s.keyboardKeyGlow
        self.showKeyLegends = s.showKeyLegends
        self.levelKeyboard = s.levelKeyboard
        self.showKeyBadges = s.showKeyBadges
        self.showMouseBadges = s.showMouseBadges
        self.enableAnger = s.enableAnger
        self.enableDragAnimation = s.enableDragAnimation
        self.petInteraction = s.petInteraction
        self.footEasterEgg = s.footEasterEgg
        self.tailEasterEgg = s.tailEasterEgg
        self.tabletMode = s.tabletMode
        self.autoHeadphonesOnMusic = s.autoHeadphonesOnMusic
        self.hourlyAnnouncement = s.hourlyAnnouncement
        self.showOccasionalNameBubble = s.showOccasionalNameBubble
        self.nameBubbleIntervalMinutes = s.nameBubbleIntervalMinutes
        self.activeCatDisplayName = s.activeCatDisplayName
        self.pauseInputSync = s.pauseInputSync
        self.privacyMode = s.privacyMode
        self.reducedMotion = s.reducedMotion
        self.obsCaptureMode = s.obsCaptureMode
        self.obsHideDesktop = s.obsHideDesktop
        self.enableVoiceTyping = s.enableVoiceTyping
        self.voiceBadgeMode = s.voiceBadgeMode
        self.enableHandoverAnimation = s.enableHandoverAnimation
        self.enableHandoverSound = s.enableHandoverSound
        self.duelVoiceStyle = s.duelVoiceStyle
        self.duelVolume = s.duelVolume
        self.keyboardSound = s.keyboardSound
        self.voiceTypingSound = s.voiceTypingSound
        self.keyboardTone = s.keyboardTone
        self.keyboardVolume = s.keyboardVolume
        self.mouseSound = s.mouseSound
        self.mouseTone = s.mouseTone
        self.mouseVolume = s.mouseVolume
        self.todayPhysicalKeys = InputEngine.shared.totalKeystrokesToday
        self.todayVoiceKeys = PetVoiceBridge.shared.todayVoiceKeystrokes
        self.currentKPM = InputEngine.shared.currentKPM
        self.petTouchCount = UserDefaults.standard.integer(forKey: "TypeZero.Pet.PetCount")
        Self.sharedIfInitialized = self

        PetVoiceBridge.shared.onVoiceStatsUpdated = { [weak self] count in
            Task { @MainActor in
                self?.todayVoiceKeys = count
            }
        }
    }

    public func bootstrapOnLaunchIfNeeded() {
        guard isEnabled else { return }
        observePowerNotificationsIfNeeded()
        startHourlyTimerIfNeeded()
        activateOverlay()
    }

    public func shutdown() {
        configureRenderTimer(for: .paused)
        minuteTimer?.invalidate()
        minuteTimer = nil
        PetAudioBank.shared.stopAll()
        InputEngine.shared.flushStats()
        PetVoiceBridge.shared.flushStats()
        if isEngineAttached {
            InputEngine.shared.stop()
            isEngineAttached = false
        }
        pendingScreenRecheckWork?.cancel()
        pendingScreenRecheckWork = nil
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        for obs in defaultCenterObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        defaultCenterObservers.removeAll()
    }

    // MARK: - Enable / Disable Lifecycle

    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        CatSettings.shared.isEnabled = enabled
        if enabled {
            observePowerNotificationsIfNeeded()
            startHourlyTimerIfNeeded()
            activateOverlay()
            refreshActiveCatDisplayName()
            scheduleNextAmbientNameBubble(initialSoon: true)
            overlayWindow?.catView.showToast(text: "🐱 \(activeCatDisplayName) 已上岗陪打！")
        } else {
            deactivateOverlay()
        }
    }

    private func activateOverlay() {
        if overlayWindow == nil {
            let win = PetOverlayWindow()
            setupWindowCallbacks(win)
            overlayWindow = win
        }
        guard let win = overlayWindow else { return }

        if !CatSettings.shared.overrideSkinIris && CatSettings.shared.customSkin.isEmpty {
            let rec = CatSettings.shared.coatTheme.recommendedEyeTheme
            CatSettings.shared.eyeTheme = rec
            eyeTheme = rec
        }

        if !isEngineAttached {
            let engine = InputEngine.shared
            engine.onKeyDown = { [weak self] key in
                DispatchQueue.main.async {
                    guard let self, self.isEnabled else { return }
                    self.overlayWindow?.catView.physics.triggerKeyDown(key)
                    let now = CACurrentMediaTime()
                    if now - self.lastMetricsPublishTime >= 1.5 {
                        self.lastMetricsPublishTime = now
                        self.todayPhysicalKeys = engine.totalKeystrokesToday
                        self.currentKPM = engine.currentKPM
                    }
                    self.wakeToActive()
                }
            }
            engine.onKeyUp = { [weak self] key in
                DispatchQueue.main.async {
                    guard let self, self.isEnabled else { return }
                    self.overlayWindow?.catView.physics.triggerKeyUp(key)
                    self.wakeToActive()
                }
            }
            engine.onMouseClick = { [weak self] button, isDown in
                DispatchQueue.main.async {
                    guard let self, self.isEnabled else { return }
                    self.overlayWindow?.catView.physics.triggerMouseClick(button: button, isDown: isDown)
                    self.wakeToActive()
                }
            }
            engine.onStatusChanged = { [weak self] st in
                DispatchQueue.main.async {
                    self?.inputStatusText = st.rawValue
                    self?.inputNeedsPermission = st.needsAttention
                }
            }
            engine.start()
            inputStatusText = engine.status.rawValue
            inputNeedsPermission = engine.status.needsAttention
            isEngineAttached = true
        }

        win.applyWindowLevelAndBehavior()
        win.applyOBSMode()
        _ = win.ensureOnScreen(persist: true)
        if !(obsCaptureMode > 0 && obsHideDesktop) {
            win.alphaValue = 1.0
            win.orderFrontRegardless()
        }
        lastFrameTime = CACurrentMediaTime()
        wakeToActive(immediateRedraw: true)
    }

    private func deactivateOverlay() {
        configureRenderTimer(for: .paused)
        minuteTimer?.invalidate()
        minuteTimer = nil
        PetAudioBank.shared.stopAll()
        overlayWindow?.catView.physics.clackSim.handover.cancel()
        overlayWindow?.catView.physics.clearVirtualKeys()
        overlayWindow?.catView.physics.isDictationListening = false
        isHandoverRunning = false
        overlayWindow?.orderOut(nil)
        overlayWindow = nil
        CatRenderer.purgeVolatileCaches()
        if isEngineAttached {
            InputEngine.shared.flushStats()
            InputEngine.shared.stop()
            isEngineAttached = false
        }
    }

    private func setupWindowCallbacks(_ win: PetOverlayWindow) {
        let catView = win.catView
        let handover = catView.physics.clackSim.handover
        handover.onDuelStart = {
            PetAudioBank.shared.playHandoverDuelSound()
        }
        handover.onHandoverCompleted = { [weak self] newCoat, newCustomID, skinName in
            guard let self else { return }
            CatSettings.shared.coatTheme = newCoat
            CatSettings.shared.customSkin = newCustomID
            if !CatSettings.shared.overrideSkinIris && newCustomID.isEmpty {
                let rec = newCoat.recommendedEyeTheme
                CatSettings.shared.eyeTheme = rec
                self.eyeTheme = rec
            }
            self.coatTheme = newCoat
            self.customSkinID = newCustomID
            self.isHandoverRunning = false
            self.refreshActiveCatDisplayName()
            if let p = self.physics {
                p.bodySquash.velocity -= 1.5
                p.earTwitch.velocity += 4.2
            }
            let display = self.activeCatDisplayName
            if self.showOccasionalNameBubble {
                self.overlayWindow?.catView.showNameBubble(name: display, mood: "🐾")
                self.scheduleNextAmbientNameBubble()
            } else {
                self.overlayWindow?.catView.showToast(text: "🐾 换班完成：\(display) 接管键盘！")
            }
            self.overlayWindow?.catView.needsDisplay = true
        }

        catView.onRequestPermission = { [weak self] in
            self?.openInputMonitoringSettings()
        }
        catView.onUserInteraction = { [weak self] in
            guard let self else { return }
            self.petTouchCount = catView.physics.totalPetSessions
            self.flipHorizontal = CatSettings.shared.flipHorizontal
            self.rotationDeg = CatSettings.shared.rotationDeg
            self.wakeToActive()
        }
        catView.onScaleChanged = { [weak self] newScale in
            self?.scale = newScale
        }
        catView.onHeadPetMilestone = { [weak self] in
            guard let self, self.isEnabled, self.showOccasionalNameBubble else { return }
            self.overlayWindow?.catView.showNameBubble(name: self.activeCatDisplayName, mood: "💛")
            self.scheduleNextAmbientNameBubble()
            self.wakeToActive(immediateRedraw: true)
        }
        catView.onRightClickMenu = { [weak self] event in
            guard let self else { return }
            self.wakeToActive()
            let menu = self.buildContextMenu()
            NSMenu.popUpContextMenu(menu, with: event, for: catView)
        }
    }

    // MARK: - Dictation Session Hooks (Called by AppState & ContextInjector)

    public func notifyDictationStarted() {
        guard isEnabled, let p = physics else { return }
        cachedMusicPlaying = false
        musicAudioSustainedSince = 0
        p.isMusicPlaying = false
        p.isDictationListening = true
        wakeToActive(immediateRedraw: true)
    }

    public func notifyDictationFinished() {
        guard let p = physics else { return }
        p.isDictationListening = false
        wakeToActive(immediateRedraw: true)
    }

    // MARK: - Breed Selection & 10.58s Original Clack-Clack Forehead-Butting Shift Handover

    func selectBuiltInCoat(_ target: CatCoatTheme) {
        if coatTheme == target && !(physics?.isHandoverActive ?? false) { return }

        if isEnabled && enableHandoverAnimation, let p = physics {
            let nowMs = CACurrentMediaTime() * 1000.0
            p.clackSim.handover.startHandover(
                fromCoat: coatTheme,
                fromCustomID: "",
                fromSkin: nil,
                toCoat: target,
                toCustomID: "",
                toSkin: nil,
                nowMs: nowMs
            )
            isHandoverRunning = true
            wakeToActive(immediateRedraw: true)
        } else {
            p?.clackSim.handover.syncInstant(coat: target, customSkinID: "", skin: nil)
            CatSettings.shared.coatTheme = target
            let rec = target.recommendedEyeTheme
            CatSettings.shared.eyeTheme = rec
            eyeTheme = rec
            coatTheme = target
            isHandoverRunning = false
            refreshActiveCatDisplayName()
            if showOccasionalNameBubble {
                overlayWindow?.catView.showNameBubble(name: activeCatDisplayName, mood: "🐾")
            }
            wakeToActive(immediateRedraw: true)
        }
    }

    private var p: CatPhysics? { physics }

    /// Triggers a live 10.58s Original Clack-Clack Forehead-Butting Shift Handover immediately!
    public func playShiftHandoverDemo() {
        if !isEnabled {
            setEnabled(true)
        }
        guard let p = physics else { return }
        let nextCoat: CatCoatTheme = {
            switch coatTheme {
            case .classicBlack: return .siamese
            case .siamese:      return .orangeWhite
            case .orangeWhite:  return .classicBlack
            case .shorthair:    return .siamese
            }
        }()
        let nowMs = CACurrentMediaTime() * 1000.0
        let curSkin = customSkinID.isEmpty ? nil : CatSettings.shared.activeSkin
        p.clackSim.handover.startHandover(
            fromCoat: coatTheme,
            fromCustomID: customSkinID,
            fromSkin: curSkin,
            toCoat: nextCoat,
            toCustomID: "",
            toSkin: nil,
            nowMs: nowMs,
            force: true
        )
        isHandoverRunning = true
        wakeToActive(immediateRedraw: true)
    }

    public func playVoiceTypingDemo() {
        if !isEnabled {
            setEnabled(true)
        }
        PetVoiceBridge.shared.playDemoVoiceBurst()
    }

    public func testHourlyAnnouncement() {
        if !isEnabled {
            setEnabled(true)
        }
        let hour = Calendar.current.component(.hour, from: Date())
        showHourlyToast(hour: hour)
    }

    // MARK: - Complete Settings Mutators (KuroCat + Clack-Clack + TypeZero)

    public func setVisualStyle(_ style: PetVisualStyle) {
        visualStyle = style
        CatSettings.shared.visualStyle = style
        wakeToActive(immediateRedraw: true)
    }

    public func setScale(_ value: CGFloat) {
        let clamped = max(0.45, min(2.0, value))
        scale = clamped
        if let win = overlayWindow {
            win.applyScale(clamped)
        } else {
            CatSettings.shared.scale = clamped
        }
    }

    public func resetPosition() {
        overlayWindow?.resetPosition()
        overlayWindow?.catView.showToast(text: "📍 已归位至屏幕右下角")
    }

    public func resetPoseAndPosition() {
        setRotationDeg(0)
        setFlipHorizontal(false)
        setScale(0.92)
        resetPosition()
    }

    public func setFullClickThrough(_ value: Bool) {
        fullClickThrough = value
        CatSettings.shared.fullClickThrough = value
        overlayWindow?.catView.updateHoverAndClickThrough()
    }

    public func setFullScreenOverlay(_ value: Bool) {
        fullScreenOverlay = value
        CatSettings.shared.fullScreenOverlay = value
        overlayWindow?.applyWindowLevelAndBehavior()
    }

    public func setAutoHideFullscreen(_ value: Bool) {
        autoHideFullscreen = value
        CatSettings.shared.autoHideFullscreen = value
        if !value && hiddenByFullscreen {
            hiddenByFullscreen = false
            _ = overlayWindow?.ensureOnScreen(persist: false)
            overlayWindow?.alphaValue = 1.0
            if !(obsCaptureMode > 0 && obsHideDesktop) {
                overlayWindow?.orderFrontRegardless()
            }
            wakeToActive(immediateRedraw: true)
        }
    }

    public func setWhiteOutline(_ value: Bool) {
        whiteOutline = value
        CatSettings.shared.whiteOutline = value
        wakeToActive(immediateRedraw: true)
    }

    public func setFlipHorizontal(_ value: Bool) {
        flipHorizontal = value
        CatSettings.shared.flipHorizontal = value
        wakeToActive(immediateRedraw: true)
    }

    public func setRotationDeg(_ value: CGFloat) {
        var snapped = max(-180, min(180, value))
        for anchor in [-180.0, -90.0, 0.0, 90.0, 180.0] as [CGFloat] {
            if abs(snapped - anchor) < 3.5 {
                snapped = anchor
                break
            }
        }
        rotationDeg = snapped
        CatSettings.shared.rotationDeg = snapped
        wakeToActive(immediateRedraw: true)
    }

    func selectEyeTheme(_ theme: EyeColorTheme) {
        eyeTheme = theme
        overrideSkinIris = true
        CatSettings.shared.overrideSkinIris = true
        CatSettings.shared.eyeTheme = theme
        wakeToActive(immediateRedraw: true)
    }

    public func resetEyeToBreedDefault() {
        overrideSkinIris = false
        CatSettings.shared.overrideSkinIris = false
        let rec = coatTheme.recommendedEyeTheme
        eyeTheme = rec
        CatSettings.shared.eyeTheme = rec
        wakeToActive(immediateRedraw: true)
    }

    func selectKeyboardTheme(_ theme: KeyboardTheme) {
        keyboardTheme = theme
        CatSettings.shared.keyboardTheme = theme
        wakeToActive(immediateRedraw: true)
    }

    public func setKeyboardMarquee(_ value: Bool) {
        keyboardMarquee = value
        CatSettings.shared.keyboardMarquee = value
        wakeToActive(immediateRedraw: true)
    }

    func setMarqueeMode(_ mode: KeyboardMarqueeMode) {
        marqueeMode = mode
        CatSettings.shared.marqueeMode = mode
        wakeToActive(immediateRedraw: true)
    }

    public func setKeyboardKeyGlow(_ value: Bool) {
        keyboardKeyGlow = value
        CatSettings.shared.keyboardKeyGlow = value
        if !value {
            physics?.keyGlow.removeAll()
            physics?.kbSparkTimer = 0
        }
        wakeToActive(immediateRedraw: true)
    }

    public func setShowKeyLegends(_ value: Bool) {
        showKeyLegends = value
        CatSettings.shared.showKeyLegends = value
        wakeToActive(immediateRedraw: true)
    }

    public func setLevelKeyboard(_ value: Bool) {
        levelKeyboard = value
        CatSettings.shared.levelKeyboard = value
        wakeToActive(immediateRedraw: true)
    }

    public func setShowKeyBadges(_ value: Bool) {
        showKeyBadges = value
        CatSettings.shared.showKeyBadges = value
        if !value {
            physics?.floatingKeycaps.removeAll()
            physics?.clackSim.pose.bubbles.removeAll()
        }
        wakeToActive(immediateRedraw: true)
    }

    public func setShowMouseBadges(_ value: Bool) {
        showMouseBadges = value
        CatSettings.shared.showMouseBadges = value
        wakeToActive(immediateRedraw: true)
    }

    public func setEnableAnger(_ value: Bool) {
        enableAnger = value
        CatSettings.shared.enableAnger = value
        wakeToActive(immediateRedraw: true)
    }

    public func setEnableDragAnimation(_ value: Bool) {
        enableDragAnimation = value
        CatSettings.shared.enableDragAnimation = value
    }

    public func setPetInteraction(_ value: Bool) {
        petInteraction = value
        CatSettings.shared.petInteraction = value
    }

    public func setFootEasterEgg(_ value: Bool) {
        footEasterEgg = value
        CatSettings.shared.footEasterEgg = value
    }

    public func setTailEasterEgg(_ value: Bool) {
        tailEasterEgg = value
        CatSettings.shared.tailEasterEgg = value
    }

    public func setTypingLimbMode(_ mode: Int) {
        let clamped = max(0, min(3, mode))
        let f = (clamped == 0 || clamped == 1)
        let t = (clamped == 0 || clamped == 2)
        footEasterEgg = f
        tailEasterEgg = t
        CatSettings.shared.footEasterEgg = f
        CatSettings.shared.tailEasterEgg = t
    }

    public func setTabletMode(_ mode: Int) {
        let clamped = max(0, min(2, mode))
        tabletMode = clamped
        CatSettings.shared.tabletMode = clamped
        wakeToActive(immediateRedraw: true)
    }

    public func setAutoHeadphonesOnMusic(_ value: Bool) {
        autoHeadphonesOnMusic = value
        CatSettings.shared.autoHeadphonesOnMusic = value
        if !value {
            cachedMusicPlaying = false
            musicAudioSustainedSince = 0
            overlayWindow?.catView.physics.isMusicPlaying = false
        }
        wakeToActive(immediateRedraw: true)
    }

    public func setHourlyAnnouncement(_ value: Bool) {
        hourlyAnnouncement = value
        CatSettings.shared.hourlyAnnouncement = value
        if value {
            startHourlyTimerIfNeeded()
        }
    }

    public func setShowOccasionalNameBubble(_ value: Bool) {
        showOccasionalNameBubble = value
        CatSettings.shared.showOccasionalNameBubble = value
        if value {
            startHourlyTimerIfNeeded()
            scheduleNextAmbientNameBubble(initialSoon: true)
            triggerCatNameBubbleNow(mood: "🐾")
        }
    }

    public func setNameBubbleIntervalMinutes(_ minutes: Int) {
        let clamped = max(1, min(15, minutes))
        nameBubbleIntervalMinutes = clamped
        CatSettings.shared.nameBubbleIntervalMinutes = clamped
        scheduleNextAmbientNameBubble()
    }

    public func refreshActiveCatDisplayName() {
        activeCatDisplayName = CatSettings.shared.activeCatDisplayName
    }

    public func triggerCatNameBubbleNow(mood: String? = nil) {
        if !isEnabled {
            setEnabled(true)
        }
        refreshActiveCatDisplayName()
        overlayWindow?.catView.showNameBubble(name: activeCatDisplayName, mood: mood ?? "🐾")
        scheduleNextAmbientNameBubble()
        wakeToActive(immediateRedraw: true)
    }

    private func scheduleNextAmbientNameBubble(initialSoon: Bool = false) {
        let baseSec = initialSoon
            ? 45.0
            : Double(max(1, nameBubbleIntervalMinutes)) * 60.0
        let jitter = Double.random(in: 0.74...1.26)
        nextAmbientNameBubbleTime = CACurrentMediaTime() + baseSec * jitter
    }

    public func setPauseInputSync(_ value: Bool) {
        pauseInputSync = value
        CatSettings.shared.pauseInputSync = value
        if value {
            PetAudioBank.shared.stopAll()
            physics?.clearVirtualKeys()
            physics?.clackSim.clearAllInputs()
            physics?.keyGlow.removeAll()
        }
        wakeToActive(immediateRedraw: true)
    }

    public func setPrivacyMode(_ value: Bool) {
        privacyMode = value
        CatSettings.shared.privacyMode = value
        if value {
            PetAudioBank.shared.stopAll()
            physics?.floatingKeycaps.removeAll()
            physics?.keyGlow.removeAll()
            physics?.clackSim.clearAllInputs()
        }
        wakeToActive(immediateRedraw: true)
    }

    public func setReducedMotion(_ value: Bool) {
        reducedMotion = value
        CatSettings.shared.reducedMotion = value
        wakeToActive(immediateRedraw: true)
    }

    public func setOBSCaptureMode(_ mode: Int) {
        let clamped = max(0, min(2, mode))
        obsCaptureMode = clamped
        CatSettings.shared.obsCaptureMode = clamped
        if clamped == 0 {
            obsHideDesktop = false
            CatSettings.shared.obsHideDesktop = false
        }
        overlayWindow?.applyOBSMode()
        wakeToActive(immediateRedraw: true)
    }

    public func setOBSHideDesktop(_ value: Bool) {
        obsHideDesktop = value
        CatSettings.shared.obsHideDesktop = value
        overlayWindow?.applyOBSMode()
        wakeToActive(immediateRedraw: true)
    }

    public func setEnableVoiceTyping(_ value: Bool) {
        enableVoiceTyping = value
        CatSettings.shared.enableVoiceTyping = value
    }

    public func setVoiceBadgeMode(_ mode: PetVoiceBadgeMode) {
        voiceBadgeMode = mode
        CatSettings.shared.voiceBadgeMode = mode
    }

    public func setEnableHandoverAnimation(_ value: Bool) {
        enableHandoverAnimation = value
        CatSettings.shared.enableHandoverAnimation = value
    }

    public func setEnableHandoverSound(_ value: Bool) {
        enableHandoverSound = value
        CatSettings.shared.enableHandoverSound = value
        if !value {
            PetAudioBank.shared.stopAll()
        }
    }

    public func setDuelVoiceStyle(_ style: PetDuelVoiceStyle) {
        duelVoiceStyle = style
        CatSettings.shared.duelVoiceStyle = style
    }

    public func setDuelVolume(_ volume: Int) {
        let clamped = max(0, min(100, volume))
        duelVolume = clamped
        CatSettings.shared.duelVolume = clamped
    }

    public func previewDuelVoice() {
        PetAudioBank.shared.previewDuelVoice(duelVoiceStyle, volume: duelVolume)
    }

    public func setKeyboardSound(_ value: Bool) {
        keyboardSound = value
        CatSettings.shared.keyboardSound = value
        if !value {
            PetAudioBank.shared.stopAll()
        }
    }

    public func setVoiceTypingSound(_ value: Bool) {
        voiceTypingSound = value
        CatSettings.shared.voiceTypingSound = value
    }

    public func setKeyboardTone(_ tone: PetKeyboardTone) {
        keyboardTone = tone
        CatSettings.shared.keyboardTone = tone
        PetAudioBank.shared.previewKeyboardTone(tone, volume: keyboardVolume)
    }

    public func setKeyboardVolume(_ volume: Int) {
        let clamped = max(0, min(100, volume))
        keyboardVolume = clamped
        CatSettings.shared.keyboardVolume = clamped
    }

    public func previewKeyboardTone() {
        PetAudioBank.shared.previewKeyboardTone(keyboardTone, volume: keyboardVolume)
    }

    public func setMouseSound(_ value: Bool) {
        mouseSound = value
        CatSettings.shared.mouseSound = value
    }

    public func setMouseTone(_ tone: PetMouseTone) {
        mouseTone = tone
        CatSettings.shared.mouseTone = tone
        PetAudioBank.shared.previewMouseTone(tone, volume: mouseVolume)
    }

    public func setMouseVolume(_ volume: Int) {
        let clamped = max(0, min(100, volume))
        mouseVolume = clamped
        CatSettings.shared.mouseVolume = clamped
    }

    public func previewMouseTone() {
        PetAudioBank.shared.previewMouseTone(mouseTone, volume: mouseVolume)
    }

    public func openInputMonitoringSettings() {
        InputEngine.shared.requestPermissionsAndOpenSettings()
    }

    // MARK: - Minimal Right-Click Context Menu (4 Built-In Cats · Handover · Toggle)

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu(title: "TypeZero 桌面搭子")

        let header = NSMenuItem(
            title: "🐱 \(activeCatDisplayName) · 今日敲键 \(InputEngine.shared.totalKeystrokesToday + todayVoiceKeys)",
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)

        if inputNeedsPermission {
            let permItem = NSMenuItem(title: "🔑 开启「输入监控」权限…", action: #selector(handleOpenInputSettings), keyEquivalent: "")
            permItem.target = self
            menu.addItem(permItem)
        }
        menu.addItem(.separator())

        let breedSub = NSMenu()
        for coat in CatCoatTheme.allCases {
            let title = coat == .orangeWhite ? "橘白猫 · 黄粽子" : coat.shortTitle
            let item = NSMenuItem(title: title, action: #selector(handleCoatMenuPick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = coat.rawValue
            item.state = (coatTheme == coat) ? .on : .off
            breedSub.addItem(item)
        }
        let breedParent = NSMenuItem(title: "🐱 切换猫咪换班", action: nil, keyEquivalent: "")
        breedParent.submenu = breedSub
        menu.addItem(breedParent)

        let demoItem = NSMenuItem(title: "🎬 立即演示「顶额头换班」", action: #selector(handleDemoHandoverAction), keyEquivalent: "")
        demoItem.target = self
        menu.addItem(demoItem)

        menu.addItem(.separator())

        let clickThroughItem = NSMenuItem(title: "👻 鼠标穿透（按住 ⌥ 可拖动）", action: #selector(handleToggleClickThrough), keyEquivalent: "")
        clickThroughItem.target = self
        clickThroughItem.state = fullClickThrough ? .on : .off
        menu.addItem(clickThroughItem)

        let resetPosItem = NSMenuItem(title: "📍 重置到屏幕右下角", action: #selector(handleResetPositionAction), keyEquivalent: "")
        resetPosItem.target = self
        menu.addItem(resetPosItem)

        let openPanelItem = NSMenuItem(title: "⚙️ 打开「桌面搭子」设置…", action: #selector(handleOpenSettingsAction), keyEquivalent: ",")
        openPanelItem.target = self
        menu.addItem(openPanelItem)

        menu.addItem(.separator())

        let hideItem = NSMenuItem(title: "关闭桌面搭子", action: #selector(handleDisablePetAction), keyEquivalent: "")
        hideItem.target = self
        menu.addItem(hideItem)

        return menu
    }

    @objc private func handleOpenInputSettings() { openInputMonitoringSettings() }
    @objc private func handleCoatMenuPick(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let coat = CatCoatTheme(rawValue: raw) else { return }
        selectBuiltInCoat(coat)
    }
    @objc private func handleDemoHandoverAction() { playShiftHandoverDemo() }
    @objc private func handleToggleClickThrough() { setFullClickThrough(!fullClickThrough) }
    @objc private func handleResetPositionAction() { resetPosition() }
    @objc private func handleOpenSettingsAction() { onOpenPetSettingsTab?() }
    @objc private func handleDisablePetAction() { setEnabled(false) }

    // MARK: - Hourly Toast Timer (Inherited from KuroCat)

    private func startHourlyTimerIfNeeded() {
        guard minuteTimer == nil else { return }
        let t = Timer(timeInterval: 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkPeriodicPetMoments()
            }
        }
        t.tolerance = 3.0
        RunLoop.main.add(t, forMode: .common)
        minuteTimer = t
    }

    private func checkPeriodicPetMoments() {
        if isEnabled, !screensAsleep, let win = overlayWindow, !win.catView.isDraggingOrResizing {
            if win.ensureOnScreen(persist: true) {
                reconcileOverlayGeometryAndVisibility(persist: false)
            }
        }
        checkHourlyAnnouncement()
        checkAmbientNameBubble()
    }

    private func checkAmbientNameBubble() {
        guard isEnabled, showOccasionalNameBubble, !hiddenByFullscreen, !screensAsleep else { return }
        guard let view = overlayWindow?.catView else { return }
        let now = CACurrentMediaTime()
        guard now >= nextAmbientNameBubbleTime else { return }
        scheduleNextAmbientNameBubble()
        guard !view.toastActive, !view.nameBubbleActive, !view.physics.isHandoverActive, view.physics.scruffDrag.value < 0.15 else {
            return
        }
        refreshActiveCatDisplayName()
        view.showNameBubble(name: activeCatDisplayName)
        wakeToActive(immediateRedraw: true)
    }

    private func checkHourlyAnnouncement() {
        guard isEnabled, hourlyAnnouncement else { return }
        let cal = Calendar.current
        let now = Date()
        let hour = cal.component(.hour, from: now)
        let minute = cal.component(.minute, from: now)
        if minute == 0 && hour != lastAnnouncedHour {
            lastAnnouncedHour = hour
            showHourlyToast(hour: hour)
        }
    }

    private func showHourlyToast(hour: Int) {
        let period: String
        let displayHour: Int
        if hour == 0 {
            period = "凌晨"; displayHour = 12
        } else if hour < 6 {
            period = "凌晨"; displayHour = hour
        } else if hour == 12 {
            period = "中午"; displayHour = 12
        } else if hour < 12 {
            period = "上午"; displayHour = hour
        } else {
            period = hour < 18 ? "下午" : "晚上"
            displayHour = hour - 12
        }
        overlayWindow?.catView.showToast(text: "🕐 \(period) \(displayHour) 点整")
        wakeToActive(immediateRedraw: true)
    }

    // MARK: - Adaptive 60/30/15 FPS Render Loop, Fullscreen Auto-Hide & Headphones

    func wakeToActive(immediateRedraw: Bool = false) {
        guard isEnabled, !screensAsleep else { return }
        if !hiddenByFullscreen && renderCadence != .active {
            configureRenderTimer(for: .active)
        }
        if immediateRedraw, !hiddenByFullscreen {
            overlayWindow?.catView.needsDisplay = true
        }
    }

    private func configureRenderTimer(for cadence: RenderCadence) {
        guard cadence != renderCadence || (cadence != .paused && renderTimer == nil) else { return }
        renderTimer?.invalidate()
        renderTimer = nil
        renderCadence = cadence
        guard cadence != .paused else { return }
        let timer = Timer(timeInterval: cadence.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.renderTick()
            }
        }
        timer.tolerance = cadence.tolerance
        RunLoop.main.add(timer, forMode: .common)
        renderTimer = timer
    }

    private func observePowerNotificationsIfNeeded() {
        guard workspaceObservers.isEmpty && defaultCenterObservers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.screensAsleep = true
                    self?.configureRenderTimer(for: .paused)
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.screensAsleep = false
                    self.lastFrameTime = CACurrentMediaTime()
                    self.handleScreenParametersChanged()
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.screensAsleep = true
                    self?.configureRenderTimer(for: .paused)
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.screensAsleep = false
                    self.lastFrameTime = CACurrentMediaTime()
                    self.handleScreenParametersChanged()
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isEnabled, !self.hiddenByFullscreen else { return }
                    _ = self.overlayWindow?.ensureOnScreen(persist: false)
                    if !(self.obsCaptureMode > 0 && self.obsHideDesktop) {
                        self.overlayWindow?.alphaValue = 1.0
                        if self.fullScreenOverlay {
                            self.overlayWindow?.orderFrontRegardless()
                        }
                    }
                }
            }
        )
        defaultCenterObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.handleScreenParametersChanged()
                }
            }
        )
    }

    private func handleScreenParametersChanged() {
        guard isEnabled else { return }
        reconcileOverlayGeometryAndVisibility(persist: true)
        pendingScreenRecheckWork?.cancel()
        // macOS often settles Dock/menu-bar visibleFrame 150-300ms after display unplug/replug.
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.isEnabled, !self.screensAsleep else { return }
                self.reconcileOverlayGeometryAndVisibility(persist: true)
            }
        }
        pendingScreenRecheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func reconcileOverlayGeometryAndVisibility(persist: Bool) {
        guard let win = overlayWindow else { return }
        _ = win.ensureOnScreen(persist: persist)
        win.applyWindowLevelAndBehavior()
        if !hiddenByFullscreen && !(obsCaptureMode > 0 && obsHideDesktop) {
            win.alphaValue = 1.0
            win.orderFrontRegardless()
        }
        wakeToActive(immediateRedraw: true)
    }

    private func updateFullscreenAutoHide(now: CFTimeInterval) -> Bool {
        let obsBg = (obsCaptureMode > 0 && obsHideDesktop)
        if !autoHideFullscreen || obsBg {
            if hiddenByFullscreen {
                hiddenByFullscreen = false
                overlayWindow?.alphaValue = 1.0
                lastFrameTime = now
                overlayWindow?.catView.needsDisplay = true
            }
            return false
        }
        if now - lastFullscreenCheckTime <= 0.6 || fullscreenCheckInFlight {
            return hiddenByFullscreen
        }
        lastFullscreenCheckTime = now
        fullscreenCheckInFlight = true
        fullscreenCheckQueue.async { [weak self] in
            let fs = Self.isOtherAppFullscreen()
            Task { @MainActor in
                guard let self else { return }
                self.fullscreenCheckInFlight = false
                let obsNow = (self.obsCaptureMode > 0 && self.obsHideDesktop)
                guard self.autoHideFullscreen && !obsNow else { return }
                if fs != self.hiddenByFullscreen {
                    self.hiddenByFullscreen = fs
                    self.overlayWindow?.alphaValue = fs ? 0.0 : 1.0
                    if fs {
                        self.overlayWindow?.ignoresMouseEvents = true
                    } else {
                        _ = self.overlayWindow?.ensureOnScreen(persist: false)
                        self.overlayWindow?.orderFrontRegardless()
                        self.lastFrameTime = CACurrentMediaTime()
                        self.overlayWindow?.catView.needsDisplay = true
                    }
                }
            }
        }
        return hiddenByFullscreen
    }

    nonisolated private static func isOtherAppFullscreen() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              front.bundleIdentifier != "com.apple.finder" else {
            return false
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let pid = front.processIdentifier
        for w in list {
            guard let ownerPID = w[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid,
                  let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                  let boundsDict = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { continue }
            for screen in NSScreen.screens {
                if rect.width >= screen.frame.width - 2 && rect.height >= screen.frame.height - 2 {
                    return true
                }
            }
        }
        return false
    }

    private func renderTick() {
        guard isEnabled, !screensAsleep, let overlayWindow else {
            configureRenderTimer(for: .paused)
            return
        }
        let now = CACurrentMediaTime()
        if updateFullscreenAutoHide(now: now) {
            configureRenderTimer(for: .fullscreenHidden)
            return
        }
        pollMusicStateIfNeeded(now: now)

        let dt = CGFloat(now - lastFrameTime)
        lastFrameTime = now

        let view = overlayWindow.catView
        let physics = view.physics
        let input = InputEngine.shared
        let windowFrame = overlayWindow.frame
        let physicsFrame = overlayWindow.physicsFrameInScreen
        let previousMouseMoveTime = input.lastMouseMoveTime
        let wasBlinking = physics.isBlinking
        let wasYawning = physics.isYawning
        let wasToastActive = view.toastActive
        let wasNameBubbleActive = view.nameBubbleActive

        view.updateHoverAndClickThrough()
        physics.step(dt: dt, windowFrameInScreen: physicsFrame)
        view.tickToast(dt: dt)
        view.tickNameBubble(dt: dt)

        if now - lastMetricsPublishTime >= 1.5 {
            let curKPM = input.currentKPM
            if currentKPM != curKPM {
                currentKPM = curKPM
            }
            let curPhys = input.totalKeystrokesToday
            if todayPhysicalKeys != curPhys {
                todayPhysicalKeys = curPhys
            }
            lastMetricsPublishTime = now
        }
        if isHandoverRunning != physics.isHandoverActive {
            isHandoverRunning = physics.isHandoverActive
        }

        let lastDirectInput = pauseInputSync ? physics.lastVirtualKeyTime : max(input.lastKeyActivityTime, max(input.lastMouseClickTime, physics.lastVirtualKeyTime))
        let mouseMoving = !pauseInputSync && (now - input.lastMouseMoveTime < 0.12)
        let mouseStartedMoving = mouseMoving && now - previousMouseMoveTime >= 0.12
        let mouseNearPet = mouseMoving && windowFrame.insetBy(dx: -24, dy: -24).contains(input.lastMouseLocation)
        let isAsleep = physics.sleepiness >= 0.95
        let hasActiveSparkles = physics.sparkles.contains { !$0.isSleepZ }
        let hasMotion = physics.isHandoverActive
            || physics.isDictationListening
            || !physics.virtualActiveKeys.isEmpty
            || hasActiveSparkles || !physics.floatingKeycaps.isEmpty
            || !physics.keyGlow.isEmpty
            || physics.kbSparkTimer > 0.005
            || physics.petHeadIntensity > 0.02 || physics.petBodyIntensity > 0.02
            || physics.huntIntensity.value > 0.02
            || physics.scruffDrag.value > 0.02 || physics.isChangingLie
            || abs(physics.scruffSwing.value) > 0.01 || abs(physics.scruffSwingY.value) > 0.01
            || abs(physics.scruffTailSwing.value) > 0.01
            || abs(physics.kbImpactY.value) > 0.01 || abs(physics.kbImpactTilt.value) > 0.01
            || physics.angerIntensity.value > 0.02 || physics.dizzyIntensity.value > 0.02
            || physics.scruffDizzyIntensity.value > 0.02 || physics.mousePressMiddle.value > 0.02
            || wasYawning || physics.isYawning
            || (!isAsleep && (wasBlinking || physics.isBlinking))

        let isActive = now - lastDirectInput < 0.8 || (!pauseInputSync && !input.activeKeys.isEmpty)
            || mouseStartedMoving || mouseNearPet
            || (!pauseInputSync && (input.leftMouseDown || input.rightMouseDown || input.otherMouseDown))
            || view.isDraggingOrResizing || hasMotion
            || wasToastActive || view.toastActive
            || wasNameBubbleActive || view.nameBubbleActive

        let desiredCadence: RenderCadence = isActive ? .active : (isAsleep ? .asleep : .idle)
        if desiredCadence != renderCadence {
            if desiredCadence == .asleep {
                CatRenderer.purgeVolatileCaches()
            }
            configureRenderTimer(for: desiredCadence)
        }
        if isActive || view.poseNeedsDisplay() {
            view.needsDisplay = true
        }
    }

    // MARK: - CoreAudio Sustained Output Detection (Headphones Easter Egg)

    private func pollMusicStateIfNeeded(now: CFTimeInterval) {
        guard CatSettings.shared.autoHeadphonesOnMusic,
              overlayWindow?.catView.physics.isDictationListening != true else {
            if cachedMusicPlaying {
                cachedMusicPlaying = false
                musicAudioSustainedSince = 0
                overlayWindow?.catView.physics.isMusicPlaying = false
            }
            return
        }
        if now - lastMusicCheckTime < 1.0 { return }
        lastMusicCheckTime = now

        let ownSoundActive = PetAudioBank.shared.isRecentlyPlayingOwnSound
        musicCheckQueue.async { [weak self] in
            let audioRunning = Self.isAnyAudioOutputRunning()
            Task { @MainActor in
                guard let self else { return }
                let playing: Bool
                if audioRunning {
                    if !self.cachedMusicPlaying && ownSoundActive {
                        // Ignore our own short typing clicks / duel meow so they don't falsely trigger headphones
                        playing = false
                    } else {
                        if self.musicAudioSustainedSince == 0 {
                            self.musicAudioSustainedSince = now
                        }
                        playing = (now - self.musicAudioSustainedSince) >= 1.5
                    }
                } else {
                    self.musicAudioSustainedSince = 0
                    playing = false
                }
                self.cachedMusicPlaying = playing
                self.overlayWindow?.catView.physics.isMusicPlaying = playing
            }
        }
    }

    nonisolated private static func isAnyAudioOutputRunning() -> Bool {
        func deviceHasOutputAndRunning(_ devID: AudioDeviceID) -> Bool {
            var sSize: UInt32 = 0
            var sAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyDataSize(devID, &sAddr, 0, nil, &sSize) == noErr, sSize > 0 else {
                return false
            }
            let buf = UnsafeMutableRawPointer.allocate(
                byteCount: Int(sSize),
                alignment: MemoryLayout<AudioBufferList>.alignment
            )
            defer { buf.deallocate() }
            var outChannels: UInt32 = 0
            if AudioObjectGetPropertyData(devID, &sAddr, 0, nil, &sSize, buf) == noErr {
                let abl = UnsafeMutableAudioBufferListPointer(buf.assumingMemoryBound(to: AudioBufferList.self))
                for b in abl { outChannels += b.mNumberChannels }
            }
            guard outChannels > 0 else { return false }

            var running: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(devID, &runAddr, 0, nil, &runSize, &running) == noErr else {
                return false
            }
            return running != 0
        }

        var propSize: UInt32 = 0
        var listAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &propSize) == noErr,
           propSize >= UInt32(MemoryLayout<AudioDeviceID>.size) {
            let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
            var devices = [AudioDeviceID](repeating: AudioDeviceID(kAudioObjectUnknown), count: count)
            if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &listAddr, 0, nil, &propSize, &devices) == noErr {
                for dev in devices where dev != kAudioObjectUnknown {
                    if deviceHasOutputAndRunning(dev) { return true }
                }
                return false
            }
        }
        return false
    }
}
