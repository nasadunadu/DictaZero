import Foundation
import AppKit
import os

/// Zero-macro Witness dependency injection hooks for deterministic DictationCoordinator state-machine & chaos tests.
/// Strictly `nil` in production (`0` runtime overhead, `0` behavioral change).
struct DictationSessionTestHooks {
    var permissionsOverride: (() -> (mic: Bool, speech: Bool, accessibility: Bool))? = nil
    var frontmostAppOverride: (() -> (bundleID: String, localizedName: String))? = nil
    var currentFrontmostAppOverride: (() -> (pid: pid_t, bundleID: String))? = nil
    var captureContextOverride: (@Sendable () -> ActiveScreenContext)? = nil
    var onDuckerMute: (() -> Void)? = nil
    var onDuckerRestore: (() -> Void)? = nil
    var startStreamingOverride: ((_ locale: String, _ hotwords: [String], _ dialogCtx: [String]) -> UInt64)? = nil
    var liveStreamingDraftOverride: (() -> String)? = nil
    var trailingSilenceOverride: (() -> Double)? = nil
    var finishStreamingOverride: ((_ expectedToken: UInt64, _ onIntermediate: @escaping @Sendable (String) -> Void) async -> (String, Double))? = nil
    var cancelStreamingOverride: (() -> Void)? = nil
    var polishOverride: ((_ raw: String, _ mode: DictationMode, _ context: ActiveScreenContext, _ config: LLMConfig) async -> (text: String, correctedSource: String?, latencyMs: Int, usedFastPath: Bool))? = nil
    var isEditableFocusOverride: (() -> Bool)? = nil
    var onInjectTextAtCursor: ((_ text: String, _ context: ActiveScreenContext) -> Void)? = nil
    var onSaveSafetyClipboard: ((_ text: String) -> Void)? = nil
    var nowOverride: (() -> Date)? = nil
    var onRecentOutputsCaptured: ((_ recentOutputs: [String]) -> Void)? = nil
    var onTelemetryEvent: ((_ event: DictationTelemetryEvent) -> Void)? = nil
}

/// Isolated Dictation Core Session Coordinator (`Sources/TypeZero/DictationCore/`).
/// Owns the entire live dictation lifecycle:
/// 1. `beginDictationSession`: 0ms mic launch + KeyDown pre-roll + parallel AX context capture + KV cache prewarm.
/// 2. `finishDictationSession`: Adaptive tail-capture grace + Non-Destructive Dual-Slot Speculative Polish
///    (including <=24-char non-fastPath utterances) + zero-SSE-throwaway atomic finalization.
/// 3. `cancelDictationSession` & `handleUserPressedSubmitEnter`: Clean abort & anti-ghost-paste guards.
/// 4. `syncASREngineConfig`: Zero-IPC cached credential sync + failover gate reset on backend switch.
extension AppState {
    /// Invoked when the user physically hits bare `Return` / `Enter` / `Cmd+Return` to send their message directly:
    /// - If live inline text is already in the box while still recording: cleanly stops dictation WITHOUT re-pasting!
    /// - If we're currently inside the 200-400ms DeepSeek polish window: immediately aborts post-polish pasting so no ghost text remains!
    func handleUserPressedSubmitEnter() {
        guard !isTypingInsideOwnApp else { return }
        if isFinalizingSession {
            userSubmittedViaEnter = true
            liveInputSession?.abortBecauseUserSubmitted()
            return
        }
        guard isSessionActive,
              llmConfig.enableLiveInlineTyping,
              activeMode == .dictate,
              let emitted = liveInputSession?.currentText,
              !emitted.isEmpty else {
            return
        }
        let didUseCloudASR = asrEngine.activeSessionUsesCloudSeedASR
        userSubmittedViaEnter = true
        isSessionActive = false
        activeDictationASRToken = 0
        hotkeyMonitor.syncRecordingState(false)
        if let cancelOverride = testHooks?.cancelStreamingOverride {
            cancelOverride()
        } else {
            asrEngine.cancel()
        }
        if didUseCloudASR {
            handleCloudASRSessionSucceeded()
        }
        if let restoreHook = testHooks?.onDuckerRestore {
            restoreHook()
        } else {
            audioDucker.restoreIfNeeded()
        }
        AudioLevelBus.shared.reset()
        liveInputSession?.abortBecauseUserSubmitted()
        liveInputSession = nil
        ContextInjector.reschedulePendingClipboardRestoreIfNeeded()
        petControllerIfLoaded?.notifyDictationFinished()
        phase = .idle
        ContextInjector.appendInjectionTrace("submitEnter app=\(activeContext.bundleID) stoppedLiveSession emitted=\(emitted.count)")
    }

    public func cancelDictationSession() {
        guard isSessionActive else { return }
        isSessionActive = false
        userSubmittedViaEnter = false
        activeDictationASRToken = 0
        idleResetTask?.cancel()
        idleResetTask = nil
        llmKeepAliveTask?.cancel()
        llmKeepAliveTask = nil
        hotkeyMonitor.syncRecordingState(false)
        if let cancelOverride = testHooks?.cancelStreamingOverride {
            cancelOverride()
        } else {
            asrEngine.cancel()
        }
        if let restoreHook = testHooks?.onDuckerRestore {
            restoreHook()
        } else {
            audioDucker.restoreIfNeeded()
        }
        AudioLevelBus.shared.reset()
        if activeMode != .translate {
            if isTypingInsideOwnApp {
                revertOwnAppSessionText()
            } else if let emitted = liveInputSession?.currentText,
                      !emitted.isEmpty,
                      ContextInjector.isTargetAppStillFrontmost(
                        for: activeContext,
                        currentFrontApp: testHooks?.currentFrontmostAppOverride?() ?? testHooks?.frontmostAppOverride.map { (0, $0().bundleID) }
                      ) {
                ContextInjector.sendCleanBackspaces(count: emitted.count)
            }
        }
        isRecordingStylePreviewVoice = false
        liveTranslationSourceDraft = ""
        liveTranslationSourceCorrected = false
        liveInputSession = nil
        ContextInjector.reschedulePendingClipboardRestoreIfNeeded()
        petControllerIfLoaded?.notifyDictationFinished()
        phase = .idle
        playSubtleCue("Funk", volume: 0.22)
    }

    public func syncASREngineConfig() {
        asrEngine.enableWhisperAGC = llmConfig.enableWhisperAGC
        asrEngine.enableInstantMicWarmStandby = llmConfig.enableInstantMicWarmStandby
        asrEngine.speechLocale = llmConfig.speechLocale
        asrEngine.preferredInputDeviceUID = llmConfig.preferredMicDeviceUID
        asrEngine.asrProvider = llmConfig.asrProvider
        asrEngine.volcSpeechAPIKey = KeychainHelper.loadEffectiveDoubaoSpeechCredential(
            voucherExhaustedOrRevoked: isDoubaoVoucherExhaustedOrRevoked
        )
        asrEngine.useCloudTrialRelay = isOfficialCloudTrialActive
        asrEngine.cloudTrialJWT = KeychainHelper.loadCloudJWT()
        asrEngine.openAIASRBaseURL = llmConfig.openAIASRBaseURL
        asrEngine.openAIASRModel = llmConfig.openAIASRModel
        asrEngine.openAIASRAPIKey = effectiveOpenAIASRKey

        let fingerprint = "\(llmConfig.asrProvider.rawValue)|\(isOfficialCloudTrialActive)|\(asrEngine.volcSpeechAPIKey.count)|\(asrEngine.openAIASRBaseURL)|\(asrEngine.openAIASRModel)"
        if !lastSyncedASREngineFingerprint.isEmpty && lastSyncedASREngineFingerprint != fingerprint {
            cloudASRFailoverGate.reset()
            if isShowingCloudASRFailoverBanner {
                if statusBanner.hasPrefix("✈️ ") {
                    statusBanner = ""
                }
                isShowingCloudASRFailoverBanner = false
            }
        }
        lastSyncedASREngineFingerprint = fingerprint
    }

    public func beginDictationSession(mode requestedMode: DictationMode = .dictate) {
        guard !isSessionActive, !isFinalizingSession else {
            hotkeyMonitor.syncRecordingState(isSessionActive)
            return
        }

        stopMicTest()
        idleResetTask?.cancel()
        idleResetTask = nil

        if let permOverride = testHooks?.permissionsOverride {
            let perms = permOverride()
            micAuthorized = perms.mic
            speechAuthorized = perms.speech
            accessibilityGranted = perms.accessibility
        } else if !micAuthorized || !speechAuthorized || !accessibilityGranted {
            refreshPermissionStatus()
        }

        if !micAuthorized || !speechAuthorized {
            pendingStylePreviewVoiceCapture = false
            hotkeyMonitor.syncRecordingState(false)
            if testHooks != nil {
                phase = !micAuthorized
                    ? .error(message: "请在系统设置→麦克风中允许 TypeZero")
                    : .error(message: "请在系统设置→语音识别中允许 TypeZero")
                scheduleIdleReset(after: 2.8)
                return
            }
            StreamingASREngine.requestPermissions { [weak self] mic, speech in
                guard let self else { return }
                self.micAuthorized = mic
                self.speechAuthorized = speech
                if !mic {
                    self.phase = .error(message: "请在系统设置→麦克风中允许 TypeZero")
                    self.scheduleIdleReset(after: 2.8)
                } else if !speech {
                    self.phase = .error(message: "请在系统设置→语音识别中允许 TypeZero")
                    self.scheduleIdleReset(after: 2.8)
                }
            }
            return
        }

        let frontBundle: String
        let frontName: String
        let frontPID: pid_t
        if let appOverride = testHooks?.frontmostAppOverride {
            let info = appOverride()
            frontBundle = info.bundleID
            frontName = info.localizedName
            frontPID = 0
        } else {
            let frontApp = NSWorkspace.shared.frontmostApplication
            frontBundle = frontApp?.bundleIdentifier ?? ""
            frontName = frontApp?.localizedName ?? ""
            frontPID = frontApp?.processIdentifier ?? 0
        }
        let wantStylePreviewReplace = (requestedMode != .translate) && pendingStylePreviewVoiceCapture
        pendingStylePreviewVoiceCapture = false
        isTypingInsideOwnApp = (frontBundle == "io.github.typezero.macos") || wantStylePreviewReplace
        if !isTypingInsideOwnApp && !accessibilityGranted {
            hotkeyMonitor.syncRecordingState(false)
            phase = .error(message: "请在系统设置→辅助功能中开启 TypeZero 才能写入外部输入框")
            scheduleIdleReset(after: 2.6)
            return
        }

        if requestedMode == .translate {
            let savedKey = (testHooks != nil ? apiKeyInput : KeychainHelper.loadAPIKey(for: llmConfig.selectedProvider)).trimmingCharacters(in: .whitespacesAndNewlines)
            let canTranslate = isOfficialCloudTrialActive
                || !savedKey.isEmpty
                || PolishEngine.isKeylessLocalEndpoint(llmConfig.baseURL)
            if !canTranslate {
                hotkeyMonitor.syncRecordingState(false)
                phase = .error(message: "语音翻译需先开启超级 VIP 或配置文字大模型")
                scheduleIdleReset(after: 2.8)
                return
            }
        }

        // 1. 0.0ms INSTANT visual + audio feedback & immediate mic stream launch (ZERO synchronous IPC or CoreAudio stall on MainActor!)
        userSubmittedViaEnter = false
        isSessionActive = true
        ContextInjector.cancelPendingClipboardRestore()
        hotkeyMonitor.syncRecordingState(true)
        lastOwnAppPetTypedText = ""
        liveTranslationSourceDraft = ""
        liveTranslationSourceCorrected = false
        petControllerIfLoaded?.notifyDictationStarted()
        if isTypingInsideOwnApp {
            ownAppRoute = resolveOwnAppDictationRoute(forceStylePreviewReplace: wantStylePreviewReplace)
            isRecordingStylePreviewVoice = isStylePreviewCaptureActive
        } else {
            ownAppRoute = .homeSandbox
            isRecordingStylePreviewVoice = false
        }

        let fastInitialContext = ActiveScreenContext(
            appName: frontName,
            bundleID: frontBundle,
            windowTitle: "",
            selectedText: "",
            precedingText: "",
            hasFocusedTextInput: frontBundle != "com.apple.finder",
            targetPID: frontPID
        )
        activeContext = fastInitialContext
        activeMode = requestedMode
        let micAlreadyWarm = asrEngine.isMicWarmRunning
        AudioLevelBus.shared.reset(captureReady: micAlreadyWarm)
        let session: LiveInputSession? = (requestedMode == .dictate && llmConfig.enableLiveInlineTyping)
            ? LiveInputSession(context: fastInitialContext)
            : nil
        liveInputSession = session
        phase = .listening(livePreview: "", mode: requestedMode)

        // 2. Zero-wait mic start FIRST (BEFORE audioDucker sync CoreAudio queries, Keychain, or LLM prewarm!)
        // Launch ASR streaming immediately (~0.2ms using in-memory lexicon + history + clipboard)
        // so the very first syllable is NEVER delayed by CoreAudio output muting or AX inspection.
        syncASREngineConfig()
        let sessionNow = testHooks?.nowOverride?() ?? Date()
        let localeID = (requestedMode == .translate) ? translationSourceOption.asrLocale : llmConfig.speechLocale
        let entriesSnapshot = lexiconStore.entries
        let effectiveBundleForHistory = isTypingInsideOwnApp ? (Bundle.main.bundleIdentifier ?? "io.github.typezero.macos") : frontBundle
        if let latestRecord = history.first {
            activeSessionPrevGapSec = max(0, Int(sessionNow.timeIntervalSince(latestRecord.timestamp)))
            let prevBundle = (latestRecord.targetBundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            activeSessionSameAppAsPrev = !prevBundle.isEmpty && prevBundle == effectiveBundleForHistory.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        } else {
            activeSessionPrevGapSec = -1
            activeSessionSameAppAsPrev = false
        }
        // Strict TTL + same-app isolation: walking away (>120s) or switching apps NEVER leaks prior text into ASR `dialog_ctx`!
        let recentSnippets = DictationCoreContract.selectFreshHistorySnippets(
            from: history,
            activeBundleID: effectiveBundleForHistory,
            now: sessionNow,
            limit: 2
        )
        let ownSandboxSnapshot: String = {
            guard isTypingInsideOwnApp else { return "" }
            if isStylePreviewCaptureActive { return "" }
            if isHomeSandboxRouteActive { return String(sandboxText.suffix(140)) }
            if let tv = (NSApp.keyWindow?.firstResponder ?? NSApp.mainWindow?.firstResponder) as? NSTextView {
                return String(tv.string.suffix(140))
            }
            return ""
        }()
        let personalizationEnabled = llmConfig.personalization.isEnabled
        let shortClipboardHint: String = (personalizationEnabled && llmConfig.personalization.allowClipboardContextHint)
            ? Self.extractSafeClipboardContextHint(from: .general)
            : ""

        // Immediate scene-aware hotword ranking + dialog_ctx from fast in-memory sources (<0.2ms) -> instant mic open!
        let immediateHint = ([frontName, shortClipboardHint, ownSandboxSnapshot] + recentSnippets).joined(separator: " ")
        var topTerms: [String]
        if personalizationEnabled {
            let liveCachedTerms = llmConfig.personalization.enableLiveScreenContext
                ? liveContextHarvester.cachedTerms(forBundleID: frontBundle)
                : []
            topTerms = PersonalLexiconStore.rankSceneHotwords(
                from: entriesSnapshot,
                activeDomain: fastInitialContext.sceneDomain,
                contextHint: immediateHint,
                liveTerms: liveCachedTerms,
                enabledPacks: llmConfig.personalization.enabledDomainPacks,
                recentContextTexts: recentSnippets,
                limit: 64
            )
        } else {
            topTerms = PersonalLexiconStore.rankHotwords(from: entriesSnapshot, contextHint: immediateHint, limit: 64)
        }
        if personalizationEnabled,
           llmConfig.personalization.allowClipboardContextHint,
           shortClipboardHint.count >= 2,
           shortClipboardHint.count <= 14,
           !shortClipboardHint.contains(" "),
           !topTerms.contains(where: { $0.caseInsensitiveCompare(shortClipboardHint) == .orderedSame }) {
            topTerms.insert(shortClipboardHint, at: 0)
        }
        var dialogCtxItems: [String] = []
        let cleanOwnPre = ownSandboxSnapshot.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanOwnPre.isEmpty {
            dialogCtxItems.append(String(cleanOwnPre.suffix(100)))
        }
        for snippet in recentSnippets.prefix(2) {
            let s = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty {
                dialogCtxItems.append(String(s.suffix(100)))
            }
        }
        let cappedDialogCtx = Array(dialogCtxItems.prefix(2))
        activeSessionDialogCtxChars = cappedDialogCtx.reduce(0) { $0 + $1.count }
        if let startOverride = testHooks?.startStreamingOverride {
            activeDictationASRToken = startOverride(localeID, topTerms, cappedDialogCtx)
        } else {
            activeDictationASRToken = asrEngine.startStreamingAsync(
                localeIdentifier: localeID,
                contextualStrings: topTerms,
                dialogContext: cappedDialogCtx
            )
        }

        // Mute system output & prewarm LLM connection in parallel AFTER `startStreamingAsync` is already running!
        // Note: Start cue ("Tink") fires in `asrEngine.onCaptureReady` the exact millisecond hardware delivers real audio
        // so the user never starts speaking during Apple Silicon's ~215ms cold-start mic wakeup!
        if llmConfig.enableAutoMuteDuringDictation {
            if let muteHook = testHooks?.onDuckerMute {
                muteHook()
            } else {
                audioDucker.muteIfNeeded()
            }
        }

        let currentBaseURL = llmConfig.baseURL
        let currentKey = KeychainHelper.loadAPIKey(for: llmConfig.selectedProvider)
        let useCloudRelayNow = isOfficialCloudTrialActive && (!polishEngine.isCloudRelayTemporarilyDegraded || currentKey.isEmpty)
        let didDispatchKVPrewarm = polishEngine.prewarmPrefixCacheIfNeeded(
            config: llmConfig,
            apiKey: currentKey,
            isCloudTrialRelay: useCloudRelayNow
        )
        if !didDispatchKVPrewarm {
            let warmURL = useCloudRelayNow ? CloudAuthClient.cloudLLMBaseURL : currentBaseURL
            let warmKey = useCloudRelayNow ? KeychainHelper.loadCloudJWT() : currentKey
            polishEngine.prewarmConnection(baseURL: warmURL, apiKey: warmKey)
        }

        // Mid-recording HTTP/2 TLS keep-alive pulse every 5.5s so gateway idle timeouts never close the warm socket during 10-30s speeches!
        llmKeepAliveTask?.cancel()
        if llmConfig.formattingStyle != .verbatimLocal && (!currentKey.isEmpty || useCloudRelayNow) {
            let keepAliveURL = useCloudRelayNow ? CloudAuthClient.cloudLLMBaseURL : currentBaseURL
            let keepAliveKey = useCloudRelayNow ? KeychainHelper.loadCloudJWT() : currentKey
            llmKeepAliveTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 5_500_000_000)
                    guard !Task.isCancelled else { break }
                    let stillRecording = await MainActor.run { self?.isSessionActive == true }
                    guard stillRecording else { break }
                    self?.polishEngine.prewarmConnection(baseURL: keepAliveURL, apiKey: keepAliveKey)
                }
            }
        }

        // 3. In parallel, inspect active AX input-box context in background for Pass-2 LLM & rewrite-selection mode.
        let contextCaptureHook = testHooks?.captureContextOverride
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let fullCtx = contextCaptureHook?() ?? ContextInjector.captureCurrentContext()
            session?.updateContext(fullCtx)

            DispatchQueue.main.async {
                guard let self, self.isSessionActive else { return }
                self.activeContext = fullCtx
                if self.activeMode == .dictate && !fullCtx.selectedText.isEmpty && !self.isStylePreviewCaptureActive {
                    self.activeMode = .rewriteSelection
                    self.phase = .listening(livePreview: "", mode: .rewriteSelection)
                }
            }
        }
    }

    public func finishDictationSession() async {
        guard isSessionActive, !isFinalizingSession else { return }
        isFinalizingSession = true
        var didRestoreDuckerInBody = false
        defer {
            isFinalizingSession = false
            ContextInjector.reschedulePendingClipboardRestoreIfNeeded()
            if !didRestoreDuckerInBody {
                if let restoreHook = testHooks?.onDuckerRestore {
                    restoreHook()
                } else {
                    audioDucker.restoreIfNeeded()
                }
            }
            petControllerIfLoaded?.notifyDictationFinished()
        }
        hotkeyMonitor.syncRecordingState(false)
        llmKeepAliveTask?.cancel()
        llmKeepAliveTask = nil

        // Prepare effective LLM config & context snapshots upfront so Speculative Parallel Polish can fire at `t = 0ms`!
        let snapshotContext = activeContext
        let snapshotMode = activeMode
        let snapshotSourceLang = translationSourceOption
        let snapshotTargetLang = llmConfig.translationTargetLanguage
        let finishNow = testHooks?.nowOverride?() ?? Date()
        let effectiveBundleForRecent = isTypingInsideOwnApp ? (Bundle.main.bundleIdentifier ?? "io.github.typezero.macos") : snapshotContext.bundleID
        let recentTexts = Array(
            DictationCoreContract.selectFreshHistorySnippets(
                from: history,
                activeBundleID: effectiveBundleForRecent,
                now: finishNow,
                limit: 2
            ).reversed()
        )
        testHooks?.onRecentOutputsCaptured?(recentTexts)
        let recentCtxCharsTotal = min(110, recentTexts.joined(separator: " ｜ ").count)
        let personalBYOKKey = KeychainHelper.loadAPIKey(for: llmConfig.selectedProvider).trimmingCharacters(in: .whitespacesAndNewlines)
        let personalFallbackPair: (config: LLMConfig, apiKey: String)? = (!personalBYOKKey.isEmpty && isOfficialCloudTrialActive)
            ? (llmConfig, personalBYOKKey)
            : nil

        var effectiveConfig = llmConfig
        effectiveConfig.customStylePrompt = resolvedEffectiveStylePrompt(for: snapshotContext)
        let personalizationEnabledSnapshot = llmConfig.personalization.isEnabled
        let enabledPacksSnapshot = personalizationEnabledSnapshot ? llmConfig.personalization.enabledDomainPacks : []
        let liveTermsSnapshot = (personalizationEnabledSnapshot && llmConfig.personalization.enableLiveScreenContext)
            ? liveContextHarvester.cachedTerms(forBundleID: snapshotContext.bundleID)
            : []
        var key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if isOfficialCloudTrialActive && (!polishEngine.isCloudRelayTemporarilyDegraded || personalBYOKKey.isEmpty) {
            effectiveConfig.selectedProvider = .deepseek
            effectiveConfig.baseURL = CloudAuthClient.cloudLLMBaseURL
            effectiveConfig.modelName = "typezero-engine"
            key = KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines)
        } else if key.isEmpty {
            key = personalBYOKKey
        }
        let frozenConfig = effectiveConfig
        let frozenKey = key
        let frozenPersonalFallback = personalFallbackPair
        let templateSpec = DictationTemplateSpec(from: frozenConfig)
        let localSenseVoiceFlag = asrEngine.isUsingSenseVoice
        let lexiconRevisionSnapshot = lexiconStore.revision

        let isStylePreviewRoute = isStylePreviewCaptureActive
        let isHomeSandboxRoute = isHomeSandboxRouteActive

        @MainActor
        final class SpecCorrectedSourceBox {
            var byDraft: [String: String] = [:]
        }
        let specCorrectedBox = SpecCorrectedSourceBox()

        func makeSpeculativeTask(for candidateDraft: String) -> DualSlotSpeculativePolisher.LaunchResult {
            if isStylePreviewRoute {
                return (nil, "", "skip-style-preview-raw")
            }
            if asrEngine.activeSessionUsesOpenAIASR {
                return (nil, "", "skip-openai")
            }
            let clean = candidateDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                return (nil, "", "skip-empty")
            }
            guard snapshotMode == .translate || templateSpec.formattingStyle != .verbatimLocal else {
                return (nil, "", "skip-verbatim")
            }
            guard !frozenKey.isEmpty || PolishEngine.isKeylessLocalEndpoint(frozenConfig.baseURL) else {
                return (nil, "", "skip-nokey")
            }

            let specRecalled: [LexiconEntry] = personalizationEnabledSnapshot
                ? lexiconStore.recallRelevantTermsForScene(
                    rawTranscript: clean,
                    activeDomain: snapshotContext.sceneDomain,
                    activeWindowTitle: snapshotContext.windowTitle,
                    enabledPacks: enabledPacksSnapshot,
                    liveTerms: liveTermsSnapshot,
                    recentContextTexts: recentTexts,
                    limit: 26
                )
                : lexiconStore.recallRelevantTerms(
                    for: clean,
                    activeWindowTitle: snapshotContext.windowTitle,
                    limit: 26
                )
            let specIsCloudASR = asrEngine.activeSessionUsesAnyCloudASR

            // Skip network speculative task ONLY when 0ms local fast-bypass will already handle this clean short phrase.
            // All other utterances (including <=24-char sentences with fillers/edits/custom style) launch at t=0ms in parallel with ASR!
            if snapshotMode == .dictate && templateSpec.enableFastBypassForShortPhrases {
                let specLocalFixed = PolishEngine.applyInstantLocalDictionary(
                    clean,
                    entries: specRecalled,
                    context: snapshotContext,
                    config: frozenConfig,
                    stripPeriod: false,
                    revision: lexiconRevisionSnapshot
                )
                if PolishEngine.canBypassCloudPolish(
                    locallyFixed: specLocalFixed,
                    recalledTerms: specRecalled,
                    formattingStyle: templateSpec.formattingStyle,
                    isHighAccuracyLocalASR: localSenseVoiceFlag,
                    isPunctuatedCloudASR: specIsCloudASR,
                    hasCustomStyle: !templateSpec.customStylePrompt.isEmpty
                ) {
                    return (nil, "", "skip-fastbypass")
                }
            }

            let engine = polishEngine
            let polishHook = testHooks?.polishOverride
            let task = Task<DualSlotSpeculativePolisher.Outcome, Never> {
                guard !Task.isCancelled else { return ("", 0, 0, false) }
                let t0 = DispatchTime.now()
                let res: (text: String, correctedSource: String?, latencyMs: Int, usedFastPath: Bool)
                if let polishHook {
                    res = await polishHook(clean, snapshotMode, snapshotContext, frozenConfig)
                } else {
                    res = await engine.polishWithMetadata(
                        rawTranscript: clean,
                        mode: snapshotMode,
                        screenContext: snapshotContext,
                        recalledTerms: specRecalled,
                        recentOutputs: recentTexts,
                        config: frozenConfig,
                        apiKey: frozenKey,
                        isHighAccuracyLocalASR: localSenseVoiceFlag,
                        isPunctuatedCloudASR: specIsCloudASR,
                        personalBYOKFallback: frozenPersonalFallback,
                        translationSource: snapshotSourceLang,
                        translationTarget: snapshotTargetLang,
                        onCorrectedSource: nil,
                        onStreamChunk: nil
                    )
                }
                if snapshotMode == .translate, let corrected = res.correctedSource, !corrected.isEmpty {
                    await MainActor.run {
                        specCorrectedBox.byDraft[clean] = corrected
                    }
                }
                let tot = Int((DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000)
                return (res.text, res.latencyMs, tot, res.usedFastPath)
            }
            return (task, clean, "launched")
        }

        // Stage 1 (`t = 0ms`): Launch Slot 1 (primary) speculative full-prompt polish immediately on stop trigger & flush tail PCM!
        let stopTriggeredAt = DispatchTime.now()
        let dualSpec = DualSlotSpeculativePolisher()
        let initialDraft = testHooks?.liveStreamingDraftOverride?() ?? asrEngine.currentLiveStreamingDraft
        dualSpec.setPrimary(makeSpeculativeTask(for: initialDraft), launchOffsetMs: 0)
        asrEngine.flushPendingCloudAudioOnStop()

        // Adaptive tail-capture grace window locked by DictationCoreContract:
        // Keeps full 110ms protection when stopping mid-syllable while trimming dead air to 0ms/55ms after pauses.
        let trailingSilence = testHooks?.trailingSilenceOverride?() ?? asrEngine.currentTrailingSilenceSeconds
        if testHooks == nil {
            let graceNs = DictationCoreContract.tailCaptureGraceNanoseconds(trailingSilenceSec: trailingSilence)
            try? await Task.sleep(nanoseconds: graceNs)
        }

        let allowLatePatchableSuppression = (snapshotMode == .dictate && !isStylePreviewRoute && PolishEngine.isGuardedPatchReuseEnabled)

        func recalledLexiconTokenSet(for text: String) -> Set<String> {
            let entries: [LexiconEntry] = personalizationEnabledSnapshot
                ? lexiconStore.recallRelevantTermsForScene(
                    rawTranscript: text,
                    activeDomain: snapshotContext.sceneDomain,
                    activeWindowTitle: snapshotContext.windowTitle,
                    enabledPacks: enabledPacksSnapshot,
                    liveTerms: liveTermsSnapshot,
                    recentContextTexts: recentTexts,
                    limit: 26
                )
                : lexiconStore.recallRelevantTerms(
                    for: text,
                    activeWindowTitle: snapshotContext.windowTitle,
                    limit: 26
                )
            var tokens = Set<String>()
            for e in entries {
                let t = e.term.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { tokens.insert(t) }
                for a in e.aliases {
                    let ca = a.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !ca.isEmpty { tokens.insert(ca) }
                }
            }
            return tokens
        }

        // Stage 2: If trailing syllable arrived during grace, feed Slot 2 (`tailHedge`) WITHOUT killing Slot 1!
        let postGraceDraft = testHooks?.liveStreamingDraftOverride?() ?? asrEngine.currentLiveStreamingDraft
        if !postGraceDraft.isEmpty {
            let stage2Ms = Int((DispatchTime.now().uptimeNanoseconds - stopTriggeredAt.uptimeNanoseconds) / 1_000_000)
            let lateTokens = (allowLatePatchableSuppression && stage2Ms >= DictationCoreContract.lateHedgeSuppressElapsedMs)
                ? recalledLexiconTokenSet(for: postGraceDraft)
                : []
            dualSpec.offerIntermediateTail(
                draft: postGraceDraft,
                launchOffsetMs: stage2Ms,
                allowLatePatchableSuppression: allowLatePatchableSuppression,
                recalledLexiconTerms: lateTokens,
                builder: makeSpeculativeTask
            )
        }

        isSessionActive = false
        let capturedDictationToken = activeDictationASRToken
        let asrSourceLabel = asrEngine.activeASRSourceLabel
        let sessionUsedPunctuatedCloudASR = asrEngine.activeSessionUsesAnyCloudASR
        if asrEngine.activeSessionUsesOpenAIASR {
            phase = .polishing(rawText: "云端语音转写中…", mode: snapshotMode)
        }
        let asrFinishStart = DispatchTime.now()
        var finalASRLanded = false
        var hedgeTasks: [Task<Void, Never>] = []
        let scheduleIntermediate: @Sendable (String) -> Void = { intermediateText in
            Task { @MainActor in
                guard !finalASRLanded else { return }
                let t = Task { @MainActor in
                    guard !Task.isCancelled, !finalASRLanded else { return }
                    let ms = Int((DispatchTime.now().uptimeNanoseconds - stopTriggeredAt.uptimeNanoseconds) / 1_000_000)
                    let lateTokens = (allowLatePatchableSuppression && ms >= DictationCoreContract.lateHedgeSuppressElapsedMs)
                        ? recalledLexiconTokenSet(for: intermediateText)
                        : []
                    dualSpec.offerIntermediateTail(
                        draft: intermediateText,
                        launchOffsetMs: ms,
                        allowLatePatchableSuppression: allowLatePatchableSuppression,
                        recalledLexiconTerms: lateTokens,
                        builder: makeSpeculativeTask
                    )
                }
                hedgeTasks.append(t)
            }
        }
        let (rawText, duration): (String, Double) = if let finishOverride = testHooks?.finishStreamingOverride {
            await finishOverride(capturedDictationToken, scheduleIntermediate)
        } else {
            await asrEngine.finishStreaming(expectedToken: capturedDictationToken, onIntermediateDraft: scheduleIntermediate)
        }
        finalASRLanded = true
        hedgeTasks.forEach { $0.cancel() }
        let finPathLabel = (testHooks != nil) ? "local" : asrEngine.lastFinalizationPath
        activeDictationASRToken = 0
        didRestoreDuckerInBody = true
        if let restoreHook = testHooks?.onDuckerRestore {
            restoreHook()
        } else {
            audioDucker.restoreIfNeeded()
        }
        let asrFinishMs = Int((DispatchTime.now().uptimeNanoseconds - asrFinishStart.uptimeNanoseconds) / 1_000_000)
        guard !rawText.isEmpty else {
            dualSpec.cancelAll()
            AudioLevelBus.shared.reset()
            if isTypingInsideOwnApp {
                revertOwnAppSessionText()
            } else {
                _ = liveInputSession?.updateLiveText("")
            }
            liveInputSession = nil
            if case .error = phase {
                // Preserve error banner emitted by asrEngine.onTokenizedError
            } else {
                phase = .idle
            }
            return
        }

        if isStylePreviewRoute {
            dualSpec.cancelAll()
            AudioLevelBus.shared.reset()
            let cleanSampleRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            applyOwnAppLiveText(cleanSampleRaw, isFinal: true)
            liveInputSession = nil
            playSubtleCue("Pop", volume: 0.24)
            phase = .idle
            return
        }

        let tailFixed = PolishEngine.applyInstantLocalDictionary(
            rawText,
            entries: lexiconStore.entries,
            context: activeContext,
            config: llmConfig,
            stripPeriod: true,
            revision: lexiconStore.revision
        )
        if isTypingInsideOwnApp && llmConfig.enableLiveInlineTyping && activeMode == .dictate {
            applyOwnAppLiveText(tailFixed, isFinal: false)
        }

        let recalled: [LexiconEntry] = personalizationEnabledSnapshot
            ? lexiconStore.recallRelevantTermsForScene(
                rawTranscript: rawText,
                activeDomain: activeContext.sceneDomain,
                activeWindowTitle: activeContext.windowTitle,
                enabledPacks: enabledPacksSnapshot,
                liveTerms: liveTermsSnapshot,
                recentContextTexts: recentTexts,
                limit: 26
            )
            : lexiconStore.recallRelevantTerms(
                for: rawText,
                activeWindowTitle: activeContext.windowTitle,
                limit: 26
            )
        if frozenKey.isEmpty
            && !PolishEngine.isKeylessLocalEndpoint(frozenConfig.baseURL)
            && frozenConfig.formattingStyle != .verbatimLocal {
            statusBanner = "⚠️ 当前生效的「\(frozenConfig.selectedProvider.shortName)」尚未填入 API Key，本次仅执行本地词库纠偏"
        }

        if snapshotMode == .translate {
            liveTranslationSourceDraft = tailFixed
            liveTranslationSourceCorrected = false
        }
        phase = .polishing(rawText: tailFixed, mode: snapshotMode)

        let translateSourceCallback: (@MainActor (String, Bool) -> Void)?
        if snapshotMode == .translate {
            translateSourceCallback = { @MainActor [weak self] corrected, isComplete in
                guard let self else { return }
                let clean = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clean.isEmpty else { return }
                self.liveTranslationSourceDraft = clean
                if isComplete {
                    self.liveTranslationSourceCorrected = true
                }
            }
        } else {
            translateSourceCallback = nil
        }

        var didStreamViaSSE = false
        var finalText: String
        var resolvedCorrectedSource: String? = nil
        let polishMs: Int
        let llmTotalMs: Int
        let usedFastPath: Bool
        var specStatus = dualSpec.skipReason
        var specLaunchedDraft = dualSpec.latestLaunchedDraft
        var specSlotLabel = "none"
        var specLaunchMs = dualSpec.latestLaunchedMs

        func tryGuardedPatchFallback() async -> GuardedPatchReuseResult? {
            guard PolishEngine.isGuardedPatchReuseEnabled, snapshotMode == .dictate, !isStylePreviewRoute else { return nil }
            let candidates = dualSpec.patchCandidates()
            guard candidates.contains(where: { Self.patchableSpecDiffKinds.contains(PolishEngine.classifySpeculativeDiff(specDraft: $0.draft, finalASR: rawText).missKind) }) else {
                return nil
            }
            var recalledTokens = Set<String>()
            for e in recalled {
                let t = e.term.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { recalledTokens.insert(t) }
                for a in e.aliases { let ca = a.trimmingCharacters(in: .whitespacesAndNewlines); if !ca.isEmpty { recalledTokens.insert(ca) } }
            }
            return await Self.resolveGuardedPatchFallback(
                candidates: candidates,
                finalASR: rawText,
                recalledLexiconTerms: recalledTokens
            )
        }

        // Resolution: Check Non-Destructive Dual-Slot match BEFORE opening a fresh SSE stream so already-finished
        // speculative results land immediately with 0ms extra network wait!
        if let matched = dualSpec.selectMatchingSlot(for: rawText) {
            liveInputSession?.haltPacerForAtomicFinalize()
            specLaunchedDraft = matched.matchedDraft
            let matchedLaunchMs = matched.launchMs
            let specRes = await matched.task.value
            dualSpec.cancelAll()
            if !specRes.text.isEmpty {
                finalText = specRes.text
                if snapshotMode == .translate, let specCorrected = specCorrectedBox.byDraft[matched.matchedDraft], !specCorrected.isEmpty {
                    resolvedCorrectedSource = specCorrected
                    liveTranslationSourceDraft = specCorrected
                    liveTranslationSourceCorrected = true
                }
                polishMs = specRes.latencyMs
                llmTotalMs = specRes.usedFastPath ? 0 : specRes.totalMs
                usedFastPath = specRes.usedFastPath
                specStatus = matched.slotName
                specSlotLabel = (matched.slotName == "hit-hedge") ? "hedge" : "primary"
                specLaunchMs = matchedLaunchMs
            } else {
                let fallbackRes: (text: String, correctedSource: String?, latencyMs: Int, usedFastPath: Bool)
                if let polishHook = testHooks?.polishOverride {
                    fallbackRes = await polishHook(rawText, activeMode, activeContext, frozenConfig)
                } else {
                    fallbackRes = await polishEngine.polishWithMetadata(
                        rawTranscript: rawText,
                        mode: activeMode,
                        screenContext: activeContext,
                        recalledTerms: recalled,
                        recentOutputs: recentTexts,
                        config: frozenConfig,
                        apiKey: frozenKey,
                        isHighAccuracyLocalASR: localSenseVoiceFlag,
                        isPunctuatedCloudASR: sessionUsedPunctuatedCloudASR,
                        personalBYOKFallback: frozenPersonalFallback,
                        translationSource: snapshotSourceLang,
                        translationTarget: snapshotTargetLang,
                        onCorrectedSource: translateSourceCallback,
                        onStreamChunk: nil
                    )
                }
                finalText = fallbackRes.text
                resolvedCorrectedSource = fallbackRes.correctedSource
                if snapshotMode == .translate, let corrected = fallbackRes.correctedSource, !corrected.isEmpty {
                    liveTranslationSourceDraft = corrected
                    liveTranslationSourceCorrected = true
                }
                polishMs = fallbackRes.latencyMs
                llmTotalMs = fallbackRes.usedFastPath ? 0 : polishEngine.lastPolishTotalMs
                usedFastPath = fallbackRes.usedFastPath
                specStatus = "empty-retry"
            }
        } else if let patched = await tryGuardedPatchFallback() {
            liveInputSession?.haltPacerForAtomicFinalize()
            dualSpec.cancelAll()
            finalText = patched.text
            polishMs = patched.latencyMs
            llmTotalMs = patched.totalMs
            usedFastPath = patched.usedFastPath
            specStatus = "hit-patched-\(patched.kind)"
            specSlotLabel = "patched"
            specLaunchedDraft = patched.draft
            specLaunchMs = patched.launchMs
        } else {
            let hadActiveSpec = dualSpec.hasAnyActiveTask
            dualSpec.cancelAll()

            let canStreamSSELive = !isTypingInsideOwnApp
                && llmConfig.enableLiveInlineTyping
                && activeMode == .dictate
                && (liveInputSession?.prepareForSSEPolishStream() == true)
            var streamedOwnAppBuffer = ""

            let freshRes: (text: String, correctedSource: String?, latencyMs: Int, usedFastPath: Bool)
            if let polishHook = testHooks?.polishOverride {
                freshRes = await polishHook(rawText, activeMode, activeContext, frozenConfig)
                if let corrected = freshRes.correctedSource {
                    translateSourceCallback?(corrected, true)
                }
            } else {
                freshRes = await polishEngine.polishWithMetadata(
                    rawTranscript: rawText,
                    mode: activeMode,
                    screenContext: activeContext,
                    recalledTerms: recalled,
                    recentOutputs: recentTexts,
                    config: frozenConfig,
                    apiKey: frozenKey,
                    isHighAccuracyLocalASR: localSenseVoiceFlag,
                    isPunctuatedCloudASR: sessionUsedPunctuatedCloudASR,
                    personalBYOKFallback: frozenPersonalFallback,
                    translationSource: snapshotSourceLang,
                    translationTarget: snapshotTargetLang,
                    onCorrectedSource: translateSourceCallback,
                    onStreamChunk: { [weak self] chunk, isFirst in
                        guard let self else { return }
                        if self.isTypingInsideOwnApp && self.llmConfig.enableLiveInlineTyping && snapshotMode != .translate {
                            if isFirst {
                                streamedOwnAppBuffer = chunk
                            } else {
                                streamedOwnAppBuffer += chunk
                            }
                            self.applyOwnAppLiveText(streamedOwnAppBuffer, isFinal: false)
                            didStreamViaSSE = true
                        } else if canStreamSSELive {
                            self.liveInputSession?.consumeSSEChunk(chunk)
                            didStreamViaSSE = true
                        }
                    }
                )
            }
            finalText = freshRes.text
            resolvedCorrectedSource = freshRes.correctedSource
            if snapshotMode == .translate, let corrected = freshRes.correctedSource, !corrected.isEmpty {
                liveTranslationSourceDraft = corrected
                liveTranslationSourceCorrected = true
            }
            polishMs = freshRes.latencyMs
            llmTotalMs = freshRes.usedFastPath ? 0 : polishEngine.lastPolishTotalMs
            usedFastPath = freshRes.usedFastPath
            if hadActiveSpec {
                specStatus = "miss-twopass-fixed"
            }
        }

        let prePasteMs = Int((DispatchTime.now().uptimeNanoseconds - stopTriggeredAt.uptimeNanoseconds) / 1_000_000)
        let polishGuardHit = usedFastPath ? "none" : polishEngine.lastPolishGuardHit
        let effectiveRecentCtxChars = (snapshotMode == .dictate && rawText.count < DictationCoreContract.shortUtteranceRecentContextMinCoreChars)
            ? 0
            : recentCtxCharsTotal
        let diffMeta = PolishEngine.classifySpeculativeDiff(specDraft: specLaunchedDraft, finalASR: rawText)
        let relSilMs = max(0, Int((trailingSilence * 1000.0).rounded()))
        let prevGapSec = activeSessionPrevGapSec
        let sameAppFlag = activeSessionSameAppAsPrev ? 1 : 0
        let dialogCtxCharsSnap = activeSessionDialogCtxChars
        let emitTimingTrace: (Int) -> Void = { finalizeMs in
            ContextInjector.appendInjectionTrace("timing provider=\(frozenConfig.selectedProvider.rawValue) model=\(frozenConfig.modelName) asr=\(asrSourceLabel) spec=\(specStatus) specSlot=\(specSlotLabel) specLaunchMs=\(specLaunchMs) missKind=\(diffMeta.missKind) editLen=\(diffMeta.editLen) relSilMs=\(relSilMs) finPath=\(finPathLabel) draft=\(specLaunchedDraft.count) chars=\(rawText.count) finalPreTrim=\(finalText.count) gapSec=\(prevGapSec) sameApp=\(sameAppFlag) dialogCtx=\(dialogCtxCharsSnap) recentCtx=\(effectiveRecentCtxChars) guard=\(polishGuardHit) asrMs=\(asrFinishMs) ttftMs=\(polishMs) llmTotalMs=\(llmTotalMs) e2ePrePasteMs=\(prePasteMs) finalizeMs=\(finalizeMs) fastPath=\(usedFastPath)")
        }

        finalText = Self.applySearchBoxCompactTrimIfNeeded(
            finalText,
            context: activeContext,
            config: llmConfig,
            mode: snapshotMode
        )

        guard !finalText.isEmpty else {
            emitTimingTrace(0)
            liveInputSession = nil
            if snapshotMode == .translate {
                let hasPreservedSource = !liveTranslationSourceDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                phase = .error(message: hasPreservedSource ? "翻译响应未完整返回，已保留识别原文，请重试" : "翻译失败，请检查超级 VIP 或大模型配置")
                scheduleIdleReset(after: 2.8)
            } else {
                phase = .idle
            }
            return
        }

        if isOfficialCloudTrialActive {
            Task { [weak self] in
                await self?.refreshCloudAccount(triggerGraduationIfEnded: true)
            }
        } else if isUsingDoubaoVoucher && llmConfig.asrProvider == .volcSeedASR {
            Task { [weak self] in
                await self?.refreshVoucherStatusIfApplicable(notifyUserOnLowOrExhausted: true)
            }
        }

        let finalizeStart = DispatchTime.now()
        var landedInInput = true
        var finalizeBranchName = "directPaste"
        var finalizeEmittedChars = 0
        var finalizeBoxLen = -1
        if userSubmittedViaEnter {
            ContextInjector.appendInjectionTrace("finalize app=\(activeContext.bundleID) branch=abortedUserSubmitInAppState final=\(finalText.count)")
            finalizeBranchName = "abortedUserSubmitInAppState"
            landedInInput = true
        } else if isTypingInsideOwnApp {
            applyOwnAppLiveText(finalText, isFinal: true)
            if finalText.hasPrefix(lastOwnAppPetTypedText) {
                let tail = String(finalText.dropFirst(lastOwnAppPetTypedText.count))
                if !tail.isEmpty {
                    PetVoiceBridge.shared.enqueueTypedText(tail)
                }
            } else if lastOwnAppPetTypedText.isEmpty {
                PetVoiceBridge.shared.enqueueTypedText(finalText)
            }
            lastOwnAppPetTypedText = finalText
            finalizeBranchName = isHomeSandboxRoute ? "ownAppSandbox" : "ownAppEditor"
        } else if didStreamViaSSE {
            let sseLanded = liveInputSession?.finishSSEPolishStream(with: finalText) ?? false
            if let summary = liveInputSession?.lastFinalizeSummary {
                finalizeBranchName = summary.branch
                finalizeEmittedChars = summary.emittedChars
                finalizeBoxLen = summary.boxLen
            } else {
                finalizeBranchName = "sseStream"
            }
            landedInInput = sseLanded
        } else if llmConfig.enableLiveInlineTyping && activeMode == .dictate {
            landedInInput = liveInputSession?.finalizeAfterKeyRelease(with: finalText) ?? false
            if let summary = liveInputSession?.lastFinalizeSummary {
                finalizeBranchName = summary.branch
                finalizeEmittedChars = summary.emittedChars
                finalizeBoxLen = summary.boxLen
            }
        } else {
            let resolvedCurrentFront: (pid: pid_t, bundleID: String)? = {
                if let curOverride = testHooks?.currentFrontmostAppOverride {
                    return curOverride()
                }
                if let startOverride = testHooks?.frontmostAppOverride {
                    return (0, startOverride().bundleID)
                }
                return nil
            }()
            let stillSameTargetApp = ContextInjector.isTargetAppStillFrontmost(
                for: activeContext,
                currentFrontApp: resolvedCurrentFront
            )
            let canEditNow: Bool
            if !stillSameTargetApp {
                canEditNow = false
            } else if let editOverride = testHooks?.isEditableFocusOverride {
                canEditNow = editOverride()
            } else if testHooks == nil && ContextInjector.hasExplicitNonEditableFocusNow() {
                canEditNow = false
            } else {
                canEditNow = ContextInjector.isLikelyEditableFocusNow() || activeContext.hasFocusedTextInput
            }
            if canEditNow {
                if let injectHook = testHooks?.onInjectTextAtCursor {
                    injectHook(finalText, activeContext)
                } else {
                    ContextInjector.injectTextAtCursor(finalText, in: activeContext)
                }
                finalizeBranchName = "directPaste"
            } else {
                if let clipHook = testHooks?.onSaveSafetyClipboard {
                    clipHook(finalText)
                } else {
                    ContextInjector.saveToSafetyClipboard(finalText)
                }
                finalizeBranchName = stillSameTargetApp ? "safetyClipboard" : "focusSwitchedSafety"
                landedInInput = false
            }
        }
        let finalizeMs = Int((DispatchTime.now().uptimeNanoseconds - finalizeStart.uptimeNanoseconds) / 1_000_000)
        emitTimingTrace(finalizeMs)
        let e2eMs = Int((DispatchTime.now().uptimeNanoseconds - stopTriggeredAt.uptimeNanoseconds) / 1_000_000)

        let telemetryEvent = DictationTelemetryEvent(
            appVer: currentAppVersion,
            appBuild: DiagnosticTelemetryClient.currentAppBuildLabel,
            osVer: DiagnosticTelemetryClient.currentOSVersionLabel,
            arch: DiagnosticTelemetryClient.currentArchLabel,
            mode: snapshotMode.rawValue,
            asr: asrSourceLabel,
            llmProvider: frozenConfig.selectedProvider.rawValue,
            model: frozenConfig.modelName,
            style: frozenConfig.formattingStyle.rawValue,
            hasCustomStyle: !frozenConfig.normalizedCustomStylePrompt.isEmpty,
            liveInline: llmConfig.enableLiveInlineTyping,
            warmStandby: llmConfig.enableInstantMicWarmStandby,
            appBundle: isTypingInsideOwnApp ? (Bundle.main.bundleIdentifier ?? "io.github.typezero.macos") : activeContext.bundleID,
            gapSec: activeSessionPrevGapSec,
            sameApp: activeSessionSameAppAsPrev,
            dialogCtxChars: activeSessionDialogCtxChars,
            recentCtxChars: effectiveRecentCtxChars,
            precedingChars: activeContext.precedingText.count,
            selectedChars: activeContext.selectedText.count,
            asrRawChars: rawText.count,
            draftChars: specLaunchedDraft.count,
            emittedChars: finalizeEmittedChars,
            boxLen: finalizeBoxLen,
            finalChars: finalText.count,
            durationMs: max(0, Int(duration * 1000.0)),
            asrMs: asrFinishMs,
            ttftMs: polishMs,
            llmTotalMs: llmTotalMs,
            e2eMs: e2eMs,
            fastPath: usedFastPath,
            specStatus: specStatus,
            guardHit: polishGuardHit,
            finalizeBranch: finalizeBranchName,
            landed: landedInInput
        )
        if let telemetryHook = testHooks?.onTelemetryEvent {
            telemetryHook(telemetryEvent)
        } else if !isQAPreviewInstance {
            DiagnosticTelemetryClient.shared.record(telemetryEvent)
        }

        if llmConfig.personalization.isEnabled {
            let trulyUsedTerms = recalled.filter { finalText.localizedCaseInsensitiveContains($0.term) }
            if !trulyUsedTerms.isEmpty {
                lexiconStore.recordTermHits(trulyUsedTerms, in: activeContext.sceneDomain)
            }
        }

        // Voice Teach-in Loop: when user selected wrong text and pressed Fn to fix it, permanently learn the correction!
        if activeMode == .rewriteSelection && llmConfig.enableAutoLearn {
            if let taught = lexiconStore.learnFromSelectionRewrite(selectedText: activeContext.selectedText, rewrittenText: finalText) {
                statusBanner = "✨ 语音纠偏已永久记入词库：「\(taught.wrong)」➔「\(taught.corrected)」"
            }
        }

        let finalTranslationSourceDraft: String = {
            let cleanCorrected = resolvedCorrectedSource?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return cleanCorrected.isEmpty ? tailFixed : cleanCorrected
        }()

        let record = DictationRecord(
            rawTranscript: rawText,
            polishedText: finalText,
            durationSeconds: duration,
            polishLatencyMs: polishMs,
            targetAppName: isTypingInsideOwnApp ? (isHomeSandboxRoute ? "TypeZero 试音沙盒" : "TypeZero 编辑框") : activeContext.appName,
            mode: activeMode,
            matchedTerms: recalled.prefix(5).map(\.term),
            translationSummary: (snapshotMode == .translate)
                ? "\(snapshotSourceLang.displayName) → \(snapshotTargetLang.displayName)"
                : nil,
            correctedSource: (snapshotMode == .translate) ? finalTranslationSourceDraft : nil,
            targetBundleID: isTypingInsideOwnApp ? Bundle.main.bundleIdentifier : activeContext.bundleID,
            sceneDomain: activeContext.sceneDomain,
            inputKind: activeContext.inputKind,
            siteHint: activeContext.siteHint.isEmpty ? nil : activeContext.siteHint
        )
        let retentionLimit = max(0, llmConfig.historyRetentionLimit)
        if retentionLimit == 0 {
            if !history.isEmpty {
                history.removeAll()
            }
        } else {
            history.insert(record, at: 0)
            if history.count > retentionLimit {
                history = Array(history.prefix(retentionLimit))
            }
        }
        saveHistory()
        handleCompletedDictationForPersonalization(record: record, activeDomain: activeContext.sceneDomain)

        liveInputSession = nil
        if testHooks == nil {
            playSubtleCue("Pop", volume: 0.26)
        }

        if !landedInInput {
            phase = .savedToClipboard(textPreview: "已暂存剪贴板 · Cmd+V 粘贴")
            scheduleIdleReset(after: 2.6)
        } else {
            phase = .completed(
                finalText: finalText,
                latencyMs: polishMs,
                mode: snapshotMode,
                sourceDraft: (snapshotMode == .translate) ? finalTranslationSourceDraft : ""
            )
            scheduleIdleReset(after: snapshotMode == .translate ? 3.8 : 0.35)
            if snapshotMode != .translate && llmConfig.enableAutoLearn {
                scheduleAutoLearnObservation(
                    injectedText: finalText,
                    expectedBundleID: activeContext.bundleID,
                    wasInsideSandbox: isHomeSandboxRoute
                )
            }
        }
    }

    struct GuardedPatchReuseResult: Sendable {
        let text: String, latencyMs: Int, totalMs: Int, usedFastPath: Bool, kind: String, draft: String, launchMs: Int
    }

    nonisolated private static let patchableSpecDiffKinds: Set<String> = DictationCoreContract.patchableSpecDiffKinds

    nonisolated private static func awaitOutcomeWithBudget(
        _ task: Task<DualSlotSpeculativePolisher.Outcome, Never>,
        budget: Duration
    ) async -> DualSlotSpeculativePolisher.Outcome? {
        guard budget > .zero else { return nil }
        return await withCheckedContinuation { (cont: CheckedContinuation<DualSlotSpeculativePolisher.Outcome?, Never>) in
            let gate = OSAllocatedUnfairLock(initialState: false)
            let claim: @Sendable () -> Bool = { gate.withLock { done in defer { done = true }; return !done } }
            let timerTask = Task { try? await Task.sleep(for: budget); if claim() { cont.resume(returning: nil) } }
            Task { let v = await task.value; timerTask.cancel(); if claim() { cont.resume(returning: v) } }
        }
    }

    nonisolated static func resolveGuardedPatchFallback(
        candidates: [DualSlotSpeculativePolisher.PatchCandidate],
        finalASR: String,
        recalledLexiconTerms: Set<String>,
        waitBudgetMs: Int = 120,
        inFlightMinElapsedMs: Int = 350
    ) async -> GuardedPatchReuseResult? {
        let deadline = ContinuousClock.now + .milliseconds(waitBudgetMs)
        for cand in candidates {
            let diff = PolishEngine.classifySpeculativeDiff(specDraft: cand.draft, finalASR: finalASR)
            guard patchableSpecDiffKinds.contains(diff.missKind) else { continue }
            let outcome: DualSlotSpeculativePolisher.Outcome? = if let done = cand.completedOutcome {
                done
            } else if cand.elapsedMs >= inFlightMinElapsedMs {
                await awaitOutcomeWithBudget(cand.task, budget: deadline - ContinuousClock.now)
            } else {
                nil
            }
            if let out = outcome, !out.text.isEmpty,
               let patched = PolishEngine.guardedPatchReuse(specDraft: cand.draft, finalASR: finalASR, specOutput: out.text, recalledLexiconTerms: recalledLexiconTerms) {
                return GuardedPatchReuseResult(text: patched.output, latencyMs: out.latencyMs, totalMs: out.usedFastPath ? 0 : out.totalMs, usedFastPath: out.usedFastPath, kind: patched.kind, draft: cand.draft, launchMs: cand.launchMs)
            }
        }
        return nil
    }

    /// Extracts a non-sensitive proper-noun hint from pasteboard ONLY when explicitly opted in,
    /// filtering out password-manager concealed items, OTP verification codes, API keys, tokens, URLs, and emails.
    public static func extractSafeClipboardContextHint(from pasteboard: NSPasteboard) -> String {
        let typeNames = (pasteboard.pasteboardItems ?? []).flatMap { $0.types.map(\.rawValue) }
        let raw = pasteboard.string(forType: .string) ?? ""
        return extractSafeClipboardContextHint(rawString: raw, typeNames: typeNames)
    }

    public static func extractSafeClipboardContextHint(rawString: String, typeNames: [String]) -> String {
        let concealedMarkers = [
            "concealedtype", "transienttype", "autogeneratedtype",
            "onepassword", "transientpasteboardtype", "keeweb", "bitwarden", "keychain"
        ]
        for rawType in typeNames {
            let lowerType = rawType.lowercased()
            if concealedMarkers.contains(where: { lowerType.contains($0) }) {
                return ""
            }
        }
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 36,
              !trimmed.contains("\n"), !trimmed.contains("\r"), !trimmed.contains("\t") else {
            return ""
        }
        let lower = trimmed.lowercased()
        let forbiddenPrefixes = ["sk-", "pk-", "ghp_", "gho_", "github_pat_", "gsk_", "aiza", "tz-", "tzv-", "eyj", "bearer ", "http://", "https://"]
        if forbiddenPrefixes.contains(where: { lower.hasPrefix($0) }) || lower.contains("@") || lower.contains("://") {
            return ""
        }
        let digitCount = trimmed.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
        let nonSepCount = max(1, trimmed.filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }.count)
        if digitCount == nonSepCount || digitCount >= 4 || Double(digitCount) / Double(nonSepCount) >= 0.40 {
            return ""
        }
        let isAllASCII = trimmed.unicodeScalars.allSatisfy(\.isASCII)
        if isAllASCII && !trimmed.contains(" ") {
            let hasUpper = trimmed.contains { $0.isUppercase }
            let hasLower = trimmed.contains { $0.isLowercase }
            let hasSymOrDigit = trimmed.contains { $0.isNumber || $0 == "_" || $0 == "-" || $0 == "+" || $0 == "/" || $0 == "=" }
            if trimmed.count >= 12 && hasSymOrDigit && (hasUpper || hasLower) {
                return ""
            }
            if trimmed.count >= 16 && hasUpper && hasLower {
                return ""
            }
        }
        return trimmed
    }
}
