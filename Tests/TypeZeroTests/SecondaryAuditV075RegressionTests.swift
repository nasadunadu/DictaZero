import Foundation
import AppKit
import CryptoKit
import Testing
@testable import TypeZeroKit

@Suite("Secondary Audit v0.7.5 Regression Suite", .tags(.t1, .flow, .boundary, .error))
struct SecondaryAuditV075RegressionTests {

    // MARK: - 1. User Original Text Prefix/Suffix Protection

    @Test("Fuzzy box reconciliation preserves user prefixes/suffixes and rejects unrelated input boxes")
    func fuzzyBoxPreservesPrefixSuffixAndRejectsMismatch() {
        let draft = "今天我们讨论发布计划"
        let final = "今天我们讨论发布计划。"

        // Codex reproduction #1: "备注：今天我们讨论发版计划"
        let case1 = "备注：今天我们讨论发版计划"
        #expect(LiveInputSession.isApproximateDraftInBox(boxText: case1, alreadyEmitted: draft) == false)
        #expect(
            LiveInputSession.buildFuzzyTailMergedReplacement(boxText: case1, alreadyEmitted: draft, finalText: final)
                == "备注：今天我们讨论发布计划。"
        )

        // Codex reproduction #2: "客户甲：今天我们讨论发布计画"
        let case2 = "客户甲：今天我们讨论发布计画"
        #expect(LiveInputSession.isApproximateDraftInBox(boxText: case2, alreadyEmitted: draft) == false)
        #expect(
            LiveInputSession.buildFuzzyTailMergedReplacement(boxText: case2, alreadyEmitted: draft, finalText: final)
                == "客户甲：今天我们讨论发布计划。"
        )

        // Mid-document insertion with both prefix and suffix
        let midBox = "会议纪要：今天我们讨论发版计划（待确认）"
        #expect(LiveInputSession.isApproximateDraftInBox(boxText: midBox, alreadyEmitted: draft) == false)
        #expect(
            LiveInputSession.buildFuzzyTailMergedReplacement(boxText: midBox, alreadyEmitted: draft, finalText: "今天我们讨论发布计划")
                == "会议纪要：今天我们讨论发布计划（待确认）"
        )

        // Switched to a completely unrelated non-empty input box in the same app -> must NOT match any replace path
        let unrelatedBox = "这是一段完全无关的重要合同原文"
        #expect(LiveInputSession.buildMergedBoxReplacement(boxText: unrelatedBox, alreadyEmitted: draft, finalText: final) == nil)
        #expect(LiveInputSession.buildFuzzyTailMergedReplacement(boxText: unrelatedBox, alreadyEmitted: draft, finalText: final) == nil)
        #expect(LiveInputSession.isApproximateDraftInBox(boxText: unrelatedBox, alreadyEmitted: draft) == false)
    }

    // MARK: - 2. Target App PID Focus Switch & Clipboard Snapshot Integrity

    @Test("Mid-session app switch diverts final paste to Safety Clipboard instead of writing into wrong app")
    @MainActor
    func midSessionAppSwitchDivertsToSafetyClipboard() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_audit_focus_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: dir, resultingItemURL: nil) }

        let state = AppState(forQAPreview: true, isolatedStorageDirectory: dir)
        state.llmConfig.enableLiveInlineTyping = false
        state.llmConfig.useOfficialCloudTrial = false
        state.apiKeyInput = "sk-test"

        var injectedCount = 0
        var savedSafetyText = ""
        var capturedTelemetry: DictationTelemetryEvent?

        state.testHooks = DictationSessionTestHooks(
            permissionsOverride: { (true, true, true) },
            frontmostAppOverride: { ("com.apple.Notes", "Notes") },
            currentFrontmostAppOverride: { (9999, "com.apple.Safari") },
            captureContextOverride: {
                ActiveScreenContext(
                    appName: "Notes",
                    bundleID: "com.apple.Notes",
                    windowTitle: "Draft",
                    selectedText: "",
                    precedingText: "",
                    hasFocusedTextInput: true,
                    targetPID: 1234
                )
            },
            onDuckerMute: {},
            onDuckerRestore: {},
            startStreamingOverride: { _, _, _ in 42 },
            liveStreamingDraftOverride: { "测试跨应用焦点切换防护" },
            trailingSilenceOverride: { 0.35 },
            finishStreamingOverride: { _, _ in ("测试跨应用焦点切换防护", 0.8) },
            polishOverride: { raw, _, _, _ in (raw + "。", nil, 15, false) },
            isEditableFocusOverride: { true },
            onInjectTextAtCursor: { _, _ in injectedCount += 1 },
            onSaveSafetyClipboard: { txt in savedSafetyText = txt },
            onTelemetryEvent: { ev in capturedTelemetry = ev }
        )

        state.beginDictationSession(mode: .dictate)
        try? await Task.sleep(nanoseconds: 30_000_000)
        await state.finishDictationSession()

        #expect(injectedCount == 0)
        #expect(savedSafetyText == "测试跨应用焦点切换防护。")
        #expect(capturedTelemetry?.landed == false)
        #expect(capturedTelemetry?.finalizeBranch == "focusSwitchedSafety")
    }

    @Test("PasteboardSnapshot restores empty pasteboard to empty and flags >maxBytes payloads as incomplete")
    func pasteboardSnapshotEmptyRestoreAndOversizeGuard() {
        let pb = NSPasteboard(name: NSPasteboard.Name("io.github.typezero.test.\(UUID().uuidString)"))
        pb.clearContents()

        let emptySnap = ContextInjector.capturePasteboardSnapshot(pb)
        #expect(emptySnap.wasOriginallyEmpty == true)
        #expect(emptySnap.isComplete == true)

        pb.setString("临时听写粘贴内容", forType: .string)
        #expect(pb.string(forType: .string) == "临时听写粘贴内容")

        ContextInjector.restorePasteboardSnapshot(pb, snapshot: emptySnap)
        #expect((pb.pasteboardItems ?? []).isEmpty || pb.string(forType: .string) == nil)

        // Oversized payload exceeding maxBytes must report isComplete == false
        pb.clearContents()
        let bigData = Data(repeating: 0x41, count: 512)
        pb.setData(bigData, forType: .string)
        let cappedSnap = ContextInjector.capturePasteboardSnapshot(pb, maxBytes: 128)
        #expect(cappedSnap.wasOriginallyEmpty == false)
        #expect(cappedSnap.isComplete == false)
        pb.releaseGlobally()
    }

    // MARK: - 3. LLM Stream Completion & Factual / Negation / Short-Question Invariants

    @Test("PolishEngine blocks premature EOF truncation, amount/version mutation, negation drop, and short Q&A answering")
    func polishEngineSemanticAndTruncationGuards() async {
        struct Scenario {
            let name: String
            let rawInput: String
            let sseBody: String
            let expectedFinal: String
            let expectedGuard: String
        }

        let fullSentence = "今天我们要做完测试，千万不要发布到正式环境。"
        let scenarios: [Scenario] = [
            Scenario(
                name: "complete control",
                rawInput: fullSentence,
                sseBody: "data: {\"choices\":[{\"delta\":{\"content\":\"\(fullSentence)\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
                expectedFinal: fullSentence,
                expectedGuard: "none"
            ),
            Scenario(
                name: "premature EOF without [DONE] or stop",
                rawInput: fullSentence,
                sseBody: "data: {\"choices\":[{\"delta\":{\"content\":\"今天我们要做完测试，\"}}]}\n\n",
                expectedFinal: fullSentence,
                expectedGuard: "streamTruncatedRevert"
            ),
            Scenario(
                name: "truncated by finish_reason=length",
                rawInput: fullSentence,
                sseBody: "data: {\"choices\":[{\"delta\":{\"content\":\"今天我们要做完测试，\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n",
                expectedFinal: fullSentence,
                expectedGuard: "streamTruncatedRevert"
            ),
            Scenario(
                name: "Chinese numeral amount mutation (1050 -> 1500)",
                rawInput: "本次报销金额是一千零五十元。",
                sseBody: "data: {\"choices\":[{\"delta\":{\"content\":\"本次报销金额是一千五百元。\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
                expectedFinal: "本次报销金额是一千零五十元。",
                expectedGuard: "numericFactGuard"
            ),
            Scenario(
                name: "Negation polarity drop (不要发布 -> 要发布)",
                rawInput: "今天不要发布到正式环境。",
                sseBody: "data: {\"choices\":[{\"delta\":{\"content\":\"今天要发布到正式环境。\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
                expectedFinal: "今天不要发布到正式环境。",
                expectedGuard: "negationGuard"
            ),
            Scenario(
                name: "Version mutation (v0.7.5 -> v0.7.4)",
                rawInput: "请核对当前包版本 v0.7.5 是否完成签名。",
                sseBody: "data: {\"choices\":[{\"delta\":{\"content\":\"请核对当前包版本 v0.7.4 是否完成签名。\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
                expectedFinal: "请核对当前包版本 v0.7.5 是否完成签名。",
                expectedGuard: "versionFactGuard"
            ),
            Scenario(
                name: "Short question answered by assistant (你是谁？)",
                rawInput: "你是谁？",
                sseBody: "data: {\"choices\":[{\"delta\":{\"content\":\"我是人工智能助手。\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
                expectedFinal: "你是谁？",
                expectedGuard: "antiSubst"
            ),
            Scenario(
                name: "Short 4-char question answered with shared subject (几点开会？)",
                rawInput: "几点开会？",
                sseBody: "data: {\"choices\":[{\"delta\":{\"content\":\"今天下午开会。\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
                expectedFinal: "几点开会？",
                expectedGuard: "questionGuard"
            )
        ]

        for sc in scenarios {
            let (session, base) = StubURLProtocol.makeSession { _ in
                .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sc.sseBody.utf8))
            }
            defer { StubURLProtocol.unregister(baseURL: base) }

            var cfg = LLMConfig.default
            cfg.baseURL = "\(base)/v1"
            cfg.enableFastBypassForShortPhrases = false
            cfg.stripTrailingPeriodInChatApps = false

            let engine = PolishEngine(customTransportSession: session)
            let res = await engine.polishWithMetadata(
                rawTranscript: sc.rawInput,
                mode: .dictate,
                screenContext: .empty,
                recalledTerms: [],
                recentOutputs: [],
                config: cfg,
                apiKey: "sk-test"
            )
            #expect(res.text == sc.expectedFinal, "Scenario '\(sc.name)' produced '\(res.text)' instead of '\(sc.expectedFinal)'")
            #expect(engine.lastPolishGuardHit == sc.expectedGuard, "Scenario '\(sc.name)' hit '\(engine.lastPolishGuardHit)' instead of '\(sc.expectedGuard)'")
        }

        // Verify legitimate ITN conversion & polite formal negation & A-not-A question polish pass with zero false positives
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "本次报销金额是一千零五十元。",
                llmOutput: "本次报销金额是 1,050 元。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "今天千万不要发布到正式环境。",
                llmOutput: "今天切勿发布到正式环境。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "我们明天下午开会好不好？",
                llmOutput: "我们明天下午开会吧？"
            ).guardHit == "none"
        )
    }

    // MARK: - 4. Clipboard Privacy, Anonymous Telemetry, Provider Validation & Trace Isolation

    @Test("Clipboard hint defaults off, rejects secrets/OTPs/concealed items, and isolates test trace logs")
    @MainActor
    func privacyGuardsAndNonDestructiveProviderValidation() async throws {
        // 1. Default off
        #expect(PersonalizationConfig.default.allowClipboardContextHint == false)
        #expect(LLMConfig.default.enableAccountLinkedDiagnostics == false)

        // 2. Secret / OTP / concealed filtering even when opted in
        #expect(AppState.extractSafeClipboardContextHint(rawString: "TypeZero", typeNames: ["org.nspasteboard.ConcealedType"]) == "")
        #expect(AppState.extractSafeClipboardContextHint(rawString: "839201", typeNames: ["public.utf8-plain-text"]) == "")
        #expect(AppState.extractSafeClipboardContextHint(rawString: "sk-live-98a7bc65def", typeNames: ["public.utf8-plain-text"]) == "")
        #expect(AppState.extractSafeClipboardContextHint(rawString: "TZ-ABCD-1234", typeNames: ["public.utf8-plain-text"]) == "")
        #expect(AppState.extractSafeClipboardContextHint(rawString: "user@example.com", typeNames: ["public.utf8-plain-text"]) == "")
        #expect(AppState.extractSafeClipboardContextHint(rawString: "CoHear", typeNames: ["public.utf8-plain-text"]) == "CoHear")

        // 3. Anonymous telemetry bucketing & payload flag
        #expect(DiagnosticTelemetryClient.coarseAppCategory(for: "com.tencent.xinWeChat") == "im")
        #expect(DiagnosticTelemetryClient.coarseAppCategory(for: "com.company.secret-erp") == "other")
        let ev = DictationTelemetryEvent(
            appVer: "0.7.5", appBuild: "53", osVer: "15.4", arch: "arm64", mode: "dictate",
            asr: "volc", llmProvider: "deepseek", model: "deepseek-flash", style: "structured",
            hasCustomStyle: false, liveInline: true, warmStandby: false, appBundle: "com.company.secret-erp",
            gapSec: 10, sameApp: true, dialogCtxChars: 0, recentCtxChars: 0, precedingChars: 0,
            selectedChars: 0, asrRawChars: 6, draftChars: 6, emittedChars: 6, boxLen: 6, finalChars: 6,
            durationMs: 600, asrMs: 180, ttftMs: 140, llmTotalMs: 220, e2eMs: 240,
            fastPath: false, specStatus: "none", guardHit: "none", finalizeBranch: "exactMatch", landed: true
        )
        let anonEv = DiagnosticTelemetryClient.shared.anonymizedEvent(ev)
        #expect(anonEv.appBundle == "other")
        let anonData = try #require(DiagnosticTelemetryClient.encodePayload(deviceId: "anon-1234567890abcdef", events: [anonEv], anonymous: true))
        let anonStr = String(data: anonData, encoding: .utf8) ?? ""
        #expect(anonStr.contains("\"anonymous\":true"))
        #expect(!anonStr.contains("secret-erp"))

        // 4. Trace log under test runner must NOT point to user's real ~/Library/Application Support/TypeZero
        let traceURL = try #require(ContextInjector.resolvedTraceLogURL())
        #expect(!traceURL.path.contains("/Library/Application Support/TypeZero/"))

        // 5. Failed provider connectivity validation must NOT overwrite active provider config
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_prov_guard_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: dir, resultingItemURL: nil) }

        let state = AppState(forQAPreview: true, isolatedStorageDirectory: dir)
        state.llmConfig.selectedProvider = .deepseek
        state.llmConfig.modelName = "deepseek-flash"
        state.llmConfig.providerModels[LLMProviderOption.deepseek.rawValue] = "deepseek-flash"

        let (failSession, failBase) = StubURLProtocol.makeSession { _ in
            .init(status: 401, headers: [:], body: Data("{\"error\":\"unauthorized\"}".utf8))
        }
        defer { StubURLProtocol.unregister(baseURL: failBase) }

        #expect(PolishEngine.isKeylessLocalEndpoint("https://api.example.invalid/v1") == false)
        _ = failSession
        let ok = await state.activateLLMProvider(.custom, baseURL: "http://127.0.0.1:1/v1", modelName: "broken-model", apiKey: "sk-bad")
        #expect(ok == false)
        #expect(state.llmConfig.selectedProvider == .deepseek)
        #expect(state.llmConfig.modelName == "deepseek-flash")
        #expect(state.llmConfig.providerModels[LLMProviderOption.custom.rawValue] != "broken-model")
    }

    // MARK: - 5. Updater Mirror Hash Failover, Platform Version, Identity Check, Rollback & Offline Model Check

    @Test("AppUpdater fails over on primary SHA-256 corruption, honors macos.version, checks staged bundle, and validates tokens.txt")
    func updaterMirrorCorruptionFailoverAndBundleChecks() async throws {
        let goodPayload = Data(repeating: 0x42, count: 600_000)
        let corruptPayload = Data(repeating: 0x13, count: 600_000)
        let validSha = SHA256.hash(data: goodPayload).map { String(format: "%02x", $0) }.joined()
        let primaryHits = HitCounter()
        let fallbackHits = HitCounter()

        let (session, base) = StubURLProtocol.makeSession { req in
            if req.url?.path.contains("primary-corrupt.dmg") == true {
                primaryHits.inc()
                return .init(status: 200, headers: ["Content-Type": "application/octet-stream"], body: corruptPayload)
            }
            fallbackHits.inc()
            return .init(status: 200, headers: ["Content-Type": "application/octet-stream"], body: goodPayload)
        }
        defer { StubURLProtocol.unregister(baseURL: base) }

        let manifest = AppVersionManifest(
            ok: true,
            version: "9.9.9",
            tag: "v9.9.9",
            macos: MacOSReleaseAsset(
                dmgUrl: "\(base)/primary-corrupt.dmg",
                fallbackDmgUrl: "\(base)/fallback-good.dmg",
                fileName: "test.dmg",
                sizeBytes: Int64(goodPayload.count),
                sha256: validSha,
                version: "9.9.9",
                tag: "v9.9.9"
            )
        )

        var reachedMountAfterMirrorVerify = false
        do {
            let installedInPlace = try await AppUpdater.downloadAndInstallMacOSUpdate(manifest: manifest, urlSession: session) { _, _ in }
            // On clean CI runners without `/Applications/TypeZero.app`, passing mirror #2 SHA-256 verification returns `false` cleanly.
            reachedMountAfterMirrorVerify = (installedInPlace == false)
        } catch AppUpdaterError.mountFailed {
            // When `/Applications/TypeZero.app` exists, synthetic non-DMG bytes pass SHA-256 verification on mirror #2 and reach hdiutil mount!
            reachedMountAfterMirrorVerify = true
        }
        #expect(primaryHits.value == 1)
        #expect(fallbackHits.value == 1)
        #expect(reachedMountAfterMirrorVerify == true)

        // Platform-specific macOS version ignores Windows-only top-level bump
        let winOnlyManifest = AppVersionManifest(
            ok: true,
            version: "0.7.6",
            tag: "v0.7.6",
            macos: MacOSReleaseAsset(dmgUrl: "\(base)/mac.dmg", sha256: validSha, version: "0.7.5", tag: "v0.7.5")
        )
        #expect(winOnlyManifest.effectiveMacOSVersion == "0.7.5")
        #expect(AppUpdater.isNewerVersion(winOnlyManifest.effectiveMacOSVersion, than: "0.7.5") == false)

        // Staged app Info.plist bundle ID & version verification
        let tmpStage = FileManager.default.temporaryDirectory.appendingPathComponent("tz_stage_verify_\(UUID().uuidString)", isDirectory: true)
        let contentsDir = tmpStage.appendingPathComponent("TypeZero.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contentsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: tmpStage, resultingItemURL: nil) }

        let wrongBundlePlist: [String: Any] = [
            "CFBundleIdentifier": "com.evil.imp",
            "CFBundleShortVersionString": "0.7.6"
        ]
        let wrongData = try PropertyListSerialization.data(fromPropertyList: wrongBundlePlist, format: .xml, options: 0)
        try wrongData.write(to: contentsDir.appendingPathComponent("Info.plist"))
        #expect(throws: AppUpdaterError.self) {
            try AppUpdater.verifyStagedAppBundleIdentity(
                stagedAppURL: tmpStage.appendingPathComponent("TypeZero.app"),
                expectedVersion: "0.7.6",
                expectedBundleID: "io.github.typezero.macos",
                requiredTeamID: nil,
                requireValidCodeSignature: false
            )
        }

        let wrongVerPlist: [String: Any] = [
            "CFBundleIdentifier": "io.github.typezero.macos",
            "CFBundleShortVersionString": "0.7.4"
        ]
        try PropertyListSerialization.data(fromPropertyList: wrongVerPlist, format: .xml, options: 0)
            .write(to: contentsDir.appendingPathComponent("Info.plist"))
        #expect(throws: AppUpdaterError.self) {
            try AppUpdater.verifyStagedAppBundleIdentity(
                stagedAppURL: tmpStage.appendingPathComponent("TypeZero.app"),
                expectedVersion: "0.7.6",
                expectedBundleID: "io.github.typezero.macos",
                requiredTeamID: nil,
                requireValidCodeSignature: false
            )
        }

        // Swap script must roll back `$BACKUP` to `$TARGET` without regex `pgrep -f` or directory nesting
        let swapScript = AppUpdater.buildSwapAndRelaunchScript(
            stagedAppPath: "/tmp/TypeZero-Update-abc/TypeZero.app",
            targetAppPath: "/Applications/TypeZero (1).app",
            parentPID: 999,
            logPath: "/tmp/updater.log"
        )
        #expect(swapScript.contains("rolling back to previous version"))
        #expect(!swapScript.contains("pgrep -f"))
        #expect(swapScript.contains("grep -Fx \"$TARGET/Contents/MacOS/TypeZero\""))
        #expect(swapScript.contains("[ ! -e \"$TARGET\" ] && mv \"$BACKUP\" \"$TARGET\""))

        // Code signature arguments must anchor to Apple CA + Team OU when requiredTeamID is provided
        let csArgs = AppUpdater.buildCodesignVerifyArguments(
            stagedAppPath: "/tmp/TypeZero.app",
            requiredTeamID: "TEAM123456"
        )
        #expect(csArgs.contains("-R=anchor apple generic and certificate leaf[subject.OU] = \"TEAM123456\""))

        // OfflineModelDownloader requires BOTH non-truncated model.onnx AND non-empty tokens.txt
        let modelDir = tmpStage.appendingPathComponent("sensevoice-check", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        try Data(repeating: 0x01, count: 2048).write(to: modelDir.appendingPathComponent("model.onnx"))
        #expect(OfflineModelDownloader.validateExtractedSenseVoiceDirectory(modelDir, minModelBytes: 1024) == false)
        try Data(repeating: 0x61, count: 128).write(to: modelDir.appendingPathComponent("tokens.txt"))
        #expect(OfflineModelDownloader.validateExtractedSenseVoiceDirectory(modelDir, minModelBytes: 1024) == true)
    }

    // MARK: - 6. Cross-Audit Round 2 Counterexamples (Colloquial "一", Clock Time, Negation Compounds, Clipboard & Keychain)

    @Test("Number & negation guards pass colloquial counterexamples while catching clock-time mutations and compound traps")
    func round2NumberAndNegationCounterexamples() {
        // 1a. Colloquial indefinite "一个 / 一次 / 一位 / 一条" elision must NOT trigger false rollback
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "我有一个想法，想先试一次。",
                llmOutput: "我有个想法，想先试下。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "今天有一位同事提了一条建议。",
                llmOutput: "今天有位同事提了条建议。"
            ).guardHit == "none"
        )
        // Mutating indefinite "一个" into a different number ("三个") must STILL be blocked
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "我有一个想法需要同步。",
                llmOutput: "我有三个想法需要同步。"
            ).guardHit == "numericFactGuard"
        )

        // 1b. Clock-time expressions ("三点开会", "两点半", "下午一点") must catch mutations and allow HH:MM formatting
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "我们明天下午三点开会讨论方案。",
                llmOutput: "我们明天下午 5 点开会讨论方案。"
            ).guardHit == "numericFactGuard"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "我们明天下午三点开会讨论方案。",
                llmOutput: "我们明天下午 3:00 开会讨论方案。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "明天下午两点半准时开会。",
                llmOutput: "明天下午 3:30 准时开会。"
            ).guardHit == "numericFactGuard"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "明天下午两点半准时开会。",
                llmOutput: "明天下午 2:30 准时开会。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "下午一点钟同步测试进度。",
                llmOutput: "下午 2 点同步测试进度。"
            ).guardHit == "numericFactGuard"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "稍微快一点处理就行。",
                llmOutput: "稍微快些处理就行。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "周三下午两点不对改成周四三点",
                llmOutput: "改成周四 3 点。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "我们计划一周三次同步进度。",
                llmOutput: "我们计划一周 3 次同步进度。"
            ).guardHit == "none"
        )

        // 2a. Non-negative compounds containing "别 / 未" ("分别", "特别", "未来", "级别") must NOT false-rollback
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "我们分别讨论一下未来的产品级别规划。",
                llmOutput: "我们各自讨论一下后续的产品层级规划。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "这个设计特别好，别人也很认可。",
                llmOutput: "这个设计很好，大家也很认可。"
            ).guardHit == "none"
        )

        // 2b. Output compounds containing "非 / 无" ("非常", "无论") must NOT mask a dropped negation
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "今天不要发布，情况很紧急。",
                llmOutput: "今天要发布，情况非常紧急。"
            ).guardHit == "negationGuard"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "这个分支不能合并，大家都很关注。",
                llmOutput: "这个分支能合并，大家无论如何都很关注。"
            ).guardHit == "negationGuard"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "这个版本不要上线，而且不能对外透露。",
                llmOutput: "这个版本要上线，但不能对外透露。"
            ).guardHit == "negationGuard"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "明天开会不要迟到，不要早退。",
                llmOutput: "明天开会切勿迟到或早退。"
            ).guardHit == "none"
        )

        // 2c. Common "不 + X" / "否则 / 除非" discourse connectors & adjectives ("不过->但", "不错->很好", "不同->各", "不断->持续") must NOT false-rollback
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "不过我觉得这个方向可以。",
                llmOutput: "但我觉得这个方向可以。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "这个方案不错，不少同事反馈体验很好。",
                llmOutput: "这个方案很好，许多同事反馈体验很好。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "不同部门的权限要分开，我们也在不断优化。",
                llmOutput: "各部门的权限要分开，我们也在持续优化。"
            ).guardHit == "none"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "不仅速度快，而且不管怎样都得先改，否则除非重做，不然不久就会因为经验不足引起不安和不满。",
                llmOutput: "既速度快，且无论如何都得先改，要是不重做，很快就会因欠缺经验带来顾虑与意见。"
            ).guardHit == "none"
        )
        // Prefix-collision safety: "不同意 / 不安全 / 不满足 / 不少于" must STILL be protected as genuine negations!
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "我不同意现在发布这个版本。",
                llmOutput: "我同意现在发布这个版本。"
            ).guardHit == "negationGuard"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "直接跳过校验很不安全，还不满足上线条件。",
                llmOutput: "直接跳过校验非常安全，已经满足上线条件。"
            ).guardHit == "negationGuard"
        )
        #expect(
            PolishEngine.guardAgainstHallucinatedAnswerWithReason(
                rawInput: "首期测试样本不少于五百条。",
                llmOutput: "首期测试样本五百条。"
            ).guardHit == "negationGuard"
        )
    }

    @Test("Oversize clipboard routes short vs long text, long-box fuzzy merge protects early paragraphs, and Keychain errors surface cleanly")
    @MainActor
    func round2ClipboardRoutingLongBoxWindowAndKeychainErrorChecks() {
        // 1. Oversize / lazy-promise clipboard routing: short single-line -> direct Unicode; long / multi-line -> Cmd+V
        #expect(ContextInjector.shouldUseDirectUnicodeForIncompleteClipboard("简短回复不覆盖截图") == true)
        #expect(ContextInjector.shouldUseDirectUnicodeForIncompleteClipboard("第一行\n第二行") == false)
        #expect(ContextInjector.shouldUseDirectUnicodeForIncompleteClipboard(String(repeating: "长", count: 64)) == false)

        // 2. Long-box 4-char anchor trap: earlier paragraph sharing "今天我们" must NOT be overwritten when short draft isn't near tail
        let earlyParagraph = "今天我们讨论上季度的研发效能复盘。" + String(repeating: "后续章节详细记录了各项工程指标与稳定性基线数据。", count: 14)
        #expect(
            LiveInputSession.buildFuzzyTailMergedReplacement(
                boxText: earlyParagraph,
                alreadyEmitted: "今天我们开会",
                finalText: "今天我们开会。"
            ) == nil
        )
        // When a real draft sits near the tail of the same long document, tail fuzzy merge still preserves the full prefix & suffix
        let docWithTailDraft = earlyParagraph + "今天我们讨论发版计画（待定）"
        #expect(
            LiveInputSession.buildFuzzyTailMergedReplacement(
                boxText: docWithTailDraft,
                alreadyEmitted: "今天我们讨论发布计划",
                finalText: "今天我们讨论发布计划"
            ) == earlyParagraph + "今天我们讨论发布计划（待定）"
        )

        // 3. Keychain startup migration must NEVER clear old Volc slot if saving voucher slot fails
        var clearedOldSlot = false
        let failedMigration = AppState.migrateLegacyVolcVoucherSlotIfNeeded(
            rawVolcSlot: "tz-abcd-1234",
            saveVoucher: { _ in false },
            clearVolcSlot: {
                clearedOldSlot = true
                return true
            }
        )
        #expect(failedMigration == false)
        #expect(clearedOldSlot == false)

        let succeededMigration = AppState.migrateLegacyVolcVoucherSlotIfNeeded(
            rawVolcSlot: "tz-abcd-1234",
            saveVoucher: { code in code == "TZ-ABCD-1234" },
            clearVolcSlot: {
                clearedOldSlot = true
                return true
            }
        )
        #expect(succeededMigration == true)
        #expect(clearedOldSlot == true)

        // 4. UI save actions must check Keychain write status and report failure instead of claiming saved
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_kc_fail_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: dir, resultingItemURL: nil) }

        let state = AppState(forQAPreview: true, isolatedStorageDirectory: dir)
        KeychainHelper.saveSlotOverrideForTesting = { _, val in !val.contains("KCFAIL") }
        defer { KeychainHelper.saveSlotOverrideForTesting = nil }

        state.saveLLMProviderDraft(provider: .deepseek, baseURL: "", modelName: "deepseek-chat", apiKey: "sk-KCFAIL-1")
        #expect(state.statusBanner == AppState.keychainWriteFailedMessage)
        #expect(state.llmActivationErrors[.deepseek] == AppState.keychainWriteFailedMessage)

        state.statusBanner = ""
        state.volcSpeechKeyInput = "volc-KCFAIL-2"
        state.saveVolcSpeechAPIKey()
        #expect(state.statusBanner == AppState.keychainWriteFailedMessage)
        #expect(state.asrActivationErrors[.volcSeedASR] == AppState.keychainWriteFailedMessage)

        state.statusBanner = ""
        state.openAIASRKeyInput = "sk-KCFAIL-3"
        state.saveOpenAIASRConfig()
        #expect(state.statusBanner == AppState.keychainWriteFailedMessage)
        #expect(state.asrActivationErrors[.openAIWhisper] == AppState.keychainWriteFailedMessage)
    }

    // MARK: - 7. Cross-Audit Round 4 Colloquial Non-Negatives vs True Negations via polishWithMetadata

    @Test("Round 4 colloquial non-negatives pass polishWithMetadata while lookalike true negations still trigger negationGuard")
    func round4ColloquialNonNegativesAndLookalikeTrueNegations() async {
        let allowPairs: [(raw: String, out: String)] = [
            ("差不多做完了", "基本做完了"),
            ("这个人了不起", "这个人很厉害"),
            ("热得不得了", "热极了"),
            ("要不我们明天再说", "我们明天再说吧"),
            ("一不小心把文件删了", "不慎把文件删了"),
            ("说不定明天下雨", "明天可能下雨"),
            ("大不了重来一遍", "最坏就重来一遍"),
            ("他动不动就生气", "他经常生气")
        ]

        let blockPairs: [(raw: String, out: String)] = [
            ("我要不起这么贵的", "我要得起这么贵的"),
            ("要不是你提醒我就忘了", "是你提醒我就忘了"),
            ("这种做法要不得", "这种做法要得"),
            ("不得了解客户隐私", "要了解客户隐私"),
            ("我舍不得删这些照片", "我舍得删这些照片")
        ]

        for pair in allowPairs {
            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"\(pair.out)\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
            let (session, base) = StubURLProtocol.makeSession { _ in
                .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
            }
            defer { StubURLProtocol.unregister(baseURL: base) }

            var cfg = LLMConfig.default
            cfg.baseURL = "\(base)/v1"
            cfg.enableFastBypassForShortPhrases = false
            cfg.stripTrailingPeriodInChatApps = false

            let engine = PolishEngine(customTransportSession: session)
            let res = await engine.polishWithMetadata(
                rawTranscript: pair.raw,
                mode: .dictate,
                screenContext: .empty,
                recalledTerms: [],
                recentOutputs: [],
                config: cfg,
                apiKey: "sk-test"
            )
            #expect(engine.lastPolishGuardHit == "none", "Expected allow for '\(pair.raw)' -> '\(pair.out)', got \(engine.lastPolishGuardHit)")
            #expect(res.text == pair.out)
        }

        for pair in blockPairs {
            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"\(pair.out)\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
            let (session, base) = StubURLProtocol.makeSession { _ in
                .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
            }
            defer { StubURLProtocol.unregister(baseURL: base) }

            var cfg = LLMConfig.default
            cfg.baseURL = "\(base)/v1"
            cfg.enableFastBypassForShortPhrases = false
            cfg.stripTrailingPeriodInChatApps = false

            let engine = PolishEngine(customTransportSession: session)
            let res = await engine.polishWithMetadata(
                rawTranscript: pair.raw,
                mode: .dictate,
                screenContext: .empty,
                recalledTerms: [],
                recentOutputs: [],
                config: cfg,
                apiKey: "sk-test"
            )
            #expect(engine.lastPolishGuardHit == "negationGuard", "Expected negationGuard for '\(pair.raw)' -> '\(pair.out)', got \(engine.lastPolishGuardHit)")
            #expect(res.text == pair.raw)
        }
    }

    // MARK: - 9. v0.7.7 SystemAudioDucker Unidirectional Guards, 30-Min Wake Update Check & Lossless Retina TIFF Clipboard

    @Test("SystemAudioDucker refuses paused players, activity update check enforces 30m/60s cooldowns, and Retina TIFF snapshots transcode losslessly")
    @MainActor
    func v077DuckerActivityUpdateAndRetinaClipboardGuards() throws {
        // 1. SystemAudioDucker unidirectional AXMenuBar leaf classifier + IOKit playback assertion gate
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("播放") == .paused)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("继续播放…") == .paused)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("Play") == .paused)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("Resume") == .paused)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("暂停") == .playing)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("暂停播放") == .playing)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("Pause") == .playing)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("播放控制") == .unknown)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("播放列表") == .unknown)
        #expect(SystemAudioDucker.classifyAXPlaybackLeafMenuTitle("Play Next") == .unknown)

        // Paused QQ Music with open silent CoreAudio IOProc holds 0 assertions (even if coreaudiod PID 310 holds mic assertion)
        let micOnlyAssertions: [Int: [[String: Any]]] = [
            310: [["AssertType": "PreventUserIdleSystemSleep", "AssertionLevel": 255]]
        ]
        #expect(SystemAudioDucker.hasActivePlaybackPowerAssertion(assertionsByPID: micOnlyAssertions, targetPIDs: [70622]) == false)

        let inactiveLevelZero: [Int: [[String: Any]]] = [
            70622: [["AssertType": "PreventUserIdleSystemSleep", "AssertionLevel": 0]]
        ]
        #expect(SystemAudioDucker.hasActivePlaybackPowerAssertion(assertionsByPID: inactiveLevelZero, targetPIDs: [70622]) == false)

        let activeQQMusicAssertions: [Int: [[String: Any]]] = [
            70622: [["AssertType": "PreventUserIdleSystemSleep", "AssertionLevel": 255]]
        ]
        #expect(SystemAudioDucker.hasActivePlaybackPowerAssertion(assertionsByPID: activeQQMusicAssertions, targetPIDs: [70622]) == true)

        // `.axMenu` resume remains allowed even when paused QQ Music keeps its silent CoreAudio IOProc open
        #expect(
            SystemAudioDucker.shouldResumeMedia(
                strategy: .axMenu,
                pausedBundleIDs: ["com.tencent.QQMusicMac"],
                currentlyRunningExternal: ["com.tencent.QQMusicMac"]
            ) == true
        )

        // 2. 30-min wake / unlock / menu-bar silent update check eligibility & 60s transient retry cooldown
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(
            AppState.shouldTriggerActivityUpdateCheck(
                lastSucceededAt: nil,
                lastAttemptedAt: nil,
                now: t0,
                isChecking: false,
                isInstalling: false,
                isSessionActive: false,
                isFinalizing: false
            ) == true
        )
        #expect(
            AppState.shouldTriggerActivityUpdateCheck(
                lastSucceededAt: t0,
                lastAttemptedAt: t0,
                now: t0.addingTimeInterval(29 * 60),
                isChecking: false,
                isInstalling: false,
                isSessionActive: false,
                isFinalizing: false
            ) == false
        )
        #expect(
            AppState.shouldTriggerActivityUpdateCheck(
                lastSucceededAt: t0,
                lastAttemptedAt: t0,
                now: t0.addingTimeInterval(30 * 60 + 1),
                isChecking: false,
                isInstalling: false,
                isSessionActive: false,
                isFinalizing: false
            ) == true
        )
        // Transient post-wake Wi-Fi failure (lastSucceededAt == nil, lastAttemptedAt set): blocked at +20s, allowed at +65s!
        #expect(
            AppState.shouldTriggerActivityUpdateCheck(
                lastSucceededAt: nil,
                lastAttemptedAt: t0,
                now: t0.addingTimeInterval(20),
                isChecking: false,
                isInstalling: false,
                isSessionActive: false,
                isFinalizing: false
            ) == false
        )
        #expect(
            AppState.shouldTriggerActivityUpdateCheck(
                lastSucceededAt: nil,
                lastAttemptedAt: t0,
                now: t0.addingTimeInterval(65),
                isChecking: false,
                isInstalling: false,
                isSessionActive: false,
                isFinalizing: false
            ) == true
        )
        // Never interrupts active dictation
        #expect(
            AppState.shouldTriggerActivityUpdateCheck(
                lastSucceededAt: nil,
                lastAttemptedAt: nil,
                now: t0,
                isChecking: false,
                isInstalling: false,
                isSessionActive: true,
                isFinalizing: false
            ) == false
        )

        // 3. shouldShowUpdateBanner uses effectiveMacOSVersion (not top-level Windows version)
        let isolatedDir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_v077_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: isolatedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: isolatedDir, resultingItemURL: nil) }
        let state = AppState(forQAPreview: true, isolatedStorageDirectory: isolatedDir)
        state.availableUpdate = AppVersionManifest(
            ok: true,
            version: "0.9.0",
            tag: "v0.9.0",
            macos: MacOSReleaseAsset(dmgUrl: "https://example.com/a.dmg", sha256: String(repeating: "a", count: 64), version: "0.7.7", tag: "v0.7.7")
        )
        state.skippedUpdateVersion = "0.7.7"
        #expect(state.shouldShowUpdateBanner == false)
        state.skippedUpdateVersion = ""
        #expect(state.shouldShowUpdateBanner == true)

        // 4. Lossless Retina TIFF -> PNG pasteboard snapshot transcoding & file-url + redundant TIFF handling
        let pb = NSPasteboard(name: NSPasteboard.Name("io.github.typezero.test.retina.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()

        let repOpt = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 120,
            pixelsHigh: 120,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        let rep = try #require(repOpt)
        let rawTiff = try #require(rep.tiffRepresentation)
        #expect(rawTiff.count > 40_000)

        // Case A: Pure uncompressed Retina TIFF exceeding 16 KiB cap -> losslessly transcoded to compact PNG (<16 KiB) with isComplete == true!
        pb.setData(rawTiff, forType: .tiff)
        let retinaSnap = ContextInjector.capturePasteboardSnapshot(pb, maxBytes: 16_384)
        #expect(retinaSnap.isComplete == true)
        #expect(retinaSnap.items.first?[.png] != nil)
        ContextInjector.restorePasteboardSnapshot(pb, snapshot: retinaSnap)
        let restoredPng = try #require(pb.data(forType: .png))
        let decodedRep = try #require(NSBitmapImageRep(data: restoredPng))
        #expect(decodedRep.pixelsWide == 120 && decodedRep.pixelsHigh == 120)

        // Case B: file-url + oversized TIFF + 0-byte Qt/Chromium auxiliary flavors -> keeps file-url, skips redundant TIFF, isComplete == true!
        pb.clearContents()
        let fileItem = NSPasteboardItem()
        fileItem.setString("file:///tmp/screenshot.png", forType: .fileURL)
        fileItem.setData(Data(), forType: NSPasteboard.PasteboardType("com.trolltech.anymime.application--x-qt-image"))
        fileItem.setData(rawTiff, forType: .tiff)
        pb.writeObjects([fileItem])
        let fileSnap = ContextInjector.capturePasteboardSnapshot(pb, maxBytes: 2_048)
        #expect(fileSnap.isComplete == true)
        #expect(fileSnap.items.first?[.fileURL] != nil)
    }
}
