import Foundation
import Testing
@testable import TypeZeroKit

@Suite("Scene Enhancement & Habit Learning Engine Tests", .serialized, .tags(.t1, .flow))
struct PersonalizationEngineTests {

    @Test("3-level scene classifier routes IDEs, browsers, docs, chat & enforces privacy guard")
    func sceneClassificationAndPrivacy() {
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.google.antigravity", appName: "Antigravity") == .coding)
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.todesktop.cursor", appName: "Cursor") == .coding)
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.apple.Terminal", appName: "Terminal") == .coding)
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.tencent.xinWeChat", appName: "微信") == .chat)
        #expect(SceneContextClassifier.classifyDomain(bundleID: "notion.id", appName: "Notion") == .product)

        // Browser site-hint routing
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "TypeZero PR #42 - GitHub") == .coding)
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "产品迭代 PRD - 飞书文档") == .product)
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "小红书 - 你的生活兴趣社区") == .chat)

        // Feishu docs inside Feishu desktop app route to product
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.electron.lark", appName: "飞书", windowTitle: "Q4 规划文档 - 飞书文档") == .product)
        #expect(SceneContextClassifier.classifyDomain(bundleID: "com.electron.lark", appName: "飞书", windowTitle: "飞书") == .chat)

        // Hardcoded privacy exclusions (WeChat, 1Password, Keychain) + user custom exclusions
        #expect(SceneContextClassifier.isPrivacyExcluded(bundleID: "com.tencent.xinWeChat", appName: "微信") == true)
        #expect(SceneContextClassifier.isPrivacyExcluded(bundleID: "com.1password.1password", appName: "1Password") == true)
        #expect(SceneContextClassifier.isPrivacyExcluded(bundleID: "com.google.antigravity", appName: "Antigravity") == false)
        #expect(SceneContextClassifier.isPrivacyExcluded(bundleID: "notion.id", appName: "Notion", userExcluded: ["Notion"]) == true)
    }

    @Test("Time exponential decay honors 30-day half-life and protects pinned core terms")
    func timeDecayBehavior() {
        let now = Date()
        let thirtyDaysAgo = now.addingTimeInterval(-30 * 86_400)
        let oneYearAgo = now.addingTimeInterval(-365 * 86_400)

        let fresh = PersonalLexiconStore.timeDecayMultiplier(lastHitAt: now, createdAt: now, isPinned: false, now: now)
        let halfLife = PersonalLexiconStore.timeDecayMultiplier(lastHitAt: thirtyDaysAgo, createdAt: thirtyDaysAgo, isPinned: false, now: now)
        let staleNormal = PersonalLexiconStore.timeDecayMultiplier(lastHitAt: oneYearAgo, createdAt: oneYearAgo, isPinned: false, now: now)
        let stalePinned = PersonalLexiconStore.timeDecayMultiplier(lastHitAt: oneYearAgo, createdAt: oneYearAgo, isPinned: true, now: now)

        #expect(fresh > 0.99)
        #expect(halfLife > 0.48 && halfLife < 0.52)
        #expect(staleNormal == 0.15)
        #expect(stalePinned == 0.80)
    }

    @Test("65-word ASR dynamic budget isolates coding terms from casual chat unless topic-bridged")
    func sceneBudgetIsolationAndBridge() {
        let now = Date()
        let codingOnly = LexiconEntry(term: "Kubernetes", category: .project, weight: 7, hitCount: 12, createdAt: now, domains: [.coding], lastHitAt: now, missRescueCount: 2, source: .historyMined)
        let chatFriend = LexiconEntry(term: "阿明", category: .person, weight: 7, hitCount: 8, createdAt: now, domains: [.chat], lastHitAt: now, source: .manual)
        let globalCore = LexiconEntry(term: "TypeZero", category: .project, weight: 10, hitCount: 20, createdAt: now, domains: [], lastHitAt: now, source: .manual)

        let entries = [codingOnly, chatFriend, globalCore]

        // Pure casual chat: coding-only term is excluded, chat & global terms included
        let chatHotwords = PersonalLexiconStore.rankSceneHotwords(
            from: entries,
            activeDomain: .chat,
            liveTerms: [],
            enabledPacks: [.vibeCoding],
            recentContextTexts: ["晚上一起吃火锅吗"],
            limit: 65,
            now: now
        )
        #expect(chatHotwords.contains("阿明"))
        #expect(chatHotwords.contains("TypeZero"))
        #expect(!chatHotwords.contains("Kubernetes"))

        // Chat with recent coding topic bridge: coding terms temporarily allowed!
        let bridgedChatHotwords = PersonalLexiconStore.rankSceneHotwords(
            from: entries,
            activeDomain: .chat,
            liveTerms: [],
            enabledPacks: [.vibeCoding],
            recentContextTexts: ["刚才那个 PR 的 git worktree 分支和 API 接口报错了"],
            limit: 65,
            now: now
        )
        #expect(bridgedChatHotwords.contains("Kubernetes"))

        // Active coding scene: live workspace terms + coding entries + Vibe Coding pack bubble up
        let codingHotwords = PersonalLexiconStore.rankSceneHotwords(
            from: entries,
            activeDomain: .coding,
            liveTerms: ["PersonalLexiconStore", "PolishEngine.swift"],
            enabledPacks: [.vibeCoding],
            recentContextTexts: [],
            limit: 65,
            now: now
        )
        #expect(codingHotwords.count <= 65)
        #expect(codingHotwords.first == "PersonalLexiconStore")
        #expect(codingHotwords.contains("Kubernetes"))
        #expect(codingHotwords.contains("Worktree"))
    }

    @Test("Scene-aware LLM recall augments enabled domain pack aliases and live workspace identifiers")
    func sceneAwareLLMRecall() {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tz_lex_recall_\(UUID().uuidString).json")
        defer { try? FileManager.default.trashItem(at: tmp, resultingItemURL: nil) }
        let store = PersonalLexiconStore(customStorageURL: tmp)

        let recalled = store.recallRelevantTermsForScene(
            rawTranscript: "我们把这个外部 APP 部署一下然后改下 PersonalLexiconStore",
            activeDomain: .coding,
            enabledPacks: [.vibeCoding],
            liveTerms: ["PersonalLexiconStore", "HabitProfileStore"],
            limit: 26
        )
        let terms = Set(recalled.map(\.term))
        #expect(terms.contains("Web App"))
        #expect(terms.contains("PersonalLexiconStore"))
    }

    @Test("Local habit profiler computes domain distribution, silently promotes high-confidence & ASR-rescued terms")
    func habitProfilerMining() {
        let now = Date()
        let day1 = now.addingTimeInterval(-3 * 86_400)
        let day2 = now.addingTimeInterval(-2 * 86_400)
        let day3 = now.addingTimeInterval(-1 * 86_400)

        var records: [DictationRecord] = []
        // 10 coding records across 3 days with repeated `Supabase` and repeated ASR miss `县城` -> `线程`
        let days = [day1, day2, day3]
        for i in 0..<10 {
            let ts = days[i % days.count]
            records.append(DictationRecord(
                timestamp: ts,
                rawTranscript: "帮我检查一下 Supabase 的后台县城逻辑和 KV Cache 缓存",
                polishedText: "帮我检查一下 Supabase 的后台线程逻辑和 KV Cache 缓存",
                durationSeconds: 3.0,
                polishLatencyMs: 250,
                targetAppName: "Antigravity"
            ))
        }
        // 2 pending-level medium-confidence coding mentions (`Fastify` appears twice on same day)
        for _ in 0..<2 {
            records.append(DictationRecord(
                timestamp: now,
                rawTranscript: "把 Fastify 路由加上限流",
                polishedText: "把 Fastify 路由加上限流",
                durationSeconds: 2.0,
                polishLatencyMs: 210,
                targetAppName: "Cursor"
            ))
        }
        // 3 chat records
        for i in 0..<3 {
            records.append(DictationRecord(
                timestamp: days[i % days.count],
                rawTranscript: "今晚七点一起吃个饭吧",
                polishedText: "今晚 7 点一起吃个饭吧",
                durationSeconds: 1.5,
                polishLatencyMs: 180,
                targetAppName: "微信"
            ))
        }

        let output = PersonalHabitProfiler.analyze(
            records: records,
            existingEntries: [],
            dismissedTerms: ["ignoredterm"],
            now: now
        )

        #expect(output.profile.analyzedRecordCount == records.count)
        #expect(output.profile.dominantDomain == .coding)
        #expect(output.profile.recommendedPacks.contains(.vibeCoding))

        let autoTerms = Set(output.autoPromotions.map(\.term))
        #expect(autoTerms.contains("Supabase"))
        #expect(autoTerms.contains("线程"))

        let rescuedThread = output.autoPromotions.first(where: { $0.term == "线程" })
        #expect((rescuedThread?.rescueCount ?? 0) >= 2)
        #expect(rescuedThread?.aliases.contains("县城") == true)

        let pendingTerms = Set(output.pendingCandidates.map(\.term))
        #expect(pendingTerms.contains("Fastify"))
        #expect(!autoTerms.contains("今天"))
        #expect(!pendingTerms.contains("今天"))
    }

    @Test("LiveContextHarvester extracts technical identifiers and scans workspace files with cache")
    func liveHarvesterExtractionAndWorkspace() throws {
        let sample = "Editing PersonalLexiconStore.swift and kv_cache_budget for MCP gateway with TTFT under 230ms"
        let ids = LiveContextHarvester.extractHighSignalIdentifiers(from: sample, limit: 15)
        #expect(ids.contains("PersonalLexiconStore.swift"))
        #expect(ids.contains("PersonalLexiconStore"))
        #expect(ids.contains("kv_cache_budget"))
        #expect(ids.contains("MCP"))
        #expect(ids.contains("TTFT"))

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("tz_ws_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.trashItem(at: tmpRoot, resultingItemURL: nil) }
        try FileManager.default.createDirectory(at: tmpRoot.appendingPathComponent("Sources/Core"), withIntermediateDirectories: true)
        try "struct Foo {}".write(to: tmpRoot.appendingPathComponent("Sources/Core/OrbitRouter.swift"), atomically: true, encoding: .utf8)

        let harvester = LiveContextHarvester()
        let symbols = harvester.harvestWorkspaceIdentifiers(at: tmpRoot)
        #expect(symbols.contains("OrbitRouter"))
    }

    @Test("Per-scene style overrides, search-box compact trim & legacy Codable decoding work seamlessly")
    @MainActor
    func sceneStylesSearchTrimAndLegacyCodable() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_state_pers_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.trashItem(at: tmpDir, resultingItemURL: nil) }
        let state = AppState(forQAPreview: true, isolatedStorageDirectory: tmpDir)
        state.llmConfig.customStylePrompt = "全局风格A"
        state.llmConfig.personalization.setStyleOverride("编程专属风格B", for: .coding)

        let codingCtx = ActiveScreenContext(appName: "Antigravity", bundleID: "com.google.antigravity", windowTitle: "TypeZero", selectedText: "", precedingText: "", hasFocusedTextInput: true)
        let chatCtx = ActiveScreenContext(appName: "微信", bundleID: "com.tencent.xinWeChat", windowTitle: "微信", selectedText: "", precedingText: "", hasFocusedTextInput: true)
        let searchCtx = ActiveScreenContext(appName: "Google Chrome", bundleID: "com.google.Chrome", windowTitle: "Google", selectedText: "", precedingText: "", hasFocusedTextInput: true, inputKind: .searchOrSingleLine)

        #expect(state.resolvedEffectiveStylePrompt(for: codingCtx) == "编程专属风格B")
        #expect(state.resolvedEffectiveStylePrompt(for: chatCtx) == "全局风格A")

        let trimmed = AppState.applySearchBoxCompactTrimIfNeeded("SwiftUI 性能优化。", context: searchCtx, config: state.llmConfig, mode: .dictate)
        #expect(trimmed == "SwiftUI 性能优化")
        let untouched = AppState.applySearchBoxCompactTrimIfNeeded("SwiftUI 性能优化。", context: codingCtx, config: state.llmConfig, mode: .dictate)
        #expect(untouched == "SwiftUI 性能优化。")

        // Master switch OFF cleanly disables scene style override & search-box compact trim
        state.setPersonalizationEnabled(false)
        #expect(state.llmConfig.personalization.isEnabled == false)
        #expect(state.resolvedEffectiveStylePrompt(for: codingCtx) == "全局风格A")
        let disabledTrim = AppState.applySearchBoxCompactTrimIfNeeded("SwiftUI 性能优化。", context: searchCtx, config: state.llmConfig, mode: .dictate)
        #expect(disabledTrim == "SwiftUI 性能优化。")
        state.setPersonalizationEnabled(true)
        #expect(state.resolvedEffectiveStylePrompt(for: codingCtx) == "编程专属风格B")

        // Legacy JSON decoding without new fields
        let legacyEntryJSON = #"{"term":"DeepSeek","aliases":["迪普西克"],"category":"项目/技术","weight":8,"hitCount":3}"#
        let decodedEntry = try JSONDecoder().decode(LexiconEntry.self, from: Data(legacyEntryJSON.utf8))
        #expect(decodedEntry.domains.isEmpty)
        #expect(decodedEntry.missRescueCount == 0)
        #expect(decodedEntry.lastHitAt == nil)

        let legacyConfigJSON = #"{"baseURL":"https://api.deepseek.com/v1","modelName":"deepseek-flash"}"#
        let decodedConfig = try JSONDecoder().decode(LLMConfig.self, from: Data(legacyConfigJSON.utf8))
        #expect(decodedConfig.personalization.isEnabled == true)
        #expect(decodedConfig.personalization.enableHabitLearning == true)
        #expect(decodedConfig.personalization.enableLiveScreenContext == true)
    }

    @Test("All new SceneDomain and DomainPackID localized strings resolve cleanly across zh-Hans, en, and ja")
    func personalizationLocalizationCompleteness() {
        let original = L10n.currentLanguage
        defer { L10n.setLanguage(original) }
        let leaked = ["domain.", "pack.", "personalization.", "sidebar.", "dict.", "style.", "home."]

        for lang in ResolvedAppLanguage.allCases {
            L10n.setLanguage(lang)
            var texts: [String] = [SidebarTab.personalization.title]
            texts += SceneDomain.allCases.flatMap { [$0.localizedTitle, $0.shortLabel, $0.subtitle] }
            texts += SceneDomain.styleOverridableDomains.map(\.recommendedStylePresetPrompt)
            texts += DomainPackID.allCases.flatMap { [$0.localizedTitle, $0.localizedDescription] }
            texts += [
                L10n.t("personalization.badge.localOnly"),
                L10n.t("personalization.subtitle"),
                L10n.t("personalization.master.title"),
                L10n.t("personalization.master.onBadge"),
                L10n.t("personalization.master.offBadge"),
                L10n.t("personalization.master.onDesc"),
                L10n.t("personalization.master.offDesc"),
                L10n.f("personalization.profile.analyzedMeta", 1000, 63816),
                L10n.f("personalization.analysis.bannerDone", 100, 5, 3),
                L10n.f("dict.badge.rescued", 4),
                L10n.t("style.scope.global")
            ]

            for t in texts {
                #expect(!t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                for p in leaked {
                    #expect(!t.hasPrefix(p), "Leaked key '\(t)' in \(lang.rawValue)")
                }
            }
        }
    }
}
