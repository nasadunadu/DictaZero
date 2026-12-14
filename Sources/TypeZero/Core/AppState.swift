import Foundation
import SwiftUI
import AppKit
import Combine
import Carbon.HIToolbox

public enum ShortcutCaptureTarget: Equatable, Sendable {
    case dictate
    case translate
}

@MainActor
public final class AppState: ObservableObject {
    @Published public var phase: PipelinePhase = .idle {
        didSet {
            pillController.updateForPhase(phase)
        }
    }
    @Published public var audioLevel: Float = 0.08
    @Published public var history: [DictationRecord] = []
    @Published public var llmConfig: LLMConfig = .default {
        didSet {
            syncASREngineConfig()
            if oldValue.asrProvider != llmConfig.asrProvider
                || oldValue.openAIASRBaseURL != llmConfig.openAIASRBaseURL {
                lastOpenAIASRProbeSummary = ""
                asrEngine.prewarmCloudSocketIfReady()
            }
            if oldValue.speechLocale != llmConfig.speechLocale {
                asrEngine.reloadSenseVoiceModelAsync()
            }
            if oldValue.selectedProvider != llmConfig.selectedProvider {
                apiKeyInput = KeychainHelper.loadAPIKey(for: llmConfig.selectedProvider)
                lastBenchmarkSummary = ""
                polishEngine.prewarmConnection(baseURL: llmConfig.baseURL, apiKey: apiKeyInput)
            }
            if oldValue.showInDock != llmConfig.showInDock {
                applyDockVisibilityPolicy()
            }
            if oldValue.enableTranslationHotkey != llmConfig.enableTranslationHotkey {
                hotkeyMonitor.translateEnabled = llmConfig.enableTranslationHotkey
            }
            if oldValue.preferredMicDeviceUID != llmConfig.preferredMicDeviceUID {
                syncASREngineConfig()
            }
            if oldValue.appLanguage != llmConfig.appLanguage {
                syncLocalizationFromConfig()
            }
            saveConfig()
        }
    }
    @Published public var selectedTab: SidebarTab = .home
    @Published public var selectedSettingsTab: SettingsSectionTab = .general
    @Published public var enginePanelTargetMode: EnginePanelMode? = nil
    @Published public var triggerKey: TriggerKeyOption = .fnKey {
        didSet {
            hotkeyMonitor.triggerOption = triggerKey
            UserDefaults.standard.set(triggerKey.rawValue, forKey: "tz_trigger_key")
        }
    }
    @Published public var customHotkey: CustomHotkeySpec = .default {
        didSet {
            hotkeyMonitor.customSpec = customHotkey
            if let encoded = try? JSONEncoder().encode(customHotkey) {
                UserDefaults.standard.set(encoded, forKey: "tz_custom_hotkey_spec")
            }
        }
    }
    @Published public var translateTriggerKey: TriggerKeyOption = .rightOption {
        didSet {
            hotkeyMonitor.translateTriggerOption = translateTriggerKey
            UserDefaults.standard.set(translateTriggerKey.rawValue, forKey: "tz_translate_trigger_key")
        }
    }
    @Published public var translateCustomHotkey: CustomHotkeySpec = CustomHotkeySpec(keyCode: 17, carbonModifiers: UInt32(optionKey), label: "⌥ + T") {
        didSet {
            hotkeyMonitor.translateCustomSpec = translateCustomHotkey
            if let encoded = try? JSONEncoder().encode(translateCustomHotkey) {
                UserDefaults.standard.set(encoded, forKey: "tz_translate_custom_hotkey_spec")
            }
        }
    }
    @Published public var recordingShortcutTarget: ShortcutCaptureTarget? = nil
    public var isRecordingShortcut: Bool { recordingShortcutTarget == .dictate }
    public var isRecordingTranslateShortcut: Bool { recordingShortcutTarget == .translate }
    @Published public var liveTranslationSourceDraft: String = ""
    @Published public var liveTranslationSourceCorrected: Bool = false
    @Published public var availableInputDevices: [AudioInputDevice] = []
    @Published public var isMicTesting: Bool = false
    @Published public var micTestLevel: Float = 0.0
    @Published public var triggerBehavior: TriggerBehavior = .tapToggle {
        didSet {
            hotkeyMonitor.behavior = triggerBehavior
            UserDefaults.standard.set(triggerBehavior.rawValue, forKey: "tz_trigger_behavior")
        }
    }
    @Published public var apiKeyInput: String = ""
    @Published public var volcSpeechKeyInput: String = ""
    @Published public var doubaoVoucherInput: String = ""
    @Published public var openAIASRKeyInput: String = ""
    @Published public var savedProviderKeyFlags: [LLMProviderOption: Bool] = [:]
    @Published public var micAuthorized: Bool = false
    @Published public var speechAuthorized: Bool = false
    @Published public var accessibilityGranted: Bool = false
    @Published public var senseVoiceLoaded: Bool = false
    @Published public var senseVoiceFullFP32: Bool = false
    @Published public var statusBanner: String = ""
    @Published public var sandboxText: String = ""
    @Published public var stylePreviewInput: String = ""
    @Published public var stylePreviewAutoRunTick: Int = 0
    @Published public var isRecordingStylePreviewVoice: Bool = false
    @Published public var isBenchmarkingLLM: Bool = false
    @Published public var lastBenchmarkSummary: String = ""
    @Published public var isProbingSeedASR: Bool = false
    @Published public var lastSeedASRProbeSummary: String = ""
    @Published public var isProbingOpenAIASR: Bool = false
    @Published public var lastOpenAIASRProbeSummary: String = ""
    @Published public var activatingASRProvider: ASRProviderOption? = nil
    @Published public var asrActivationErrors: [ASRProviderOption: String] = [:]
    @Published public var activatingLLMProvider: LLMProviderOption? = nil
    @Published public var llmActivationErrors: [LLMProviderOption: String] = [:]
    @Published public var llmProviderBenchmarkSummaries: [LLMProviderOption: String] = [:]
    @Published public var showOnboardingSheet: Bool = false
    @Published public var showTrialExhaustedSheet: Bool = false
    @Published public var lowTrialBannerDismissed: Bool = false
    @Published public var isDownloadingOfflineModel: Bool = false
    @Published public var offlineDownloadProgress: Double = 0.0
    @Published public var offlineDownloadStatusText: String = ""

    // TypeZero Cloud Auth & Official Free Trial + Doubao ASR Voucher
    @Published public var cloudUser: CloudUserProfile? = nil
    @Published public var cloudCapabilities: CloudCapabilities? = nil
    @Published public var voucherProfile: CloudVoucherProfile? = nil
    @Published public var cloudEmailInput: String = ""
    @Published public var cloudCodeInput: String = ""
    @Published public var cloudCodeSent: Bool = false
    @Published public var isCloudAuthBusy: Bool = false
    @Published public var cloudAuthMessage: String = ""
    @Published public var vipRedeemCodeInput: String = ""
    @Published public var isRedeemingVipCode: Bool = false
    @Published public var vipRedeemFeedback: String = ""
    @Published public var vipRedeemIsError: Bool = false
    @Published public var vipApplicationNotice: VipApplicationNotice? = nil
    var vipApplicationPollTask: Task<Void, Never>? = nil

    public var hasOwnVolcSpeechKey: Bool {
        !volcSpeechKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var hasDoubaoVoucher: Bool {
        CloudAuthClient.isVoucherCode(doubaoVoucherInput)
    }

    public var isDoubaoVoucherExhaustedOrRevoked: Bool {
        guard let vp = voucherProfile else { return false }
        return vp.exhausted || vp.revoked
    }

    public var hasAnyVolcSpeechCredential: Bool {
        hasOwnVolcSpeechKey || hasDoubaoVoucher
    }

    /// Priority rule:
    /// - If an active (non-exhausted, non-revoked) voucher exists, consume the gifted voucher quota first.
    /// - Once the voucher is exhausted/revoked (or removed), seamlessly auto-switch to the user's own Doubao API Key.
    public var effectiveDoubaoSpeechCredential: String {
        let own = volcSpeechKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let voucher = CloudAuthClient.isVoucherCode(doubaoVoucherInput)
            ? CloudAuthClient.normalizedVoucherCode(doubaoVoucherInput)
            : ""
        if !voucher.isEmpty && !isDoubaoVoucherExhaustedOrRevoked {
            return voucher
        }
        if !own.isEmpty {
            return own
        }
        return voucher
    }

    public var isUsingDoubaoVoucher: Bool {
        CloudAuthClient.isVoucherCode(effectiveDoubaoSpeechCredential)
    }

    // In-App Auto-Update
    @Published public var availableUpdate: AppVersionManifest? = nil
    @Published public var isCheckingForUpdate: Bool = false
    @Published public var isInstallingUpdate: Bool = false
    @Published public var updateDownloadProgress: Double = 0.0
    @Published public var updateStatusText: String = ""
    @Published public var skippedUpdateVersion: String = UserDefaults.standard.string(forKey: "tz_skipped_update_version") ?? ""
    private var updateCheckTimer: Timer? = nil

    public var currentAppVersion: String {
        AppUpdater.currentAppVersion
    }

    public var shouldShowUpdateBanner: Bool {
        guard let upd = availableUpdate else { return false }
        return isInstallingUpdate || upd.version != skippedUpdateVersion
    }

    public var activeCloudTrial: CloudTrialSummary? {
        cloudUser?.effectiveTrial
    }

    public var isOfficialCloudTrialActive: Bool {
        guard llmConfig.useOfficialCloudTrial else { return false }
        let token = KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return false }
        if let u = cloudUser {
            return !u.isBanned && u.effectiveTrial.isUsable
        }
        return true
    }

    public var isCloudTrialLow: Bool {
        isOfficialCloudTrialActive && (activeCloudTrial?.isLow == true)
    }

    public var isCloudTrialEnded: Bool {
        guard let u = cloudUser else { return false }
        return !u.isBanned && u.effectiveTrial.isEnded
    }

    /// True if user has already configured a personal BYOK speech credential (for zero-interruption failover).
    public var hasPersonalBYOKASRReady: Bool {
        hasOwnVolcSpeechKey
            || (hasDoubaoVoucher && !isDoubaoVoucherExhaustedOrRevoked)
            || hasEffectiveOpenAIASRKey
    }

    /// True if any dictation engine (official cloud, personal BYOK, or ready offline pack) can serve speech now.
    public var hasAnyEngineReady: Bool {
        isOfficialCloudTrialActive
            || hasPersonalBYOKASRReady
            || (llmConfig.asrProvider == .localSenseVoice && senseVoiceLoaded)
    }

    /// Estimated typing hours saved assuming 3,600 dictated characters ≈ 1 net hour saved vs manual keyboard typing.
    public var estimatedTimeSavedHours: Double {
        Double(totalCharactersDictated) / 3600.0
    }

    public let lexiconStore: PersonalLexiconStore
    public let habitStore: HabitProfileStore
    public let liveContextHarvester = LiveContextHarvester()
    public let micDeviceManager = AudioInputDeviceManager()
    let asrEngine = StreamingASREngine()
    let polishEngine = PolishEngine()
    let hotkeyMonitor = HotkeyMonitor()
    private let pillController = FloatingPillController()
    private let modelDownloader = OfflineModelDownloader()
    let audioDucker = SystemAudioDucker()
    var testHooks: DictationSessionTestHooks? = nil
    private var micCancellables: Set<AnyCancellable> = []
    var idleResetTask: Task<Void, Never>? = nil

    var activeContext: ActiveScreenContext = .empty
    var activeMode: DictationMode = .dictate
    var isSessionActive: Bool = false
    var isFinalizingSession: Bool = false
    var activeDictationASRToken: UInt64 = 0
    var cloudASRFailoverGate = CloudASRFailoverGate(threshold: 3)
    var isShowingCloudASRFailoverBanner: Bool = false
    var lastSyncedASREngineFingerprint: String = ""
    var userSubmittedViaEnter: Bool = false
    final class WeakTextViewBox {
        weak var textView: NSTextView?
        init(_ textView: NSTextView) {
            self.textView = textView
        }
    }

    enum OwnAppDictationRoute {
        case homeSandbox
        case focusedTextView(weakRef: WeakTextViewBox)
        case stylePreviewRaw(replaceAll: Bool, weakRef: WeakTextViewBox?)
    }

    var liveInputSession: LiveInputSession? = nil
    var activeSessionDialogCtxChars: Int = 0
    var activeSessionPrevGapSec: Int = -1
    var activeSessionSameAppAsPrev: Bool = false
    var sandboxBaseBeforeSession: String = ""
    var stylePreviewBaseBeforeSession: String = ""
    var lastOwnAppPetTypedText: String = ""
    var isTypingInsideOwnApp: Bool = false
    var pendingStylePreviewVoiceCapture: Bool = false
    var ownAppRoute: OwnAppDictationRoute = .homeSandbox
    var ownAppInsertOriginUTF16: Int = 0
    var ownAppInjectedLenUTF16: Int = 0
    private var permissionPollTimer: Timer? = nil
    private var workspaceActivateObserver: NSObjectProtocol? = nil
    private var workspaceWakeObserver: NSObjectProtocol? = nil
    private var screenUnlockObserver: NSObjectProtocol? = nil
    var lifecycleMicObservers: [NSObjectProtocol] = []
    var llmKeepAliveTask: Task<Void, Never>? = nil
    var activeAutoLearnSession: AutoLearnObservationSession? = nil
    var habitIncrementalTask: Task<Void, Never>? = nil
    var habitDailyTimer: Timer? = nil
    private var terminationSignalSources: [DispatchSourceSignal] = []

    private let historyURL: URL
    private let configURL: URL
    let isQAPreviewInstance: Bool

    public init(forQAPreview: Bool = false, isolatedStorageDirectory: URL? = nil) {
        self.isQAPreviewInstance = forQAPreview
        let dir: URL
        if let isolatedStorageDirectory {
            dir = isolatedStorageDirectory
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.lexiconStore = PersonalLexiconStore(customStorageURL: dir.appendingPathComponent("lexicon.json"))
            self.habitStore = HabitProfileStore(customStorageURL: dir.appendingPathComponent("habit_profile.json"))
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            dir = appSupport.appendingPathComponent("TypeZero", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.lexiconStore = PersonalLexiconStore()
            self.habitStore = HabitProfileStore()
        }
        self.historyURL = dir.appendingPathComponent("history.json")
        self.configURL = dir.appendingPathComponent("config.json")

        loadConfig()
        syncLocalizationFromConfig()
        loadHistory()
        self.apiKeyInput = KeychainHelper.loadAPIKey(for: llmConfig.selectedProvider)
        if !forQAPreview {
            let rawVolcSlot = KeychainHelper.loadVolcSpeechAPIKey()
            if CloudAuthClient.isVoucherCode(rawVolcSlot) {
                // Auto-migrate legacy voucher stored inside API Key slot into dedicated voucher slot
                let migratedCode = CloudAuthClient.normalizedVoucherCode(rawVolcSlot)
                KeychainHelper.saveDoubaoVoucherCode(migratedCode)
                KeychainHelper.saveVolcSpeechAPIKey("")
            }
        }
        self.volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
        self.doubaoVoucherInput = KeychainHelper.loadDoubaoVoucherCode()
        self.openAIASRKeyInput = KeychainHelper.loadOpenAIASROverrideKey()
        refreshSavedKeyFlags()
        syncASREngineConfig()
        refreshPermissionStatus()

        if let savedSpecData = UserDefaults.standard.data(forKey: "tz_custom_hotkey_spec"),
           let spec = try? JSONDecoder().decode(CustomHotkeySpec.self, from: savedSpecData) {
            self.customHotkey = spec
        }
        if let savedTrigger = UserDefaults.standard.string(forKey: "tz_trigger_key"),
           let opt = TriggerKeyOption(rawValue: savedTrigger) {
            self.triggerKey = opt
        }
        if let savedTranslateSpecData = UserDefaults.standard.data(forKey: "tz_translate_custom_hotkey_spec"),
           let tSpec = try? JSONDecoder().decode(CustomHotkeySpec.self, from: savedTranslateSpecData) {
            self.translateCustomHotkey = tSpec
        }
        if let savedTranslateTrigger = UserDefaults.standard.string(forKey: "tz_translate_trigger_key"),
           let tOpt = TriggerKeyOption(rawValue: savedTranslateTrigger) {
            self.translateTriggerKey = tOpt
        } else {
            let rec = HotkeyMonitor.recommendedNonConflictingTranslateTrigger(for: self.triggerKey, dictateCustom: self.customHotkey)
            self.translateCustomHotkey = rec.1
            self.translateTriggerKey = rec.0
        }
        if let savedBehavior = UserDefaults.standard.string(forKey: "tz_trigger_behavior"),
           let beh = TriggerBehavior(rawValue: savedBehavior) {
            self.triggerBehavior = beh
        }

        if forQAPreview {
            return
        }

        setupCallbacks()
        hotkeyMonitor.customSpec = customHotkey
        hotkeyMonitor.triggerOption = triggerKey
        hotkeyMonitor.translateEnabled = llmConfig.enableTranslationHotkey
        hotkeyMonitor.translateCustomSpec = translateCustomHotkey
        hotkeyMonitor.translateTriggerOption = translateTriggerKey
        hotkeyMonitor.behavior = triggerBehavior

        availableInputDevices = micDeviceManager.devices
        isMicTesting = micDeviceManager.isTestingMic

        DispatchQueue.global(qos: .utility).async {
            AppUpdater.cleanupStaleUpdateStagingDirectories()
        }
        micTestLevel = micDeviceManager.testLevel
        micDeviceManager.$devices
            .sink { [weak self] devs in
                self?.availableInputDevices = devs
                self?.syncASREngineConfig()
            }
            .store(in: &micCancellables)
        micDeviceManager.$isTestingMic
            .sink { [weak self] testing in
                self?.isMicTesting = testing
            }
            .store(in: &micCancellables)
        micDeviceManager.$testLevel
            .sink { [weak self] level in
                self?.micTestLevel = level
            }
            .store(in: &micCancellables)
        micDeviceManager.refreshDevices()

        // Defer NSPanel / NSHostingView attachment & permission prompts to next main RunLoop tick
        // so SwiftUI's root AttributeGraph finishes initializing @StateObject without re-entrant layout crash!
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if AppLaunchGuard.promptInstallerVolumeMigrationIfNeeded() {
                return
            }
            AppLaunchGuard.ejectStaleInstallerDMGsInBackground()
            self.applyDockVisibilityPolicy()
            self.pillController.attach(appState: self)
            if UserDefaults.standard.bool(forKey: "TypeZero.Pet.Enabled") {
                self.petController.bootstrapOnLaunchIfNeeded()
            }
            self.asrEngine.warmUp(localeIdentifier: self.llmConfig.speechLocale)
            self.polishEngine.prewarmConnection(baseURL: self.llmConfig.baseURL, apiKey: self.apiKeyInput)
            self.hotkeyMonitor.onGlobalMonitorUnavailable = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.refreshPermissionStatus()
                    if !self.accessibilityGranted { self.statusBanner = "⚠️ 全局快捷键监听未就绪，请在「系统设置 → 辅助功能」中重新勾选授权" }
                }
            }
            self.hotkeyMonitor.start()
            self.startPermissionWatcher()
            Task { [weak self] in
                await self?.refreshCloudAccount()
                await self?.refreshVoucherStatusIfApplicable(notifyUserOnLowOrExhausted: true)
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                await self?.checkForUpdates(manual: false)
            }
            self.startPeriodicUpdateChecker()
            self.bootstrapPersonalizationOnLaunch()
            self.workspaceActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let activatedApp = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let activatedBundle = activatedApp?.bundleIdentifier ?? ""
                Task { @MainActor in
                    guard let self else { return }
                    self.handleAutoLearnAppDidSwitch(toBundleID: activatedBundle)
                    self.handlePersonalizationAppDidSwitch(to: activatedApp)
                    guard !self.isSessionActive else { return }
                    self.asrEngine.prewarmCloudSocketIfReady()
                }
            }
            self.workspaceWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.refreshPermissionStatus()
                    self.hotkeyMonitor.restartIfStarted()
                }
            }
            self.screenUnlockObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.refreshPermissionStatus()
                    self.hotkeyMonitor.restartIfStarted()
                }
            }
            self.installMicLifecyclePrivacyGuards()
            NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                DiagnosticTelemetryClient.shared.flushAsync()
                self?.asrEngine.shutdownHardwareImmediately()
                self?.audioDucker.restoreIfNeeded(scheduleBluetoothRecheck: false, resumeMedia: false)
                Task { @MainActor in
                    self?.petControllerIfLoaded?.shutdown()
                }
            }
            self.installSignalRestoreGuards()

            if !self.micAuthorized || !self.speechAuthorized {
                StreamingASREngine.requestPermissions { [weak self] mic, speech in
                    self?.micAuthorized = mic
                    self?.speechAuthorized = speech
                    if mic && speech {
                        self?.asrEngine.warmUp(localeIdentifier: self?.llmConfig.speechLocale ?? "auto")
                    }
                }
            }

            // First-run onboarding check & explicit preview launch flags:
            if CommandLine.arguments.contains("--preview-onboarding") {
                self.showOnboardingSheet = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    TypeZeroAppDelegate.openMainWindowAction?()
                }
            } else if CommandLine.arguments.contains("--preview-graduation") {
                self.showTrialExhaustedSheet = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    TypeZeroAppDelegate.openMainWindowAction?()
                }
            } else if !UserDefaults.standard.bool(forKey: "tz_onboarding_done_v1") {
                let hasCloudOrPersonalKey = !KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || self.hasAnyVolcSpeechCredential
                    || self.hasEffectiveOpenAIASRKey
                if self.micAuthorized && self.accessibilityGranted && hasCloudOrPersonalKey {
                    UserDefaults.standard.set(true, forKey: "tz_onboarding_done_v1")
                } else {
                    self.showOnboardingSheet = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        TypeZeroAppDelegate.openMainWindowAction?()
                    }
                }
            }
        }
    }

    private func installSignalRestoreGuards() {
        guard terminationSignalSources.isEmpty else { return }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                self?.asrEngine.shutdownHardwareImmediately()
                self?.audioDucker.restoreIfNeeded(scheduleBluetoothRecheck: false, resumeMedia: false)
                exit(0)
            }
            src.resume()
            terminationSignalSources.append(src)
        }
    }

    private func startPeriodicUpdateChecker() {
        updateCheckTimer?.invalidate()
        updateCheckTimer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.checkForUpdates(manual: false)
            }
        }
    }

    public func checkForUpdates(manual: Bool) async {
        guard !isCheckingForUpdate, !isInstallingUpdate else { return }
        isCheckingForUpdate = true
        if manual {
            updateStatusText = "正在检查最新版本…"
        }
        defer { isCheckingForUpdate = false }

        do {
            let manifest = try await AppUpdater.fetchLatestManifest(forceRefresh: manual)
            if AppUpdater.isNewerVersion(manifest.effectiveMacOSVersion, than: currentAppVersion) {
                availableUpdate = manifest
                if manual {
                    skippedUpdateVersion = ""
                    UserDefaults.standard.removeObject(forKey: "tz_skipped_update_version")
                    statusBanner = "🎉 发现新版本 \(L10n.t("brand.name")) \(manifest.effectiveMacOSTag)（当前 v\(currentAppVersion)），可一键自动更新并重启"
                } else {
                    maybePresentOneTimeUpdateBanner(for: manifest)
                }
            } else {
                availableUpdate = nil
                if manual {
                    statusBanner = "✅ 当前已是最新版本 \(L10n.t("brand.name")) v\(currentAppVersion)"
                }
            }
            updateStatusText = ""
        } catch {
            updateStatusText = ""
            if manual {
                statusBanner = "⚠️ 检查更新失败：\(error.localizedDescription)"
            }
        }
    }

    public func dismissUpdateBanner() {
        guard let upd = availableUpdate else { return }
        skippedUpdateVersion = upd.effectiveMacOSVersion
        UserDefaults.standard.set(upd.effectiveMacOSVersion, forKey: "tz_skipped_update_version")
    }

    public func installAvailableUpdate() async {
        guard !isInstallingUpdate, var manifest = availableUpdate else { return }
        isInstallingUpdate = true
        updateDownloadProgress = 0.02
        updateStatusText = "正在准备下载 \(L10n.t("brand.name")) \(manifest.effectiveMacOSTag)…"

        do {
            // Self-heal stale/incomplete cached manifest missing a valid SHA-256 via synchronous server refresh (`sync=1`).
            if !AppUpdater.isValidSHA256(manifest.macos?.sha256) {
                updateStatusText = "正在同步刷新最新更新校验清单…"
                if let refreshed = try? await AppUpdater.fetchLatestManifest(forceRefresh: true, waitSync: true),
                   AppUpdater.isNewerVersion(refreshed.effectiveMacOSVersion, than: currentAppVersion) {
                    manifest = refreshed
                    availableUpdate = refreshed
                }
            }

            let willAutoRelaunch = try await AppUpdater.downloadAndInstallMacOSUpdate(manifest: manifest) { [weak self] frac, status in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.updateDownloadProgress = frac
                    self.updateStatusText = status
                }
            }
            if willAutoRelaunch {
                statusBanner = "✨ 正在重启并切换至 \(L10n.t("brand.name")) \(manifest.tag)…"
                UserDefaults.standard.synchronize()
                try? await Task.sleep(nanoseconds: 250_000_000)
                NSApplication.shared.terminate(nil)
                // Failsafe: SwiftUI MenuBarExtra / active windows can occasionally defer NSApplication.terminate;
                // force exit after 0.85s so the detached updater helper always completes bundle swap & relaunch.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
                    exit(0)
                }
            } else {
                isInstallingUpdate = false
                statusBanner = "📦 已打开 \(L10n.t("brand.name")) \(manifest.tag) 安装镜像，拖入 Applications 覆盖即可完成更新"
            }
        } catch {
            isInstallingUpdate = false
            updateDownloadProgress = 0.0
            updateStatusText = ""
            statusBanner = "❌ 自动更新失败：\(error.localizedDescription)"
        }
    }

    private func startPermissionWatcher() {
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 2.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isSessionActive else { return }
                if !self.micAuthorized || !self.speechAuthorized || !self.accessibilityGranted || !self.senseVoiceLoaded || self.showOnboardingSheet {
                    self.refreshPermissionStatus()
                }
            }
        }
    }

    private func setupCallbacks() {
        asrEngine.onModelReady = { [weak self] in
            self?.refreshPermissionStatus()
        }
        modelDownloader.onProgress = { [weak self] frac, status in
            guard let self else { return }
            self.offlineDownloadProgress = frac
            self.offlineDownloadStatusText = status
        }
        modelDownloader.onCompletion = { [weak self] success, msg in
            guard let self else { return }
            self.isDownloadingOfflineModel = false
            self.offlineDownloadStatusText = msg
            self.statusBanner = msg
            if success {
                self.asrEngine.reloadSenseVoiceModelAsync()
            }
        }
        asrEngine.onCloudFailoverNotice = { [weak self] sessionToken, reason in
            guard let self else { return }
            let decision = self.cloudASRFailoverGate.recordFailure(sessionToken: sessionToken)
            ContextInjector.appendInjectionTrace(
                "asrFailover count=\(decision.count) shown=\(decision.shouldNotify) reason=\(reason)"
            )
            if decision.shouldNotify {
                self.statusBanner = "✈️ 云端语音连续 \(decision.count) 次异常，离线热备已接管：\(reason)"
                self.isShowingCloudASRFailoverBanner = true
            }
            if self.isUsingDoubaoVoucher {
                Task { [weak self] in
                    await self?.refreshVoucherStatusIfApplicable(notifyUserOnLowOrExhausted: true)
                }
            }
        }
        asrEngine.onCloudSessionSucceeded = { [weak self] in
            self?.handleCloudASRSessionSucceeded()
        }
        asrEngine.onCaptureReady = { [weak self] token in
            guard let self,
                  self.testHooks == nil,
                  self.isSessionActive,
                  token != 0,
                  token == self.activeDictationASRToken,
                  !self.llmConfig.enableAutoMuteDuringDictation else { return }
            self.playSubtleCue("Tink", volume: 0.30)
        }
        asrEngine.onTokenizedError = { [weak self] token, errMsg in
            guard let self, token != 0, token == self.activeDictationASRToken else { return }
            self.activeDictationASRToken = 0
            self.isSessionActive = false
            self.audioDucker.restoreIfNeeded()
            self.hotkeyMonitor.syncRecordingState(false)
            self.petControllerIfLoaded?.notifyDictationFinished()
            self.phase = .error(message: errMsg)
            self.scheduleIdleReset(after: 2.5)
        }
        asrEngine.onTokenizedPartialResult = { [weak self] token, partial, flushTail in
            guard let self, self.isSessionActive, token != 0, token == self.activeDictationASRToken else { return }
            let instantFixed = PolishEngine.applyInstantLocalDictionary(
                partial,
                entries: self.lexiconStore.entries,
                context: self.activeContext,
                config: self.llmConfig,
                stripPeriod: false,
                revision: self.lexiconStore.revision
            )

            // Drive the zero-state-diff micro-symbol rhythm ribbon above the capsule wave!
            let spokenCount = instantFixed.filter { !$0.isWhitespace }.count
            AudioLevelBus.shared.pushRecognizedCount(spokenCount)

            // NOTE: Intentionally do NOT mutate `self.phase` here — avoids triggering full-app SwiftUI view hierarchy diffs on every syllable!
            if self.activeMode == .translate {
                self.liveTranslationSourceDraft = instantFixed
            } else if self.llmConfig.enableLiveInlineTyping && self.activeMode == .dictate {
                if self.isTypingInsideOwnApp {
                    self.applyOwnAppLiveText(instantFixed, isFinal: false)
                    if instantFixed.hasPrefix(self.lastOwnAppPetTypedText) {
                        let newTail = String(instantFixed.dropFirst(self.lastOwnAppPetTypedText.count))
                        if !newTail.isEmpty {
                            PetVoiceBridge.shared.enqueueTypedText(newTail)
                        }
                    }
                    self.lastOwnAppPetTypedText = instantFixed
                } else {
                    _ = self.liveInputSession?.updateLiveText(
                        instantFixed,
                        flushTrailingChar: flushTail,
                        isCloudStream: self.asrEngine.activeSessionUsesCloudSeedASR
                    )
                }
            }
        }
        hotkeyMonitor.onPrewarmMic = { [weak self] in
            self?.asrEngine.prewarmHotMicAsync()
        }
        hotkeyMonitor.onRegistrationFailed = { [weak self] comboLabel in
            self?.statusBanner = "⚠️ 快捷键「\(comboLabel)」被系统或其他应用占用，请在设置中更换"
        }
        hotkeyMonitor.onTriggerChannelStart = { [weak self] channel in
            self?.flushAutoLearnBeforeSessionBoundary(closeSession: true)
            self?.beginDictationSession(mode: channel == .translate ? .translate : .dictate)
        }
        hotkeyMonitor.onTriggerChannelStop = { [weak self] _ in
            Task { @MainActor in
                await self?.finishDictationSession()
            }
        }
        hotkeyMonitor.onTriggerStart = { [weak self] in
            self?.flushAutoLearnBeforeSessionBoundary(closeSession: true)
            self?.beginDictationSession(mode: .dictate)
        }
        hotkeyMonitor.onTriggerStop = { [weak self] in
            Task { @MainActor in
                await self?.finishDictationSession()
            }
        }
        hotkeyMonitor.onCancel = { [weak self] in
            self?.cancelDictationSession()
        }
        hotkeyMonitor.onUserSubmitKeyPressed = { [weak self] in
            self?.handleAutoLearnBeforeSubmitEnter()
            self?.handleUserPressedSubmitEnter()
        }
        wireAutoLearnActivityHooks()
    }

    func playSubtleCue(_ soundName: String, volume: Float = 0.30) {
        guard let sound = NSSound(named: NSSound.Name(soundName)) else { return }
        sound.volume = volume
        sound.play()
    }

    public func requestAllPermissions() {
        StreamingASREngine.requestPermissions { [weak self] mic, speech in
            self?.micAuthorized = mic
            self?.speechAuthorized = speech
            if mic && speech {
                self?.asrEngine.warmUp(localeIdentifier: self?.llmConfig.speechLocale ?? "auto")
            }
        }
        self.accessibilityGranted = ContextInjector.isAccessibilityTrusted(promptIfNeeded: true)
    }

    public func refreshPermissionStatus() {
        let wasAccessibilityGranted = self.accessibilityGranted
        self.micAuthorized = StreamingASREngine.isMicrophoneAuthorized
        self.speechAuthorized = StreamingASREngine.isSpeechAuthorized
        self.accessibilityGranted = ContextInjector.isAccessibilityTrusted(promptIfNeeded: false)
        self.senseVoiceLoaded = asrEngine.isUsingSenseVoice
        self.senseVoiceFullFP32 = asrEngine.isFullPrecisionFP32
        // Critical macOS fix: NSEvent global monitors registered before Accessibility was granted stay inert.
        // Re-install monitors immediately once Accessibility flips from false -> true so hotkeys work without relaunch!
        if !wasAccessibilityGranted && self.accessibilityGranted {
            self.hotkeyMonitor.restartIfStarted()
        }
    }

    public func resetStaleTCCAndOpenSettings() {
        self.accessibilityGranted = false
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            task.arguments = ["reset", "Accessibility", "io.github.typezero.macos"]
            try? task.run()
            task.waitUntilExit()
            DispatchQueue.main.async {
                _ = ContextInjector.isAccessibilityTrusted(promptIfNeeded: true)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    public var activeTriggerDisplayName: String {
        triggerKey == .custom ? "自定义快捷键 (\(customHotkey.label))" : triggerKey.displayName
    }

    public var activeTriggerCompactLabel: String {
        triggerKey == .custom ? customHotkey.label : triggerKey.compactSidebarLabel
    }

    public var activeTranslateTriggerCompactLabel: String {
        translateTriggerKey == .custom ? translateCustomHotkey.label : translateTriggerKey.compactSidebarLabel
    }

    public var translationSourceOption: TranslationSourceOption {
        TranslationSourceOption(rawValue: llmConfig.translationSourceLanguage)
    }

    public var translationCompactDirectionLabel: String {
        "\(translationSourceOption.shortBadge)→\(llmConfig.translationTargetLanguage.displayName)"
    }

    public var translationHistoryDirectionLabel: String {
        "\(translationSourceOption.displayName) → \(llmConfig.translationTargetLanguage.displayName)"
    }

    public var hasAnyLLMEngineReady: Bool {
        if isOfficialCloudTrialActive { return true }
        if !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if savedProviderKeyFlags[llmConfig.selectedProvider] == true { return true }
        return PolishEngine.isKeylessLocalEndpoint(llmConfig.baseURL)
    }

    public var needsCloudASRHintForTranslationSource: Bool {
        !isOfficialCloudTrialActive
            && llmConfig.asrProvider == .localSenseVoice
            && !translationSourceOption.isSupportedByLocalSenseVoice
    }

    private static var micRouteCache: (preferredUID: String, deviceUIDs: [String], at: CFAbsoluteTime, value: MicRouteResolution)?

    public var resolvedMicRoute: MicRouteResolution {
        let now = CFAbsoluteTimeGetCurrent()
        let uids = availableInputDevices.map(\.uid)
        if let c = Self.micRouteCache,
           c.preferredUID == llmConfig.preferredMicDeviceUID,
           c.deviceUIDs == uids,
           now - c.at < 2.0 {
            return c.value
        }
        let resolved = AudioInputDeviceManager.resolveEffectiveInputDevice(
            preferredUID: llmConfig.preferredMicDeviceUID,
            devices: availableInputDevices,
            defaultDeviceID: AudioInputDeviceManager.currentDefaultInputDeviceID(),
            isClamshellClosed: StreamingASREngine.isMacBookClamshellClosed()
        )
        Self.micRouteCache = (llmConfig.preferredMicDeviceUID, uids, now, resolved)
        return resolved
    }

    public var shouldShowMicDevicePicker: Bool {
        AudioInputDeviceManager.shouldShowMicDevicePicker(
            availableCount: availableInputDevices.count,
            hasDisconnectedPreferredDevice: resolvedMicRoute.isPreferredDisconnected
        )
    }

    public var activeResolvedMicName: String {
        resolvedMicRoute.effectiveDevice?.name ?? "系统默认麦克风"
    }

    public var isExplicitBluetoothMicSelected: Bool {
        guard llmConfig.preferredMicDeviceUID != "auto" else { return false }
        let route = resolvedMicRoute
        return route.reason == .explicitUserSelection && (route.effectiveDevice?.isBluetooth == true)
    }

    public func selectMicDevice(uid: String, name: String) {
        Self.micRouteCache = nil
        let wasTesting = isMicTesting
        if wasTesting {
            micDeviceManager.stopMicTest()
        }
        var updated = llmConfig
        updated.preferredMicDeviceUID = uid.isEmpty ? "auto" : uid
        updated.preferredMicDeviceName = (uid == "auto" || uid.isEmpty) ? "" : name
        llmConfig = updated
        if wasTesting {
            micDeviceManager.startMicTest(preferredUID: llmConfig.preferredMicDeviceUID, isDictationActive: isSessionActive)
        }
    }

    public func toggleMicTest() {
        micDeviceManager.toggleMicTest(preferredUID: llmConfig.preferredMicDeviceUID, isDictationActive: isSessionActive)
    }

    public func stopMicTest() {
        micDeviceManager.stopMicTest()
    }

    public func setTranslationSource(_ source: TranslationSourceOption) {
        var updated = llmConfig
        updated.translationSourceLanguage = source.rawValue
        llmConfig = updated
    }

    public func setTranslationTarget(_ target: TranslationLanguage) {
        var updated = llmConfig
        updated.translationTargetLanguage = target
        llmConfig = updated
    }

    public func swapTranslationLanguages() {
        var updated = llmConfig
        let currentSource = TranslationSourceOption(rawValue: updated.translationSourceLanguage)
        let currentTarget = updated.translationTargetLanguage
        switch currentSource {
        case .auto:
            let nextTarget: TranslationLanguage = (currentTarget == .zhCN) ? .en : .zhCN
            updated.translationSourceLanguage = currentTarget.rawValue
            updated.translationTargetLanguage = nextTarget
        case .language(let srcLang):
            if srcLang != currentTarget {
                updated.translationSourceLanguage = currentTarget.rawValue
                updated.translationTargetLanguage = srcLang
            }
        }
        llmConfig = updated
    }

    public func setDictateTriggerKey(_ opt: TriggerKeyOption) {
        if llmConfig.enableTranslationHotkey && HotkeyMonitor.triggersConflict(
            optionA: opt,
            customA: customHotkey,
            optionB: translateTriggerKey,
            customB: translateCustomHotkey
        ) {
            statusBanner = "⚠️「\(opt.shortLabel)」已被语音翻译占用，请先更换翻译快捷键"
            return
        }
        triggerKey = opt
    }

    public func setTranslateTriggerKey(_ opt: TriggerKeyOption) {
        if HotkeyMonitor.triggersConflict(
            optionA: triggerKey,
            customA: customHotkey,
            optionB: opt,
            customB: translateCustomHotkey
        ) {
            statusBanner = "⚠️「\(opt.shortLabel)」与语音听写快捷键相同，请选择其他按键"
            return
        }
        translateTriggerKey = opt
    }

    public func startShortcutCapture(for target: ShortcutCaptureTarget = .dictate) {
        recordingShortcutTarget = target
        hotkeyMonitor.beginInteractiveCapture { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.recordingShortcutTarget = nil
                switch result {
                case .preset(let opt):
                    switch target {
                    case .dictate:
                        if self.llmConfig.enableTranslationHotkey && HotkeyMonitor.triggersConflict(
                            optionA: opt,
                            customA: self.customHotkey,
                            optionB: self.translateTriggerKey,
                            customB: self.translateCustomHotkey
                        ) {
                            self.statusBanner = "⚠️「\(opt.shortLabel)」已被语音翻译占用，请选择其他按键"
                            return
                        }
                        self.triggerKey = opt
                        self.statusBanner = "✅ 语音听写快捷键已切换为「\(opt.displayName)」"
                    case .translate:
                        if HotkeyMonitor.triggersConflict(
                            optionA: self.triggerKey,
                            customA: self.customHotkey,
                            optionB: opt,
                            customB: self.translateCustomHotkey
                        ) {
                            self.statusBanner = "⚠️「\(opt.shortLabel)」与语音听写快捷键相同，请选择其他按键"
                            return
                        }
                        self.translateTriggerKey = opt
                        self.statusBanner = "✅ 语音翻译快捷键已切换为「\(opt.displayName)」"
                    }
                case .custom(let spec):
                    switch target {
                    case .dictate:
                        if self.llmConfig.enableTranslationHotkey && HotkeyMonitor.triggersConflict(
                            optionA: .custom,
                            customA: spec,
                            optionB: self.translateTriggerKey,
                            customB: self.translateCustomHotkey
                        ) {
                            self.statusBanner = "⚠️「\(spec.label)」已被语音翻译占用，请选择其他按键"
                            return
                        }
                        self.customHotkey = spec
                        self.triggerKey = .custom
                        self.statusBanner = "✅ 语音听写快捷键已生效：「\(spec.label)」"
                    case .translate:
                        if HotkeyMonitor.triggersConflict(
                            optionA: self.triggerKey,
                            customA: self.customHotkey,
                            optionB: .custom,
                            customB: spec
                        ) {
                            self.statusBanner = "⚠️「\(spec.label)」与语音听写快捷键相同，请选择其他按键"
                            return
                        }
                        self.translateCustomHotkey = spec
                        self.translateTriggerKey = .custom
                        self.statusBanner = "✅ 语音翻译快捷键已生效：「\(spec.label)」"
                    }
                case .cancelled:
                    break
                }
            }
        }
    }

    public func cancelShortcutCapture() {
        hotkeyMonitor.cancelInteractiveCapture()
        recordingShortcutTarget = nil
    }

    public func refreshSavedKeyFlags() {
        var flags: [LLMProviderOption: Bool] = [:]
        for p in LLMProviderOption.allCases {
            flags[p] = KeychainHelper.hasSavedAPIKey(for: p)
        }
        savedProviderKeyFlags = flags
    }

    public var isGroqASRSelected: Bool {
        OpenAITranscriptionClient.isGroqEndpoint(llmConfig.openAIASRBaseURL)
    }

    public var isOpenAIASRReusingLLMKey: Bool {
        let overrideEmpty = openAIASRKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && KeychainHelper.loadOpenAIASROverrideKey().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard overrideEmpty, !isGroqASRSelected else { return false }
        return (savedProviderKeyFlags[.openai] ?? false)
            || (llmConfig.selectedProvider == .openai && !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    public var effectiveOpenAIASRKey: String {
        let typedOverride = openAIASRKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typedOverride.isEmpty { return typedOverride }
        let saved = KeychainHelper.loadEffectiveOpenAIASRAPIKey(for: llmConfig.openAIASRBaseURL)
        if !saved.isEmpty { return saved }
        if !isGroqASRSelected && llmConfig.selectedProvider == .openai {
            return apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    public var hasEffectiveOpenAIASRKey: Bool {
        !effectiveOpenAIASRKey.isEmpty || PolishEngine.isKeylessLocalEndpoint(llmConfig.openAIASRBaseURL)
    }

    func handleCloudASRSessionSucceeded() {
        cloudASRFailoverGate.recordSuccess()
        if isShowingCloudASRFailoverBanner {
            if statusBanner.hasPrefix("✈️ ") {
                statusBanner = ""
            }
            isShowingCloudASRFailoverBanner = false
        }
    }

    public func setSpeechLocale(_ locale: String) {
        let normalized = locale.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = normalized.isEmpty ? "auto" : normalized
        var updated = llmConfig
        updated.speechLocale = target
        updated.speechLocaleExplicitlySet = true
        llmConfig = updated
    }

    // MARK: - TypeZero Cloud Auth & Official Free Trial

    public func refreshVoucherStatusIfApplicable(notifyUserOnLowOrExhausted: Bool = false) async {
        let raw = KeychainHelper.loadDoubaoVoucherCode().trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudAuthClient.isVoucherCode(raw) else {
            voucherProfile = nil
            return
        }
        let code = CloudAuthClient.normalizedVoucherCode(raw)
        do {
            let (_, profile) = try await CloudAuthClient.fetchVoucherStatus(code: code)
            voucherProfile = profile
            syncASREngineConfig()
            if notifyUserOnLowOrExhausted {
                if profile.revoked {
                    if hasOwnVolcSpeechKey {
                        asrActivationErrors[.volcSeedASR] = nil
                        statusBanner = "✅ 豆包兑换码（\(profile.code)）已停用，已自动无缝切换为您自己的豆包 API Key"
                    } else {
                        let msg = "⛔ 豆包语音兑换码（\(profile.code)）已停用，请联系发放人或填入您自己的豆包 API Key"
                        asrActivationErrors[.volcSeedASR] = msg
                        statusBanner = msg
                    }
                } else if profile.exhausted {
                    if hasOwnVolcSpeechKey {
                        asrActivationErrors[.volcSeedASR] = nil
                        statusBanner = String(
                            format: "✅ 豆包兑换码额度已用完（已用 %.1f / %.0f 分钟），已自动无缝切换为您自己的豆包 API Key",
                            profile.usedMinutes,
                            profile.quotaMinutes
                        )
                    } else {
                        let msg = String(
                            format: "⛔ 豆包语音兑换码时长已用完（已用 %.1f / %.0f 分钟），请联系发放人续期或填入您自己的豆包 API Key",
                            profile.usedMinutes,
                            profile.quotaMinutes
                        )
                        asrActivationErrors[.volcSeedASR] = msg
                        statusBanner = msg
                    }
                } else if profile.remainingMinutes <= 10.0 {
                    statusBanner = hasOwnVolcSpeechKey
                        ? String(
                            format: "⚠️ 豆包语音兑换码仅剩 %.1f 分钟，用完后将自动无缝切换为您自己的豆包 API Key",
                            profile.remainingMinutes
                        )
                        : String(
                            format: "⚠️ 豆包语音兑换码仅剩 %.1f 分钟（共 %.0f 分钟），请提前填入您自己的豆包 API Key 或联系续期",
                            profile.remainingMinutes,
                            profile.quotaMinutes
                        )
                }
            }
        } catch {
            // Keep existing profile on transient network hiccup
        }
    }

    public func refreshCloudAccount(triggerGraduationIfEnded: Bool = false) async {
        if let caps = try? await CloudAuthClient.fetchCapabilities() {
            cloudCapabilities = caps
        }
        let token = KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            cloudUser = nil
            syncASREngineConfig()
            return
        }
        let wasUsingOfficial = llmConfig.useOfficialCloudTrial
        let previousUser = cloudUser
        do {
            let profile = try await CloudAuthClient.fetchProfile(token: token)
            cloudUser = profile
            let trial = profile.effectiveTrial
            if !trial.isUsable && wasUsingOfficial {
                llmConfig.useOfficialCloudTrial = false
                if hasPersonalBYOKASRReady {
                    // Pre-configured personal key seamlessly takes over with zero interruption!
                    let msg = trial.isExpired
                        ? "🎉 \(L10n.t("brand.shortName"))自研大模型体验期已满，已自动无缝切换至你预置的个人引擎！"
                        : "🎉 \(L10n.t("brand.shortName"))自研大模型份额已用完，已自动无缝切换至你预置的个人引擎！"
                    cloudAuthMessage = msg
                    statusBanner = msg
                } else {
                    cloudAuthMessage = trial.isExpired
                        ? "\(L10n.t("brand.shortName"))自研大模型体验已到期，可向作者申请补充配额或切换自定义引擎"
                        : "\(L10n.t("brand.shortName"))自研大模型份额已用完，可向作者申请补充配额或切换自定义引擎"
                    if triggerGraduationIfEnded {
                        presentTrialGraduationSheetOnceIfNeeded(for: profile.email)
                    }
                }
            }
            handleVipApplicationStatusTransition(previousUser: previousUser, currentUser: profile)
            syncVipApplicationPolling()
            syncASREngineConfig()
        } catch {
            // Keep token if transient network error; clear only if explicitly unauthorized
            let msg = error.localizedDescription
            if msg.contains("失效") || msg.contains("401") || msg.contains("暂停") {
                KeychainHelper.saveCloudJWT("")
                cloudUser = nil
                llmConfig.useOfficialCloudTrial = false
                syncASREngineConfig()
            }
        }
    }

    private func presentTrialGraduationSheetOnceIfNeeded(for email: String) {
        let key = "tz_trial_graduated_shown_\(email.lowercased())"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            self?.showTrialExhaustedSheet = true
        }
    }

    public func openCustomEngineSetup() {
        showTrialExhaustedSheet = false
        showOnboardingSheet = false
        llmConfig.useOfficialCloudTrial = false
        syncASREngineConfig()
        enginePanelTargetMode = .custom
        selectedTab = .engines
    }

    public func switchToLocalOfflineEngine() {
        showTrialExhaustedSheet = false
        showOnboardingSheet = false
        llmConfig.useOfficialCloudTrial = false
        enginePanelTargetMode = .custom
        llmConfig.selectASRProvider(.localSenseVoice)
        syncASREngineConfig()
        if !senseVoiceFullFP32 && !isDownloadingOfflineModel {
            startOfflineModelDownload()
            statusBanner = "🔒 已切换至本机离线引擎，正在后台下载 886MB 离线满血模型…"
        } else {
            statusBanner = "🔒 已切换至 100% 本机离线引擎（永久免费、零联网）"
        }
    }

    public func sendCloudEmailCode() async {
        let email = cloudEmailInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty else {
            cloudAuthMessage = "请先输入邮箱地址（推荐使用 Gmail）"
            return
        }
        isCloudAuthBusy = true
        cloudAuthMessage = ""
        defer { isCloudAuthBusy = false }
        do {
            let msg = try await CloudAuthClient.sendEmailCode(email: email)
            cloudCodeSent = true
            cloudAuthMessage = "✅ \(msg)"
        } catch {
            cloudAuthMessage = "❌ \(error.localizedDescription)"
        }
    }

    public func verifyCloudEmailCode() async {
        let email = cloudEmailInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = cloudCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, code.count == 6 else {
            cloudAuthMessage = "请输入邮箱和 6 位数字验证码"
            return
        }
        isCloudAuthBusy = true
        cloudAuthMessage = ""
        defer { isCloudAuthBusy = false }
        do {
            let existingToken = KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines)
            let guestToken = (cloudUser?.isGuestAccount == true && !existingToken.isEmpty) ? existingToken : nil
            let res = try await CloudAuthClient.verifyEmailCode(email: email, code: code, guestToken: guestToken)
            applyCloudAuthSuccess(token: res.token, user: res.user, grantedTrial: res.grantedTrial ?? false)
            cloudCodeInput = ""
            cloudCodeSent = false
        } catch {
            cloudAuthMessage = "❌ \(error.localizedDescription)"
        }
    }

    @discardableResult
    public func redeemVipCode() async -> Bool {
        let clean = CloudAuthClient.normalizedVoucherCode(vipRedeemCodeInput)
        guard !clean.isEmpty else {
            vipRedeemIsError = true
            vipRedeemFeedback = "请先输入官方兑换码（如 TZV-XXXX-XXXX）"
            return false
        }
        let isValidVipFormat = clean.hasPrefix("TZV-") && clean.count >= 11 && clean.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "-") }
        if !isValidVipFormat {
            vipRedeemIsError = true
            if CloudAuthClient.isVoucherCode(clean) {
                vipRedeemFeedback = "这是旧版豆包单引擎兑换码（TZ- 开头），请在「自定义引擎 → 豆包语音 2.0」中使用；官方兑换码为 TZV- 开头"
            } else {
                vipRedeemFeedback = "兑换码格式有误，请检查后重试（应类似 TZV-XXXX-XXXX）"
            }
            return false
        }
        isRedeemingVipCode = true
        vipRedeemFeedback = ""
        vipRedeemIsError = false
        defer { isRedeemingVipCode = false }

        do {
            let existingToken = KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines)
            let res = try await CloudAuthClient.redeemVipCode(
                code: clean,
                existingToken: existingToken.isEmpty ? nil : existingToken
            )
            KeychainHelper.saveCloudJWT(res.token)
            cloudUser = res.user
            vipRedeemCodeInput = ""
            llmConfig.useOfficialCloudTrial = true
            llmConfig.selectASRProvider(.volcSeedASR)
            UserDefaults.standard.removeObject(forKey: "tz_trial_graduated_shown_\(res.user.email.lowercased())")
            syncASREngineConfig()

            let msg = res.message ?? "兑换成功，官方自研额度已到账（永不过期）"
            vipRedeemIsError = false
            vipRedeemFeedback = msg
            cloudAuthMessage = msg
            statusBanner = "👑 \(msg)"
            return true
        } catch {
            vipRedeemIsError = true
            vipRedeemFeedback = error.localizedDescription
            return false
        }
    }

    public func submitVipCodeApplication(
        useCase: String,
        occupation: String,
        reason: String,
        contact: String = ""
    ) async -> (ok: Bool, message: String) {
        guard isRegisteredCloudUser else {
            return (false, L10n.t("engines.vip.errRegisterBeforeApply"))
        }
        let cleanUseCase = useCase.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOcc = occupation.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContact = contact.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanUseCase.isEmpty else { return (false, "请填写您的使用场景") }
        guard !cleanOcc.isEmpty else { return (false, "请填写您的职业") }
        guard !cleanReason.isEmpty else { return (false, "请填写申请理由") }

        do {
            let existingToken = KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines)
            let msg = try await CloudAuthClient.submitVipCodeApplication(
                useCase: cleanUseCase,
                occupation: cleanOcc,
                reason: cleanReason,
                contact: cleanContact,
                existingToken: existingToken.isEmpty ? nil : existingToken
            )
            vipApplicationNotice = nil
            await refreshCloudAccount()
            return (true, msg)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func applyCloudAuthSuccess(token: String, user: CloudUserProfile, grantedTrial: Bool) {
        KeychainHelper.saveCloudJWT(token)
        cloudUser = user
        let trial = user.effectiveTrial
        if trial.isUsable {
            llmConfig.useOfficialCloudTrial = true
            llmConfig.selectASRProvider(.volcSeedASR)
            UserDefaults.standard.removeObject(forKey: "tz_trial_graduated_shown_\(user.email.lowercased())")
        }
        syncASREngineConfig()
        let bonusNote: String
        if grantedTrial {
            bonusNote = "👑 恭喜！超级 VIP 1 个月已免费到账，现在即可按快捷键开口成稿！"
        } else if trial.isUsable {
            bonusNote = "✅ 登录成功，超级 VIP 生效中（剩余额度 \(trial.remainingPercent)%）"
        } else if trial.isExpired {
            bonusNote = "登录成功，1 个月超级 VIP 已到期，可绑定自有 API 或使用本机离线继续畅用"
        } else {
            bonusNote = "登录成功，当前账号无可用 VIP 额度，可绑定自有 API 或使用本机离线继续畅用"
        }
        cloudAuthMessage = bonusNote
        statusBanner = bonusNote
        syncVipApplicationPolling()
    }

    public func setUseOfficialCloudTrial(_ enabled: Bool) {
        if enabled {
            guard let u = cloudUser, u.effectiveTrial.isUsable else {
                cloudAuthMessage = "当前免费体验额度不可用，请在下方配置个人 API Key 或切换本机离线"
                return
            }
            llmConfig.useOfficialCloudTrial = true
            llmConfig.selectASRProvider(.volcSeedASR)
            statusBanner = "✦ 已切换至 \(L10n.t("brand.shortName"))自研大模型（免配置极速模式）"
        } else {
            llmConfig.useOfficialCloudTrial = false
            statusBanner = "🔑 已切换至自定义引擎模式（个人 API Key / 本机离线）"
        }
        syncASREngineConfig()
    }

    public func logoutCloudAccount() {
        stopVipApplicationPolling()
        vipApplicationNotice = nil
        KeychainHelper.saveCloudJWT("")
        cloudUser = nil
        llmConfig.useOfficialCloudTrial = false
        cloudAuthMessage = "已退出当前账号"
        syncASREngineConfig()
    }

    /// Strict activation flow for ASR engines: validates credentials / local model & live handshake FIRST.
    /// Only switches `llmConfig.asrProvider` (lighting up the single active badge) after verification succeeds.
    @discardableResult
    public func activateASRProvider(_ provider: ASRProviderOption) async -> Bool {
        guard activatingASRProvider == nil else { return false }
        activatingASRProvider = provider
        asrActivationErrors[provider] = nil
        defer { activatingASRProvider = nil }

        switch provider {
        case .volcSeedASR:
            let typedOwn = volcSpeechKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typedOwn.isEmpty {
                if CloudAuthClient.isVoucherCode(typedOwn) {
                    let code = CloudAuthClient.normalizedVoucherCode(typedOwn)
                    KeychainHelper.saveDoubaoVoucherCode(code)
                    doubaoVoucherInput = code
                    volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
                } else {
                    KeychainHelper.saveVolcSpeechAPIKey(typedOwn)
                    volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
                }
                syncASREngineConfig()
            }
            let key = KeychainHelper.loadEffectiveDoubaoSpeechCredential(
                voucherExhaustedOrRevoked: isDoubaoVoucherExhaustedOrRevoked
            )
            guard !key.isEmpty else {
                let err = "❌ 无法生效：请先填入您自己的豆包语音 API Key"
                asrActivationErrors[provider] = err
                statusBanner = err
                return false
            }
            do {
                if CloudAuthClient.isVoucherCode(key) {
                    let code = CloudAuthClient.normalizedVoucherCode(key)
                    let (asrReady, profile) = try await CloudAuthClient.fetchVoucherStatus(code: code)
                    voucherProfile = profile
                    guard asrReady else {
                        throw CloudAuthError.serverError("云端豆包语音服务暂未就绪，请稍后再试")
                    }
                    guard !profile.revoked else {
                        throw CloudAuthError.serverError("该兑换码已被停用，请联系发放人")
                    }
                    guard !profile.exhausted else {
                        throw CloudAuthError.serverError(
                            String(format: "该兑换码时长已用完（已用 %.1f / %.0f 分钟），请联系发放人续期", profile.usedMinutes, profile.quotaMinutes)
                        )
                    }
                    let rttMs = try await VolcSeedASRClient.probeHandshakeLatency(
                        apiKey: code,
                        customEndpointURL: CloudAuthClient.cloudASRWSURL,
                        useBearerAuth: true
                    )
                    llmConfig.selectASRProvider(.volcSeedASR)
                    syncASREngineConfig()
                    speechAuthorized = StreamingASREngine.isSpeechAuthorized
                    let noteTag = profile.note.isEmpty ? "" : " · \(profile.note)"
                    lastSeedASRProbeSummary = String(
                        format: "🎟️ 兑换码校验通过（%@%@）：剩余 %.1f / %.0f 分钟 · 首帧 %dms",
                        profile.code, noteTag, profile.remainingMinutes, profile.quotaMinutes, rttMs
                    )
                    statusBanner = String(
                        format: "✅ 豆包语音兑换码已生效（剩余 %.1f 分钟），现在可直接按快捷键听写",
                        profile.remainingMinutes
                    )
                    return true
                } else {
                    voucherProfile = nil
                    let rttMs = try await VolcSeedASRClient.probeHandshakeLatency(apiKey: key)
                    llmConfig.selectASRProvider(.volcSeedASR)
                    syncASREngineConfig()
                    speechAuthorized = StreamingASREngine.isSpeechAuthorized
                    let hotCount = min(65, lexiconStore.entries.count)
                    lastSeedASRProbeSummary = "⚡ 校验通过并已生效（volc.seedasr.sauc.duration）：国内直连首帧 \(rttMs)ms · 已挂载 \(hotCount) 个专属热词"
                    statusBanner = "✅ 豆包流式语音大模型 2.0 校验通过，已切换为当前唯一生效引擎"
                    return true
                }
            } catch {
                let err = "❌ 校验未通过，未生效：\(error.localizedDescription)"
                asrActivationErrors[provider] = err
                statusBanner = err
                return false
            }

        case .openAIWhisper:
            llmConfig.openAIASRBaseURL = llmConfig.openAIASRBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            if llmConfig.openAIASRBaseURL.isEmpty {
                llmConfig.openAIASRBaseURL = "https://api.openai.com/v1"
            }
            llmConfig.openAIASRModel = OpenAITranscriptionClient.migrateDeprecatedOpenAIModel(
                llmConfig.openAIASRModel,
                baseURL: llmConfig.openAIASRBaseURL
            )
            let typedOverride = openAIASRKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typedOverride.isEmpty {
                KeychainHelper.saveOpenAIASRAPIKey(typedOverride)
                openAIASRKeyInput = KeychainHelper.loadOpenAIASROverrideKey()
            }
            syncASREngineConfig()
            let isRealtime = OpenAITranscriptionClient.isRealtimeStreamingModel(llmConfig.openAIASRModel)
            let label = isGroqASRSelected ? "Groq Whisper" : (isRealtime ? "OpenAI 实时语音" : "OpenAI 语音大模型")
            guard hasEffectiveOpenAIASRKey else {
                let err = isGroqASRSelected
                    ? "❌ 无法生效：缺少 Groq API Key，请先填入有效密钥（当前配置未生效）"
                    : "❌ 无法生效：缺少 OpenAI API Key，请先填入有效密钥（当前配置未生效）"
                asrActivationErrors[provider] = err
                statusBanner = err
                return false
            }
            let effectiveKey = effectiveOpenAIASRKey
            do {
                let rttMs: Int
                if isRealtime {
                    rttMs = try await OpenAIRealtimeASRClient.probeLatency(
                        baseURL: llmConfig.openAIASRBaseURL,
                        model: llmConfig.openAIASRModel,
                        apiKey: effectiveKey
                    )
                } else {
                    rttMs = try await OpenAITranscriptionClient.probeLatency(
                        baseURL: llmConfig.openAIASRBaseURL,
                        model: llmConfig.openAIASRModel,
                        apiKey: effectiveKey
                    )
                }
                llmConfig.selectASRProvider(.openAIWhisper)
                syncASREngineConfig()
                speechAuthorized = StreamingASREngine.isSpeechAuthorized
                let hotCount = min(isRealtime ? 25 : 40, lexiconStore.entries.count)
                let keyMode = isOpenAIASRReusingLLMKey ? "自动复用 OpenAI Key" : "独立密钥"
                lastOpenAIASRProbeSummary = isRealtime
                    ? "⚡ Realtime 流式校验通过（\(llmConfig.openAIASRModel)）：握手 \(rttMs)ms · \(keyMode) · 支持边说边出字（热词 Top-\(hotCount)）"
                    : "⚡ 校验通过并已生效（\(llmConfig.openAIASRModel)）：音频上传+转写 \(rttMs)ms · \(keyMode) · 将注入 Top-\(hotCount) 词库提示"
                statusBanner = "✅ \(label) 校验通过，已切换为当前唯一生效引擎"
                return true
            } catch {
                let err = "❌ 校验未通过，未生效：\(error.localizedDescription)"
                asrActivationErrors[provider] = err
                statusBanner = err
                return false
            }

        case .localSenseVoice:
            if StreamingASREngine.senseVoiceModelPaths() == nil {
                let err = "❌ 无法生效：本机 SenseVoice 离线模型尚未下载就绪，请先下载离线模型包"
                asrActivationErrors[provider] = err
                statusBanner = err
                return false
            }
            if !senseVoiceLoaded {
                asrEngine.reloadSenseVoiceModelAsync()
                refreshPermissionStatus()
            }
            llmConfig.selectASRProvider(.localSenseVoice)
            syncASREngineConfig()
            speechAuthorized = StreamingASREngine.isSpeechAuthorized
            statusBanner = "✅ 纯本机 SenseVoice 离线模型已校验就绪并设为当前唯一生效引擎"
            return true
        }
    }

    public func saveLLMProviderDraft(provider: LLMProviderOption, baseURL: String, modelName: String, apiKey: String) {
        let cleanModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalModel = cleanModel.isEmpty ? provider.defaultModelName : cleanModel
        let cleanURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalURL = cleanURL.isEmpty ? provider.defaultBaseURL : cleanURL

        llmConfig.providerModels[provider.rawValue] = finalModel
        if provider == .custom {
            llmConfig.customBaseURL = finalURL
        }
        if provider == .volcengine && finalModel.hasPrefix("ep-") {
            UserDefaults.standard.set(finalModel, forKey: "tz_ark_ep_id")
        }
        if llmConfig.selectedProvider == provider {
            llmConfig.modelName = finalModel
            llmConfig.baseURL = finalURL
        }

        KeychainHelper.saveAPIKey(apiKey, for: provider)
        if llmConfig.selectedProvider == provider {
            apiKeyInput = KeychainHelper.loadAPIKey(for: provider)
            polishEngine.prewarmConnection(baseURL: llmConfig.baseURL, apiKey: apiKeyInput)
        }
        refreshSavedKeyFlags()
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        llmActivationErrors[provider] = nil
        llmProviderBenchmarkSummaries[provider] = nil
        if llmConfig.selectedProvider == provider {
            lastBenchmarkSummary = ""
        }
        let savedKey = KeychainHelper.loadAPIKey(for: provider)
        if savedKey.isEmpty && !PolishEngine.isKeylessLocalEndpoint(finalURL) {
            statusBanner = "已清空「\(provider.shortName)」API Key"
        } else if llmConfig.selectedProvider == provider {
            statusBanner = "✅ 「\(provider.title)」密钥与模型已保存"
        } else {
            statusBanner = "💾 「\(provider.title)」配置已保存（尚未设为当前生效，点击「校验并生效」启用）"
        }
    }

    /// Strict activation flow for LLM providers: verifies API key & live benchmark FIRST.
    /// Only switches `llmConfig.selectedProvider` after the check passes.
    @discardableResult
    public func activateLLMProvider(
        _ provider: LLMProviderOption,
        baseURL: String,
        modelName: String,
        apiKey: String
    ) async -> Bool {
        guard activatingLLMProvider == nil else { return false }
        activatingLLMProvider = provider
        llmActivationErrors[provider] = nil
        defer { activatingLLMProvider = nil }

        let cleanModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalModel = cleanModel.isEmpty ? provider.defaultModelName : cleanModel
        let cleanURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalURL = cleanURL.isEmpty ? provider.defaultBaseURL : cleanURL
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let isKeylessLocal = PolishEngine.isKeylessLocalEndpoint(finalURL)
        if cleanKey.isEmpty && !isKeylessLocal {
            let err = "❌ 无法生效：请先填入「\(provider.shortName)」API Key（当前配置未生效）"
            llmActivationErrors[provider] = err
            statusBanner = err
            return false
        }

        // Validate connectivity on a temporary probe config FIRST so a typo or failed test NEVER corrupts
        // an already-working Keychain secret or active provider configuration!
        var probeConfig = llmConfig
        probeConfig.selectedProvider = provider
        probeConfig.baseURL = finalURL
        probeConfig.modelName = finalModel
        if provider == .custom {
            probeConfig.customBaseURL = finalURL
        }

        do {
            let res = try await polishEngine.benchmarkLatency(config: probeConfig, apiKey: cleanKey)
            if !isKeylessLocal || !cleanKey.isEmpty {
                guard KeychainHelper.saveAPIKey(cleanKey, for: provider) else {
                    let err = "❌ 钥匙串写入失败，请解锁系统钥匙串后重试"
                    llmActivationErrors[provider] = err
                    statusBanner = err
                    return false
                }
            }
            llmConfig.providerModels[provider.rawValue] = finalModel
            if provider == .custom {
                llmConfig.customBaseURL = finalURL
            }
            if provider == .volcengine && finalModel.hasPrefix("ep-") {
                UserDefaults.standard.set(finalModel, forKey: "tz_ark_ep_id")
            }
            llmConfig.selectProvider(provider)
            llmConfig.baseURL = finalURL
            llmConfig.modelName = finalModel
            llmConfig.syncActiveEndpointEdits()
            apiKeyInput = KeychainHelper.loadAPIKey(for: provider)
            refreshSavedKeyFlags()
            syncASREngineConfig()
            polishEngine.prewarmConnection(baseURL: llmConfig.baseURL, apiKey: apiKeyInput)

            let flatSample = res.sampleOutput.replacingOccurrences(of: "\n", with: " ↵ ")
            let summary = "⚡ 校验通过并已生效（\(finalModel)）：首字 TTFT \(res.ttftMs)ms · 总耗时 \(res.totalMs)ms · 样例：「\(flatSample)」"
            llmProviderBenchmarkSummaries[provider] = summary
            lastBenchmarkSummary = summary
            statusBanner = "✅ 「\(provider.title)」校验通过，已切换为当前唯一生效排版模型"
            return true
        } catch {
            let err = "❌ 校验未通过，未生效：\(error.localizedDescription)"
            llmActivationErrors[provider] = err
            statusBanner = err
            return false
        }
    }

    public func runLLMProviderBenchmark(
        provider: LLMProviderOption,
        baseURL: String,
        modelName: String,
        apiKey: String
    ) async {
        guard !isBenchmarkingLLM else { return }
        isBenchmarkingLLM = true
        llmActivationErrors[provider] = nil
        let cleanModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalModel = cleanModel.isEmpty ? provider.defaultModelName : cleanModel
        let cleanURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalURL = cleanURL.isEmpty ? provider.defaultBaseURL : cleanURL
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        llmProviderBenchmarkSummaries[provider] = "正在预热连接并实测 \(finalModel) 首包延迟…"
        if llmConfig.selectedProvider == provider {
            lastBenchmarkSummary = llmProviderBenchmarkSummaries[provider] ?? ""
        }
        defer { isBenchmarkingLLM = false }

        if !cleanKey.isEmpty {
            KeychainHelper.saveAPIKey(cleanKey, for: provider)
            refreshSavedKeyFlags()
        }

        var probeConfig = llmConfig
        probeConfig.selectedProvider = provider
        probeConfig.baseURL = finalURL
        probeConfig.modelName = finalModel

        do {
            let res = try await polishEngine.benchmarkLatency(config: probeConfig, apiKey: cleanKey)
            let flatSample = res.sampleOutput.replacingOccurrences(of: "\n", with: " ↵ ")
            let summary = "⚡ 实测通过（\(finalModel)）：首字 TTFT \(res.ttftMs)ms · 总耗时 \(res.totalMs)ms · 样例：「\(flatSample)」"
            llmProviderBenchmarkSummaries[provider] = summary
            if llmConfig.selectedProvider == provider {
                lastBenchmarkSummary = summary
            }
            statusBanner = "⚡ \(provider.shortName) 实测成功：首字 TTFT \(res.ttftMs)ms"
        } catch {
            let summary = "❌ 测速未通过：\(error.localizedDescription)"
            llmProviderBenchmarkSummaries[provider] = summary
            if llmConfig.selectedProvider == provider {
                lastBenchmarkSummary = summary
            }
        }
    }

    public func applyOpenAIASRPreset(baseURL: String, model: String) {
        llmConfig.openAIASRBaseURL = baseURL
        llmConfig.openAIASRModel = model
        lastOpenAIASRProbeSummary = ""
        syncASREngineConfig()
    }

    public func saveVolcSpeechAPIKey() {
        let trimmed = volcSpeechKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if CloudAuthClient.isVoucherCode(trimmed) {
            // Gracefully route pasted voucher codes into the dedicated voucher slot without clobbering own key
            doubaoVoucherInput = CloudAuthClient.normalizedVoucherCode(trimmed)
            volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
            Task { [weak self] in
                await self?.saveDoubaoVoucherCode()
            }
            return
        }
        KeychainHelper.saveVolcSpeechAPIKey(trimmed)
        volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        lastSeedASRProbeSummary = ""
        asrActivationErrors[.volcSeedASR] = nil
        if volcSpeechKeyInput.isEmpty {
            statusBanner = hasDoubaoVoucher
                ? "已清空自有豆包 API Key（当前继续使用已存兑换码）"
                : "已清空豆包语音密钥"
        } else if isUsingDoubaoVoucher {
            let remText = voucherProfile.map { String(format: "剩余 %.1f 分钟", $0.remainingMinutes) } ?? "剩余额度"
            statusBanner = "✅ 您自己的豆包 API Key 已保存（将优先用完兑换码\(remText)，用完后自动无缝切换为自有 Key）"
        } else if llmConfig.asrProvider == .volcSeedASR {
            statusBanner = "✅ 您自己的豆包 Seed-ASR 2.0 密钥已保存并生效"
        } else {
            statusBanner = "💾 豆包自有密钥已保存（尚未设为当前生效，点击「校验并切换」启用）"
        }
    }

    public func saveDoubaoVoucherCode() async {
        let trimmed = doubaoVoucherInput.trimmingCharacters(in: .whitespacesAndNewlines)
        asrActivationErrors[.volcSeedASR] = nil
        if trimmed.isEmpty {
            let err = "请先输入兑换码"
            asrActivationErrors[.volcSeedASR] = err
            statusBanner = err
            return
        }
        guard CloudAuthClient.isVoucherCode(trimmed) else {
            let err = "❌ 兑换码格式应为 TZ-XXXX-XXXX（自有密钥请填上方 API Key 输入框）"
            asrActivationErrors[.volcSeedASR] = err
            statusBanner = err
            return
        }
        let code = CloudAuthClient.normalizedVoucherCode(trimmed)
        KeychainHelper.saveDoubaoVoucherCode(code)
        doubaoVoucherInput = code
        voucherProfile = nil
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        statusBanner = "🎟️ 正在校验豆包语音兑换码 \(code)…"

        do {
            let (asrReady, profile) = try await CloudAuthClient.fetchVoucherStatus(code: code)
            voucherProfile = profile
            syncASREngineConfig()
            if profile.revoked {
                let msg = hasOwnVolcSpeechKey
                    ? "⚠️ 该兑换码（\(profile.code)）已停用，当前已自动使用您自己的豆包 API Key"
                    : "⛔ 豆包语音兑换码（\(profile.code)）已停用，请联系发放人或填入自有 API Key"
                if !hasOwnVolcSpeechKey { asrActivationErrors[.volcSeedASR] = msg }
                statusBanner = msg
                return
            }
            if profile.exhausted {
                let msg = hasOwnVolcSpeechKey
                    ? String(format: "✅ 该兑换码时长已用完（已用 %.1f / %.0f 分钟），当前已自动使用您自己的豆包 API Key", profile.usedMinutes, profile.quotaMinutes)
                    : String(format: "⛔ 豆包语音兑换码时长已用完（已用 %.1f / %.0f 分钟），请联系发放人续期或填入自有 API Key", profile.usedMinutes, profile.quotaMinutes)
                if !hasOwnVolcSpeechKey { asrActivationErrors[.volcSeedASR] = msg }
                statusBanner = msg
                return
            }
            guard asrReady else {
                let msg = "⚠️ 云端豆包语音服务暂未就绪，请稍后再试"
                asrActivationErrors[.volcSeedASR] = msg
                statusBanner = msg
                return
            }
            llmConfig.selectASRProvider(.volcSeedASR)
            syncASREngineConfig()
            let noteTag = profile.note.isEmpty ? "" : "（\(profile.note)）"
            let autoSwitchHint = hasOwnVolcSpeechKey ? " · 用完自动切回自有 Key" : ""
            lastSeedASRProbeSummary = String(
                format: "🎟️ 兑换码已激活：%@%@ · 剩余 %.1f / %.0f 分钟%@",
                profile.code, noteTag, profile.remainingMinutes, profile.quotaMinutes, autoSwitchHint
            )
            statusBanner = String(
                format: "✅ 豆包兑换码已生效（剩余 %.1f 分钟%@）",
                profile.remainingMinutes, autoSwitchHint
            )
        } catch {
            let msg = "❌ 兑换码校验失败：\(error.localizedDescription)"
            asrActivationErrors[.volcSeedASR] = msg
            statusBanner = msg
        }
    }

    public func clearDoubaoVoucherCode() {
        KeychainHelper.saveDoubaoVoucherCode("")
        doubaoVoucherInput = ""
        voucherProfile = nil
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        lastSeedASRProbeSummary = ""
        asrActivationErrors[.volcSeedASR] = nil
        statusBanner = hasOwnVolcSpeechKey
            ? "已移除兑换码，已自动切回您自己的豆包 API Key"
            : "已移除豆包语音兑换码"
    }

    public func saveOpenAIASRConfig() {
        llmConfig.openAIASRBaseURL = llmConfig.openAIASRBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if llmConfig.openAIASRBaseURL.isEmpty {
            llmConfig.openAIASRBaseURL = "https://api.openai.com/v1"
        }
        llmConfig.openAIASRModel = OpenAITranscriptionClient.migrateDeprecatedOpenAIModel(
            llmConfig.openAIASRModel,
            baseURL: llmConfig.openAIASRBaseURL
        )
        KeychainHelper.saveOpenAIASRAPIKey(openAIASRKeyInput)
        openAIASRKeyInput = KeychainHelper.loadOpenAIASROverrideKey()
        syncASREngineConfig()
        speechAuthorized = StreamingASREngine.isSpeechAuthorized
        lastOpenAIASRProbeSummary = ""
        asrActivationErrors[.openAIWhisper] = nil
        asrEngine.prewarmCloudSocketIfReady()
        let label = isGroqASRSelected ? "Groq Whisper" : "OpenAI 语音大模型"
        if hasEffectiveOpenAIASRKey {
            let keyNote = isOpenAIASRReusingLLMKey ? "（自动复用 OpenAI 密钥）" : ""
            if llmConfig.asrProvider == .openAIWhisper {
                statusBanner = "✅ \(label)（\(llmConfig.openAIASRModel)）已保存\(keyNote)"
            } else {
                statusBanner = "💾 \(label)（\(llmConfig.openAIASRModel)）已保存\(keyNote)（点击「校验并生效」启用）"
            }
        } else {
            statusBanner = "⚠️ 已保存 \(label) 接口设置，但当前尚未填入有效 API Key"
        }
    }

    public func runOpenAIASRProbe() async {
        guard !isProbingOpenAIASR else { return }
        isProbingOpenAIASR = true
        let isRealtime = OpenAITranscriptionClient.isRealtimeStreamingModel(llmConfig.openAIASRModel)
        let label = isGroqASRSelected ? "Groq Whisper" : (isRealtime ? "OpenAI 实时语音" : "OpenAI 语音")
        lastOpenAIASRProbeSummary = isRealtime
            ? "正在与 \(llmConfig.openAIASRModel) 建立 Realtime WebSocket 握手测速…"
            : "正在向 \(llmConfig.openAIASRModel) 发送 0.35s 音频实测端到端延迟…"
        defer { isProbingOpenAIASR = false }

        KeychainHelper.saveOpenAIASRAPIKey(openAIASRKeyInput)
        openAIASRKeyInput = KeychainHelper.loadOpenAIASROverrideKey()
        syncASREngineConfig()
        let effectiveKey = effectiveOpenAIASRKey

        do {
            let rttMs: Int
            if isRealtime {
                rttMs = try await OpenAIRealtimeASRClient.probeLatency(
                    baseURL: llmConfig.openAIASRBaseURL,
                    model: llmConfig.openAIASRModel,
                    apiKey: effectiveKey
                )
            } else {
                rttMs = try await OpenAITranscriptionClient.probeLatency(
                    baseURL: llmConfig.openAIASRBaseURL,
                    model: llmConfig.openAIASRModel,
                    apiKey: effectiveKey
                )
            }
            let hotCount = min(isRealtime ? 25 : 40, lexiconStore.entries.count)
            let keyMode = isOpenAIASRReusingLLMKey ? "自动复用 OpenAI Key" : "独立密钥"
            lastOpenAIASRProbeSummary = isRealtime
                ? "⚡ 实测通过（\(llmConfig.openAIASRModel)）：Realtime 握手 \(rttMs)ms · \(keyMode) · 支持边说边出字（热词 Top-\(hotCount)）"
                : "⚡ 实测通过（\(llmConfig.openAIASRModel)）：音频上传+转写 \(rttMs)ms · \(keyMode) · 将注入 Top-\(hotCount) 词库提示"
            statusBanner = "⚡ \(label) 连通成功：实测 \(rttMs)ms"
        } catch {
            lastOpenAIASRProbeSummary = "❌ \(label) 连通未通过：\(error.localizedDescription)"
        }
    }

    public func startOfflineModelDownload() {
        guard !isDownloadingOfflineModel else { return }
        isDownloadingOfflineModel = true
        offlineDownloadProgress = 0.01
        offlineDownloadStatusText = "正在初始化 886MB 离线满血包下载…"
        modelDownloader.startDownload()
    }

    public func cancelOfflineModelDownload() {
        modelDownloader.cancelDownload()
        isDownloadingOfflineModel = false
    }

    public func applyDockVisibilityPolicy() {
        let desired: NSApplication.ActivationPolicy = llmConfig.showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != desired {
            NSApp.setActivationPolicy(desired)
        }
    }

    public func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: "tz_onboarding_done_v1")
        showOnboardingSheet = false
    }

    public func runSeedASRProbe() async {
        guard !isProbingSeedASR else { return }
        isProbingSeedASR = true
        let typedOwn = volcSpeechKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typedOwn.isEmpty && !CloudAuthClient.isVoucherCode(typedOwn) {
            KeychainHelper.saveVolcSpeechAPIKey(typedOwn)
            volcSpeechKeyInput = KeychainHelper.loadVolcSpeechAPIKey()
        }
        let key = KeychainHelper.loadEffectiveDoubaoSpeechCredential(
            voucherExhaustedOrRevoked: isDoubaoVoucherExhaustedOrRevoked
        )
        asrEngine.volcSpeechAPIKey = key
        let isVoucher = CloudAuthClient.isVoucherCode(key)
        lastSeedASRProbeSummary = isVoucher
            ? "正在校验豆包语音兑换码剩余时长与云端通道…"
            : "正在通过国内直连通道实测豆包 Seed-ASR 2.0 双向流…"
        defer { isProbingSeedASR = false }

        do {
            if CloudAuthClient.isVoucherCode(key) {
                let code = CloudAuthClient.normalizedVoucherCode(key)
                let (asrReady, profile) = try await CloudAuthClient.fetchVoucherStatus(code: code)
                voucherProfile = profile
                guard asrReady else {
                    throw CloudAuthError.serverError("云端豆包语音服务暂未就绪")
                }
                guard !profile.revoked else {
                    throw CloudAuthError.serverError("该兑换码已被停用，请联系发放人")
                }
                guard !profile.exhausted else {
                    throw CloudAuthError.serverError(
                        String(format: "该兑换码时长已用完（已用 %.1f / %.0f 分钟），请联系发放人续期", profile.usedMinutes, profile.quotaMinutes)
                    )
                }
                let rttMs = try await VolcSeedASRClient.probeHandshakeLatency(
                    apiKey: code,
                    customEndpointURL: CloudAuthClient.cloudASRWSURL,
                    useBearerAuth: true
                )
                let noteTag = profile.note.isEmpty ? "" : " · \(profile.note)"
                lastSeedASRProbeSummary = String(
                    format: "🎟️ 兑换码实测通过（%@%@）：剩余 %.1f / %.0f 分钟 · 首帧 %dms",
                    profile.code, noteTag, profile.remainingMinutes, profile.quotaMinutes, rttMs
                )
                statusBanner = String(
                    format: "⚡ 豆包兑换码连通成功（剩余 %.1f 分钟 · %dms）",
                    profile.remainingMinutes, rttMs
                )
            } else {
                let rttMs = try await VolcSeedASRClient.probeHandshakeLatency(apiKey: key)
                let hotCount = min(65, lexiconStore.entries.count)
                lastSeedASRProbeSummary = "⚡ 实测通过（volc.seedasr.sauc.duration）：国内直连握手+首帧 \(rttMs)ms · 已挂载 \(hotCount) 个专属热词"
                statusBanner = "⚡ 豆包 Seed-ASR 2.0 连通成功：首帧 \(rttMs)ms"
            }
        } catch {
            lastSeedASRProbeSummary = "❌ 豆包语音连通未通过：\(error.localizedDescription)"
        }
    }

    public func runStylePreview(
        sampleText: String,
        toneProfile: AppToneProfile,
        ignoreCustomStyle: Bool = false
    ) async throws -> (output: String, ttftMs: Int, totalMs: Int, usedLocalOnly: Bool) {
        var baseConfig = llmConfig
        if ignoreCustomStyle {
            baseConfig.customStylePrompt = ""
        }
        let personalBYOKKey = KeychainHelper.loadAPIKey(for: baseConfig.selectedProvider).trimmingCharacters(in: .whitespacesAndNewlines)
        let personalFallbackPair: (config: LLMConfig, apiKey: String)? = (!personalBYOKKey.isEmpty && isOfficialCloudTrialActive)
            ? (baseConfig, personalBYOKKey)
            : nil

        var effectiveConfig = baseConfig
        var key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if isOfficialCloudTrialActive && (!polishEngine.isCloudRelayTemporarilyDegraded || personalBYOKKey.isEmpty) {
            effectiveConfig.selectedProvider = .deepseek
            effectiveConfig.baseURL = CloudAuthClient.cloudLLMBaseURL
            effectiveConfig.modelName = "typezero-engine"
            key = KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines)
        } else if key.isEmpty {
            key = personalBYOKKey
        }

        let syntheticContext: ActiveScreenContext = {
            switch toneProfile {
            case .instantMessaging:
                return ActiveScreenContext(appName: "Feishu", bundleID: "com.electron.lark", windowTitle: "", selectedText: "", precedingText: "", hasFocusedTextInput: true)
            case .emailAndFormalDoc:
                return ActiveScreenContext(appName: "Mail", bundleID: "com.apple.mail", windowTitle: "", selectedText: "", precedingText: "", hasFocusedTextInput: true)
            case .shellTerminal:
                return ActiveScreenContext(appName: "Terminal", bundleID: "com.apple.Terminal", windowTitle: "", selectedText: "", precedingText: "", hasFocusedTextInput: true)
            case .aiPromptAndNotes:
                return ActiveScreenContext(appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "", selectedText: "", precedingText: "", hasFocusedTextInput: true)
            }
        }()

        let recalled = lexiconStore.recallRelevantTerms(for: sampleText, activeWindowTitle: "", limit: 26)
        return try await polishEngine.previewStyle(
            sampleRawSpeech: sampleText,
            sceneContext: syntheticContext,
            recalledTerms: recalled,
            config: effectiveConfig,
            apiKey: key,
            personalBYOKFallback: personalFallbackPair
        )
    }

    var isStylePreviewCaptureActive: Bool {
        if case .stylePreviewRaw = ownAppRoute { return true }
        return false
    }

    var isHomeSandboxRouteActive: Bool {
        if case .homeSandbox = ownAppRoute { return true }
        return false
    }

    public func toggleStylePreviewVoiceCapture() {
        if isSessionActive {
            Task { await finishDictationSession() }
        } else {
            pendingStylePreviewVoiceCapture = true
            beginDictationSession()
        }
    }

    func resolveOwnAppDictationRoute(forceStylePreviewReplace: Bool) -> OwnAppDictationRoute {
        let app: NSApplication? = NSApp
        let responder = app?.keyWindow?.firstResponder ?? app?.mainWindow?.firstResponder
        if forceStylePreviewReplace {
            let previewBox: WeakTextViewBox? = {
                if let tv = responder as? TZIMESafeTextView, tv.editorRole == .stylePreviewRawInput {
                    return WeakTextViewBox(tv)
                }
                return nil
            }()
            stylePreviewBaseBeforeSession = stylePreviewInput
            ownAppInsertOriginUTF16 = 0
            ownAppInjectedLenUTF16 = (stylePreviewInput as NSString).length
            return .stylePreviewRaw(replaceAll: true, weakRef: previewBox)
        }

        if let tzTV = responder as? TZIMESafeTextView {
            switch tzTV.editorRole {
            case .homeSandbox:
                sandboxBaseBeforeSession = sandboxText
                ownAppInsertOriginUTF16 = (sandboxText as NSString).length
                ownAppInjectedLenUTF16 = 0
                return .homeSandbox
            case .stylePreviewRawInput:
                let sel = tzTV.selectedRange()
                stylePreviewBaseBeforeSession = tzTV.string
                ownAppInsertOriginUTF16 = sel.location
                ownAppInjectedLenUTF16 = sel.length
                return .stylePreviewRaw(replaceAll: false, weakRef: WeakTextViewBox(tzTV))
            case .standard:
                let sel = tzTV.selectedRange()
                ownAppInsertOriginUTF16 = sel.location
                ownAppInjectedLenUTF16 = sel.length
                return .focusedTextView(weakRef: WeakTextViewBox(tzTV))
            }
        }

        if let editableTV = responder as? NSTextView, editableTV.isEditable {
            let sel = editableTV.selectedRange()
            ownAppInsertOriginUTF16 = sel.location
            ownAppInjectedLenUTF16 = sel.length
            return .focusedTextView(weakRef: WeakTextViewBox(editableTV))
        }

        sandboxBaseBeforeSession = sandboxText
        ownAppInsertOriginUTF16 = (sandboxText as NSString).length
        ownAppInjectedLenUTF16 = 0
        return .homeSandbox
    }

    func applyOwnAppLiveText(_ text: String, isFinal: Bool) {
        switch ownAppRoute {
        case .homeSandbox:
            sandboxText = sandboxBaseBeforeSession + text
        case .focusedTextView(let box):
            if let tv = box.textView, tv.window != nil {
                ownAppInjectedLenUTF16 = tv.replaceSessionRange(
                    originUTF16: ownAppInsertOriginUTF16,
                    currentLengthUTF16: ownAppInjectedLenUTF16,
                    with: text
                )
            }
        case .stylePreviewRaw(let replaceAll, let box):
            if replaceAll {
                stylePreviewInput = text
                if let tv = box?.textView, tv.window != nil, tv.string != text {
                    ownAppInjectedLenUTF16 = tv.replaceSessionRange(
                        originUTF16: 0,
                        currentLengthUTF16: (tv.string as NSString).length,
                        with: text
                    )
                }
            } else if let tv = box?.textView, tv.window != nil {
                ownAppInjectedLenUTF16 = tv.replaceSessionRange(
                    originUTF16: ownAppInsertOriginUTF16,
                    currentLengthUTF16: ownAppInjectedLenUTF16,
                    with: text
                )
            } else {
                stylePreviewInput = stylePreviewBaseBeforeSession + text
            }
            if isFinal {
                isRecordingStylePreviewVoice = false
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    stylePreviewAutoRunTick += 1
                }
            }
        }
    }

    func revertOwnAppSessionText() {
        switch ownAppRoute {
        case .homeSandbox:
            sandboxText = sandboxBaseBeforeSession
        case .focusedTextView(let box):
            if let tv = box.textView, tv.window != nil {
                ownAppInjectedLenUTF16 = tv.replaceSessionRange(
                    originUTF16: ownAppInsertOriginUTF16,
                    currentLengthUTF16: ownAppInjectedLenUTF16,
                    with: ""
                )
            }
        case .stylePreviewRaw(let replaceAll, let box):
            isRecordingStylePreviewVoice = false
            if replaceAll {
                stylePreviewInput = stylePreviewBaseBeforeSession
            } else if let tv = box?.textView, tv.window != nil {
                ownAppInjectedLenUTF16 = tv.replaceSessionRange(
                    originUTF16: ownAppInsertOriginUTF16,
                    currentLengthUTF16: ownAppInjectedLenUTF16,
                    with: ""
                )
            } else {
                stylePreviewInput = stylePreviewBaseBeforeSession
            }
        }
    }

    // Core dictation lifecycle (`beginDictationSession`, `finishDictationSession`, `cancelDictationSession`,
    // `handleUserPressedSubmitEnter`, `syncASREngineConfig`) lives isolated inside:
    // `Sources/TypeZero/DictationCore/AppState+DictationCoordinator.swift`
    // Post-dictation AutoLearn observation & submit-time flush live inside:
    // `Sources/TypeZero/Core/AppState+AutoLearn.swift`

    func scheduleIdleReset(after seconds: Double) {
        idleResetTask?.cancel()
        idleResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if case .listening = self.phase { return }
            if case .polishing = self.phase { return }
            self.liveTranslationSourceDraft = ""
            self.liveTranslationSourceCorrected = false
            self.phase = .idle
        }
    }

    public var totalCharactersDictated: Int {
        history.reduce(0) { $0 + $1.characterCount }
    }

    public var totalDictationMinutes: Double {
        history.reduce(0.0) { $0 + $1.durationSeconds } / 60.0
    }

    public var averageCharactersPerMinute: Int {
        let mins = totalDictationMinutes
        guard mins > 0.05 else { return 0 }
        return Int(Double(totalCharactersDictated) / mins)
    }

    public var timeSavedMinutes: Int {
        let manualMinutes = Double(totalCharactersDictated) / 45.0
        let saved = max(0, manualMinutes - totalDictationMinutes)
        return Int(saved.rounded())
    }

    public var averagePolishLatencyMs: Int {
        guard !history.isEmpty else { return 0 }
        return history.reduce(0) { $0 + $1.polishLatencyMs } / history.count
    }

    public var activeDaysCount: Int {
        let cal = Calendar.current
        let uniqueDays = Set(history.map { cal.startOfDay(for: $0.timestamp) })
        return uniqueDays.count
    }

    public var todayCharactersDictated: Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return history
            .filter { cal.isDate($0.timestamp, inSameDayAs: today) }
            .reduce(0) { $0 + $1.characterCount }
    }

    public func dailyCountMap() -> [Date: Int] {
        let cal = Calendar.current
        var map: [Date: Int] = [:]
        for rec in history {
            let day = cal.startOfDay(for: rec.timestamp)
            map[day, default: 0] += rec.characterCount
        }
        return map
    }

    public func recentDailySeries(days: Int = 7) -> [Double] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let map = dailyCountMap()
        return (0..<days).reversed().map { offset in
            let day = cal.date(byAdding: .day, value: -offset, to: today) ?? today
            return Double(map[day] ?? 0)
        }
    }

    public func removeHistoryRecord(id: UUID) {
        history.removeAll { $0.id == id }
        saveHistory()
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let decoded = try? JSONDecoder().decode([DictationRecord].self, from: data) else { return }
        self.history = decoded
    }

    private static let persistenceIOQueue = DispatchQueue(label: "io.github.typezero.persistence.io", qos: .utility)

    func saveHistory() {
        guard !isQAPreviewInstance else { return }
        let snapshot = self.history, destURL = self.historyURL
        Self.persistenceIOQueue.async {
            do { try JSONEncoder().encode(snapshot).write(to: destURL, options: .atomic) }
            catch { ContextInjector.appendInjectionTrace("historySaveFailed err=\(error.localizedDescription.prefix(48))") }
        }
    }

    private func loadConfig() {
        if let data = try? Data(contentsOf: configURL),
           var decoded = try? JSONDecoder().decode(LLMConfig.self, from: data) {
            if !UserDefaults.standard.bool(forKey: "tz_default_inline_on_v3") {
                decoded.enableLiveInlineTyping = true
                if !isQAPreviewInstance {
                    UserDefaults.standard.set(true, forKey: "tz_default_inline_on_v3")
                }
                self.llmConfig = decoded
                saveConfig()
                return
            }
            self.llmConfig = decoded
            if !isQAPreviewInstance {
                DiagnosticTelemetryClient.shared.includeAccountIdentity = decoded.enableAccountLinkedDiagnostics
                DiagnosticTelemetryClient.shared.isEnabled = decoded.enableDiagnosticTelemetry
            }
        } else if !isQAPreviewInstance {
            UserDefaults.standard.set(true, forKey: "tz_default_inline_on_v3")
            DiagnosticTelemetryClient.shared.includeAccountIdentity = llmConfig.enableAccountLinkedDiagnostics
            DiagnosticTelemetryClient.shared.isEnabled = llmConfig.enableDiagnosticTelemetry
        }
    }

    private func saveConfig() {
        guard !isQAPreviewInstance else { return }
        DiagnosticTelemetryClient.shared.includeAccountIdentity = llmConfig.enableAccountLinkedDiagnostics
        DiagnosticTelemetryClient.shared.isEnabled = llmConfig.enableDiagnosticTelemetry
        if let data = try? JSONEncoder().encode(llmConfig) {
            try? data.write(to: configURL, options: .atomic)
        }
    }
}
