import Foundation
import Testing
@testable import TypeZeroKit

@Suite("Audit P0 Regression Tests", .serialized)
struct AuditP0RegressionTests {

    @Test("CloudTrialSummary near-limit warning respects monthlyUnlimited and exact 10% boundary")
    func cloudTrialNearLimitBoundaries() {
        let nearLimit = CloudTrialSummary(
            status: "low",
            monthlyUnlimited: false,
            canUseAsr: true,
            canUseLlm: true,
            remainingPercent: 9,
            daysRemaining: nil,
            expiresAt: nil,
            asrUsedMinutes: 100,
            asrQuotaMinutes: 500,
            asrRemainingMinutes: 400,
            llmUsedCount: 200,
            llmQuotaCount: 2500,
            llmRemainingCount: 2300
        )
        #expect(nearLimit.usedPercent == 91)
        #expect(nearLimit.isNearLimit == true)

        let unlimitedNearLow = CloudTrialSummary(
            status: "active",
            monthlyUnlimited: true,
            canUseAsr: true,
            canUseLlm: true,
            remainingPercent: 8,
            daysRemaining: nil,
            expiresAt: nil,
            asrUsedMinutes: 100,
            asrQuotaMinutes: 0,
            asrRemainingMinutes: 0,
            llmUsedCount: 200,
            llmQuotaCount: 0,
            llmRemainingCount: 0
        )
        #expect(unlimitedNearLow.isMonthlyUnlimited == true)
        #expect(unlimitedNearLow.isNearLimit == false)
    }

    @Test("P0-6: recordTermHits promotes 3-domain term to global without oscillating back to single domain")
    @MainActor
    func lexiconMultiDomainPromotionDoesNotOscillate() {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tz-p0-lexicon-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let store = PersonalLexiconStore(customStorageURL: tmpURL)
        let seeded = LexiconEntry(term: "Kubernetes", category: .project, weight: 6, hitCount: 0, domains: [], source: .autoLearned)
        store.entries = [seeded]

        // First 3 hits in .coding -> auto-tag [.coding]
        for _ in 0..<3 {
            store.recordTermHits([seeded], in: .coding)
        }
        #expect(store.entries[0].domains == [SceneDomain.coding])

        // 4th hit in .chat -> [.coding, .chat]
        store.recordTermHits([store.entries[0]], in: .chat)
        #expect(store.entries[0].domains == [SceneDomain.coding, SceneDomain.chat])

        // 5th hit in .product -> 3rd distinct domain promotes to global ([])
        store.recordTermHits([store.entries[0]], in: .product)
        #expect(store.entries[0].domains.isEmpty)

        // 6th hit in .coding -> must STAY global ([]) and never oscillate back!
        store.recordTermHits([store.entries[0]], in: .coding)
        #expect(store.entries[0].domains.isEmpty)
    }

    @Test("P0-10: OpenAIRealtimeASRClient deallocates cleanly with no URLSession delegate retain cycle")
    func openAIRealtimeClientHasNoRetainCycle() {
        weak var weakClient: OpenAIRealtimeASRClient?
        do {
            let client = OpenAIRealtimeASRClient()
            weakClient = client
            #expect(weakClient != nil)
        }
        #expect(weakClient == nil)
    }

    @Test("P0-11: Newly added trilingual L10n keys resolve cleanly and trilingual brand is unified (言说输入法 / DictaZero / 言説入力)")
    func trilingualNewKeysAndUnifiedEnglishBrand() {
        let original = L10n.currentLanguage
        defer { L10n.setLanguage(original) }

        let keys = [
            "engines.action.onboarding",
            "engines.default.hint",
            "engines.vip.unlimitedActive",
            "engines.vip.applyQuotaBtn",
            "engines.vip.registerTitle",
            "home.action.switchEngine",
            "home.recent.title",
            "style.custom.enableNow",
            "settings.perm.resetConfirmTitle",
            "trial.action.reapplyOrRedeem",
        ]
        for lang in ResolvedAppLanguage.allCases {
            L10n.setLanguage(lang)
            for key in keys {
                let resolved = L10n.t(key)
                #expect(!resolved.isEmpty)
                #expect(resolved != key)
            }
        }

        L10n.setLanguage(.zhHans)
        #expect(L10n.t("brand.name") == "言说输入法")
        #expect(L10n.t("brand.shortName") == "言说")

        L10n.setLanguage(.en)
        #expect(L10n.t("brand.name") == "DictaZero")
        #expect(L10n.t("brand.shortName") == "DictaZero")
        #expect(L10n.t("engines.vip.cardTitle").contains("DictaZero"))
        #expect(L10n.t("menubar.openMainWindow").contains("DictaZero"))
        #expect(!L10n.t("engines.vip.cardTitle").contains("TypeZero"))
        #expect(!L10n.t("menubar.openMainWindow").contains("TypeZero"))

        L10n.setLanguage(.ja)
        #expect(L10n.t("brand.name") == "言説入力")
        #expect(L10n.t("brand.shortName") == "言説")
    }

    @Test("PolishEngine circuit breaker requires 2 consecutive failures and resets on success")
    func polishEngineCircuitBreakerRequiresTwoFailures() {
        let engine = PolishEngine()
        #expect(engine.isCloudRelayTemporarilyDegraded == false)
        // Single transient blip must NOT trip the circuit breaker
        engine.markCloudRelayDegraded(seconds: 180)
        #expect(engine.isCloudRelayTemporarilyDegraded == false)
        // Second consecutive failure opens the short-lived circuit
        engine.markCloudRelayDegraded(seconds: 180)
        #expect(engine.isCloudRelayTemporarilyDegraded == true)
        // Recovery clears immediately
        engine.recordCloudRelaySuccess()
        #expect(engine.isCloudRelayTemporarilyDegraded == false)
    }

    @Test("AudioInputDeviceManager deallocates cleanly with synchronous CoreAudio listener cleanup")
    @MainActor
    func audioInputDeviceManagerDeallocatesCleanly() {
        weak var weakMgr: AudioInputDeviceManager?
        do {
            let mgr = AudioInputDeviceManager()
            weakMgr = mgr
            #expect(weakMgr != nil)
        }
        #expect(weakMgr == nil)
    }

    @Test("Live streaming DDC same-frame deletion + new tail never stalls when length is equal or shorter")
    func liveStreamingDDCSameFrameEqualOrShorterNeverStalls() {
        let emitted = "我觉得那个嗯就是这个方案" // 12 chars
        // Same-frame: DDC deletes "那个嗯就是" (-5) while user speaks "非常丝滑" (+4) -> total 11 < 12
        let shorter = LiveInputSession.reconcileLiveTargetAdvance(
            emitted: emitted,
            targetConfirmed: emitted,
            lastCloudRaw: emitted,
            newStable: "我觉得这个方案非常丝滑",
            isCloudStream: true
        )
        #expect(shorter.didAdvanceOrRevise == true)
        #expect(shorter.nextTarget == "我觉得那个嗯就是这个方案非常丝滑")

        // Same-frame: DDC deletes "那个嗯就是" (-5) while user speaks "非常丝滑啊" (+5) -> total 12 == 12
        let equalLen = LiveInputSession.reconcileLiveTargetAdvance(
            emitted: emitted,
            targetConfirmed: emitted,
            lastCloudRaw: emitted,
            newStable: "我觉得这个方案非常丝滑啊",
            isCloudStream: true
        )
        #expect(equalLen.didAdvanceOrRevise == true)
        #expect(equalLen.nextTarget == "我觉得那个嗯就是这个方案非常丝滑啊")
    }

    @Test("Long-speech max_tokens budget scales up to 4096 while short questions stay tightly capped")
    func longSpeechMaxTokensBudgetScalesSafely() {
        #expect(PolishEngine.recommendedDictateMaxTokens(rawLength: 15, model: "deepseek-flash") == 64)
        #expect(PolishEngine.recommendedDictateMaxTokens(rawLength: 1200, model: "deepseek-flash") > 2000)
        #expect(PolishEngine.recommendedDictateMaxTokens(rawLength: 3000, model: "deepseek-flash") == 4096)
    }
}
