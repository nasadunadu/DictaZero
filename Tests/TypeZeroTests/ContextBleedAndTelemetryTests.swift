import Foundation
import Testing
@testable import TypeZeroKit

extension StatefulSystemRegressionRoot {
@Suite("Cross-Session Context Bleed & Sanitized Diagnostic Telemetry", .serialized, .tags(.t1, .t2, .flow, .boundary))
struct ContextBleedAndTelemetryTests {
    @Test("Stale history (>120s TTL) is physically excluded from ASR dialog_ctx and LLM recentOutputs")
    @MainActor
    func staleHistoryBeyondTTLBlockedFromDialogCtxAndRecentOutputs() async {
        let h = CoordinatorHarness("ttl_block")
        defer { h.cleanup() }

        let baseNow = Date(timeIntervalSince1970: 1_800_000_000)
        let staleTime = baseNow.addingTimeInterval(-300) // 5 minutes earlier (walked away & returned)

        h.frontBundle = "com.tencent.xinWeChat"
        h.frontName = "WeChat"
        h.contextSnapshot = ActiveScreenContext(
            appName: "WeChat",
            bundleID: "com.tencent.xinWeChat",
            windowTitle: "",
            selectedText: "",
            precedingText: "",
            hasFocusedTextInput: true
        )

        // Seed a prior long completed session from 5 minutes ago in the same app
        h.state.history = [
            DictationRecord(
                timestamp: staleTime,
                rawTranscript: "前面说了一大段关于项目排期和上线方案的详细内容请大家今天下午三点前过一遍",
                polishedText: "前面说了一大段关于项目排期和上线方案的详细内容，请大家今天下午三点前过一遍。",
                durationSeconds: 12.5,
                polishLatencyMs: 240,
                targetAppName: "WeChat",
                mode: .dictate,
                targetBundleID: "com.tencent.xinWeChat"
            )
        ]

        var capturedDialogCtx: [String] = ["UNSET"]
        var capturedRecentOutputs: [String] = ["UNSET"]
        var capturedTelemetry: DictationTelemetryEvent? = nil

        h.state.testHooks?.nowOverride = { baseNow }
        h.state.testHooks?.startStreamingOverride = { _, _, dialogCtx in
            capturedDialogCtx = dialogCtx
            return 901
        }
        h.state.testHooks?.onRecentOutputsCaptured = { recent in
            capturedRecentOutputs = recent
        }
        h.state.testHooks?.onTelemetryEvent = { ev in
            capturedTelemetry = ev
        }

        h.draftText = "确认"
        h.finalASR = ("确认", 0.45)
        h.polishHandler = { raw, _ in (raw, nil, 65, true) }

        h.state.beginDictationSession(mode: .dictate)
        await h.state.finishDictationSession()

        #expect(capturedDialogCtx.isEmpty)
        #expect(capturedRecentOutputs.isEmpty)
        #expect(h.injected == ["确认"])
        #expect(capturedTelemetry != nil)
        #expect(capturedTelemetry?.gapSec == 300)
        #expect(capturedTelemetry?.sameApp == true)
        #expect(capturedTelemetry?.dialogCtxChars == 0)
        #expect(capturedTelemetry?.recentCtxChars == 0)
        #expect(capturedTelemetry?.asrRawChars == 2)
        #expect(capturedTelemetry?.finalChars == 2)
    }

    @Test("Cross-app history is blocked even within 120s TTL; same-app fresh history still works for normal sentences")
    @MainActor
    func crossAppBlockedAndSameAppFreshPreserved() async {
        let h = CoordinatorHarness("app_isolation")
        defer { h.cleanup() }

        let baseNow = Date(timeIntervalSince1970: 1_800_001_000)
        let freshTime = baseNow.addingTimeInterval(-20) // 20s ago (within TTL)

        h.state.history = [
            DictationRecord(
                timestamp: freshTime,
                rawTranscript: "刚才在微信里讨论了明天发布的具体细节和灰度范围",
                polishedText: "刚才在微信里讨论了明天发布的具体细节和灰度范围。",
                durationSeconds: 6.2,
                polishLatencyMs: 180,
                targetAppName: "WeChat",
                mode: .dictate,
                targetBundleID: "com.tencent.xinWeChat"
            )
        ]

        var capturedDialogCtx: [String] = ["UNSET"]
        var capturedRecentOutputs: [String] = ["UNSET"]
        var capturedTelemetry: DictationTelemetryEvent? = nil

        h.state.testHooks?.nowOverride = { baseNow }
        h.state.testHooks?.startStreamingOverride = { _, _, dialogCtx in
            capturedDialogCtx = dialogCtx
            return 902
        }
        h.state.testHooks?.onRecentOutputsCaptured = { recent in
            capturedRecentOutputs = recent
        }
        h.state.testHooks?.onTelemetryEvent = { ev in
            capturedTelemetry = ev
        }

        // Case A: Switched to Cursor -> MUST NOT leak WeChat history
        h.frontBundle = "com.todesktop.230313mzl4w4u92"
        h.frontName = "Cursor"
        h.contextSnapshot = ActiveScreenContext(
            appName: "Cursor",
            bundleID: "com.todesktop.230313mzl4w4u92",
            windowTitle: "",
            selectedText: "",
            precedingText: "",
            hasFocusedTextInput: true
        )
        h.draftText = "确认"
        h.finalASR = ("确认", 0.4)
        h.state.beginDictationSession(mode: .dictate)
        await h.state.finishDictationSession()

        #expect(capturedDialogCtx.isEmpty)
        #expect(capturedRecentOutputs.isEmpty)
        #expect(capturedTelemetry?.sameApp == false)
        #expect(capturedTelemetry?.dialogCtxChars == 0)
        #expect(capturedTelemetry?.recentCtxChars == 0)

        // Case B: Same app (WeChat) within 120s -> legitimate continuity preserved for normal sentence
        h.state.history = [
            DictationRecord(
                timestamp: freshTime,
                rawTranscript: "刚才在微信里讨论了明天发布的具体细节和灰度范围",
                polishedText: "刚才在微信里讨论了明天发布的具体细节和灰度范围。",
                durationSeconds: 6.2,
                polishLatencyMs: 180,
                targetAppName: "WeChat",
                mode: .dictate,
                targetBundleID: "com.tencent.xinWeChat"
            )
        ]
        h.frontBundle = "com.tencent.xinWeChat"
        h.frontName = "WeChat"
        h.contextSnapshot = ActiveScreenContext(
            appName: "WeChat",
            bundleID: "com.tencent.xinWeChat",
            windowTitle: "",
            selectedText: "",
            precedingText: "",
            hasFocusedTextInput: true
        )
        h.draftText = "把刚才那个灰度范围发到群里同步一下"
        h.finalASR = ("把刚才那个灰度范围发到群里同步一下", 2.1)
        h.state.beginDictationSession(mode: .dictate)
        await h.state.finishDictationSession()

        #expect(capturedDialogCtx.count == 1)
        #expect(capturedRecentOutputs.count == 1)
        #expect(capturedTelemetry?.sameApp == true)
        #expect((capturedTelemetry?.dialogCtxChars ?? 0) > 0)
        #expect((capturedTelemetry?.recentCtxChars ?? 0) > 0)
    }

    @Test("Ultra-short 1-2 char anti-bleed guard blocks leaked prior prose while preserving punctuation & homophone fixes")
    func ultraShortTwoCharAntiBleedGuardBlocksLeakedContext() {
        // 1. Adversarial bleed: "确认" + leaked chunk of previous paragraph -> MUST revert!
        let leakedSingleLine = PolishEngine.guardAgainstHallucinatedAnswerWithReason(
            rawInput: "确认",
            llmOutput: "之前说的一大段关于灰度发布方案的内容，确认。"
        )
        #expect(leakedSingleLine.text == "确认")
        #expect(leakedSingleLine.guardHit == "shortOverExpand")

        // 2. Adversarial newline continuation bleed -> MUST revert!
        let leakedMultiline = PolishEngine.guardAgainstHallucinatedAnswerWithReason(
            rawInput: "确认",
            llmOutput: "确认\n请大家今天下午三点前过一遍上线方案"
        )
        #expect(leakedMultiline.text == "确认")
        #expect(leakedMultiline.guardHit == "shortNewlineBleed")

        // 3. Legitimate punctuation & homophone polish on 2-char phrase -> MUST pass untouched!
        let punctuated = PolishEngine.guardAgainstHallucinatedAnswerWithReason(
            rawInput: "确认",
            llmOutput: "确认。"
        )
        #expect(punctuated.text == "确认。")
        #expect(punctuated.guardHit == "none")

        let homophone = PolishEngine.guardAgainstHallucinatedAnswerWithReason(
            rawInput: "雀人",
            llmOutput: "确认"
        )
        #expect(homophone.text == "确认")
        #expect(homophone.guardHit == "none")

        // 4. Stream ceiling & live newline suppression tightened for 1-2 char utterances
        #expect(PolishEngine.maxAllowedStreamChars(forRawInput: "确认") == 18)
        #expect(PolishEngine.shouldSuppressLiveStreamContinuation(rawInput: "确认", accumulated: "确认\n接下来继续编造") == true)
    }

    @Test("VolcSeedASRClient stopAndReset clears transcript state cleanly")
    func volcSeedASRStopAndResetClearsTranscript() {
        let client = VolcSeedASRClient()
        client.stopAndReset()
        #expect(client.currentServerTranscript.isEmpty)
        #expect(client.hasDefiniteLatestUtterance == false)
    }

    @Test("Sanitized diagnostic telemetry strips all CJK/prose/spaces and LLMConfig defaults enableDiagnosticTelemetry=true")
    func telemetrySanitizerAndConfigBackwardCompatibility() throws {
        let dirtyEvent = DictationTelemetryEvent(
            appVer: "0.7.2 测试",
            appBuild: "50",
            osVer: "15.3.1",
            arch: "arm64",
            mode: "dictate",
            asr: "volc",
            llmProvider: "deepseek",
            model: "deepseek-flash 秘密文字",
            style: "structured",
            hasCustomStyle: true,
            liveInline: true,
            warmStandby: false,
            appBundle: "com.tencent.xinWeChat 聊天窗口标题绝对不能出现",
            gapSec: 245,
            sameApp: true,
            dialogCtxChars: 0,
            recentCtxChars: 0,
            precedingChars: 0,
            selectedChars: 0,
            asrRawChars: 2,
            draftChars: 2,
            emittedChars: 2,
            boxLen: 2,
            finalChars: 2,
            durationMs: 420,
            asrMs: 180,
            ttftMs: 0,
            llmTotalMs: 0,
            e2eMs: 210,
            fastPath: true,
            specStatus: "skip-fastbypass",
            guardHit: "shortOverExpand",
            finalizeBranch: "exactMatch",
            landed: true,
            errorCode: "HTTP_502 中文报错内容"
        )

        let payloadData = try #require(DiagnosticTelemetryClient.encodePayload(deviceId: "mac-hw-abc123 中文", events: [dirtyEvent]))
        let jsonStr = try #require(String(data: payloadData, encoding: .utf8))

        // Verify ZERO CJK characters can ever enter the wire payload
        let hasCJK = jsonStr.unicodeScalars.contains { v in
            (v.value >= 0x4E00 && v.value <= 0x9FFF) || (v.value >= 0x3400 && v.value <= 0x4DBF)
        }
        #expect(!hasCJK)
        #expect(dirtyEvent.appBundle == "com.tencent.xinWeChat")
        #expect(dirtyEvent.model == "deepseek-flash")
        #expect(dirtyEvent.errorCode == "HTTP_502")

        // Verify legacy config JSON without `enableDiagnosticTelemetry` decodes cleanly to `true`
        let legacyJSON = Data("{\"baseURL\":\"https://api.deepseek.com/v1\",\"modelName\":\"deepseek-flash\"}".utf8)
        let decoded = try JSONDecoder().decode(LLMConfig.self, from: legacyJSON)
        #expect(decoded.enableDiagnosticTelemetry == true)
    }

    @Test("Begin and finish/cancel dictation session wire pending clipboard restore cancellation and reschedule")
    @MainActor
    func coordinatorBeginAndEndManagePendingClipboardRestore() async {
        let h = CoordinatorHarness("clipboard_lifecycle")
        defer { h.cleanup() }

        let cancelsBefore = ContextInjector.cancelPendingClipboardRestoreCallCountForTesting
        let reschedulesBefore = ContextInjector.reschedulePendingClipboardRestoreCallCountForTesting

        h.draftText = "连续说话第一句"
        h.finalASR = ("连续说话第一句。", 0.8)
        h.state.beginDictationSession(mode: .dictate)
        #expect(ContextInjector.cancelPendingClipboardRestoreCallCountForTesting == cancelsBefore + 1)

        await h.state.finishDictationSession()
        #expect(ContextInjector.reschedulePendingClipboardRestoreCallCountForTesting == reschedulesBefore + 1)

        let cancelsBeforeCancelPath = ContextInjector.cancelPendingClipboardRestoreCallCountForTesting
        let reschedulesBeforeCancelPath = ContextInjector.reschedulePendingClipboardRestoreCallCountForTesting
        h.state.beginDictationSession(mode: .dictate)
        #expect(ContextInjector.cancelPendingClipboardRestoreCallCountForTesting == cancelsBeforeCancelPath + 1)
        h.state.cancelDictationSession()
        #expect(ContextInjector.reschedulePendingClipboardRestoreCallCountForTesting == reschedulesBeforeCancelPath + 1)
    }
}
}
