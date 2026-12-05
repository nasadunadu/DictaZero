import Foundation
import Testing
@testable import TypeZeroKit

@Suite("Localization & Regional Model Ordering Tests", .serialized)
struct LocalizationTests {

    @Test("System preferred languages resolve cleanly to zh-Hans / en / ja")
    func systemLanguageResolution() {
        #expect(ResolvedAppLanguage.fromSystemPreferredLanguages(["zh-Hans-CN", "en-US"]) == .zhHans)
        #expect(ResolvedAppLanguage.fromSystemPreferredLanguages(["zh-Hant-TW"]) == .zhHans)
        #expect(ResolvedAppLanguage.fromSystemPreferredLanguages(["ja-JP", "en-US"]) == .ja)
        #expect(ResolvedAppLanguage.fromSystemPreferredLanguages(["en-US", "zh-Hans-CN"]) == .en)
        #expect(ResolvedAppLanguage.fromSystemPreferredLanguages(["fr-FR", "de-DE"]) == .en)
        #expect(ResolvedAppLanguage.fromSystemPreferredLanguages([]) == .en)
    }

    @Test("ASR and LLM provider ordering adapts to Chinese, English, and Japanese regions")
    func regionalProviderOrdering() {
        let zhASR = ASRProviderOption.ordered(for: .zhHans)
        let enASR = ASRProviderOption.ordered(for: .en)
        let jaASR = ASRProviderOption.ordered(for: .ja)

        #expect(zhASR == [.volcSeedASR, .openAIWhisper, .localSenseVoice])
        #expect(enASR == [.openAIWhisper, .localSenseVoice, .volcSeedASR])
        #expect(jaASR == [.openAIWhisper, .localSenseVoice, .volcSeedASR])

        // All regions must include every ASR case with zero duplicates
        for list in [zhASR, enASR, jaASR] {
            #expect(Set(list) == Set(ASRProviderOption.allCases))
            #expect(list.count == ASRProviderOption.allCases.count)
        }

        let zhLLM = LLMProviderOption.ordered(for: .zhHans)
        let enLLM = LLMProviderOption.ordered(for: .en)
        let jaLLM = LLMProviderOption.ordered(for: .ja)

        #expect(zhLLM.first == .deepseek)
        #expect(Array(enLLM.prefix(3)) == [.openai, .anthropic, .gemini])
        #expect(Array(jaLLM.prefix(3)) == [.openai, .gemini, .anthropic])
        #expect(enLLM.last == .volcengine)
        #expect(jaLLM.last == .volcengine)

        // All regions must include every LLM case with zero duplicates
        for list in [zhLLM, enLLM, jaLLM] {
            #expect(Set(list) == Set(LLMProviderOption.allCases))
            #expect(list.count == LLMProviderOption.allCases.count)
        }
    }

    @Test("Runtime L10n switches immediately across zh-Hans, en, and ja")
    func runtimeLanguageSwitching() {
        let original = L10n.currentLanguage
        defer { L10n.setLanguage(original) }

        L10n.setLanguage(.zhHans)
        #expect(L10n.t("sidebar.language") == "语言")
        #expect(SidebarTab.language.title == "语言")
        #expect(L10n.t("engines.recommend.banner").contains("豆包"))

        L10n.setLanguage(.en)
        #expect(L10n.t("sidebar.language") == "Language")
        #expect(SidebarTab.language.title == "Language")
        #expect(L10n.t("engines.recommend.banner").contains("OpenAI"))

        L10n.setLanguage(.ja)
        #expect(L10n.t("sidebar.language") == "言語")
        #expect(SidebarTab.language.title == "言語")
        #expect(L10n.t("engines.recommend.banner").contains("OpenAI"))
    }

    @Test("LLMConfig decodes legacy payloads without appLanguage and preserves explicit selections")
    func llmConfigAppLanguageCodable() throws {
        let legacyJSON = #"{"baseURL":"https://api.deepseek.com/v1","modelName":"deepseek-flash"}"#
        let decodedLegacy = try JSONDecoder().decode(LLMConfig.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.appLanguage == .system)

        var custom = LLMConfig.default
        custom.appLanguage = .ja
        let encoded = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(LLMConfig.self, from: encoded)
        #expect(roundTrip.appLanguage == .ja)
    }

    @Test("AppLanguageOption system fallback covers non-ZH/EN/JA locales and explicit overrides")
    func appLanguageOptionResolutionAndFallback() {
        #expect(AppLanguageOption.system.resolved(preferredLanguages: ["ko-KR"]) == .en)
        #expect(AppLanguageOption.system.resolved(preferredLanguages: ["es-ES", "fr-FR"]) == .en)
        #expect(AppLanguageOption.system.resolved(preferredLanguages: ["de-DE", "ja-JP"]) == .ja)
        #expect(AppLanguageOption.system.resolved(preferredLanguages: ["zh-Hans-CN"]) == .zhHans)

        #expect(AppLanguageOption.zhHans.resolved(preferredLanguages: ["en-US"]) == .zhHans)
        #expect(AppLanguageOption.en.resolved(preferredLanguages: ["zh-Hans-CN"]) == .en)
        #expect(AppLanguageOption.ja.resolved(preferredLanguages: ["en-US"]) == .ja)

        #expect(ResolvedAppLanguage.zhHans.isInternationalRegion == false)
        #expect(ResolvedAppLanguage.en.isInternationalRegion == true)
        #expect(ResolvedAppLanguage.ja.isInternationalRegion == true)
    }

    @Test("Recommended ASR/LLM helpers always match top of regional order")
    func recommendedProvidersMatchTopOfRegionalOrder() {
        for lang in ResolvedAppLanguage.allCases {
            #expect(ASRProviderOption.recommended(for: lang) == ASRProviderOption.ordered(for: lang).first)
            #expect(LLMProviderOption.recommended(for: lang) == LLMProviderOption.ordered(for: lang).first)
        }
        #expect(ASRProviderOption.recommended(for: .zhHans) == .volcSeedASR)
        #expect(ASRProviderOption.recommended(for: .en) == .openAIWhisper)
        #expect(ASRProviderOption.recommended(for: .ja) == .openAIWhisper)
        #expect(LLMProviderOption.recommended(for: .zhHans) == .deepseek)
        #expect(LLMProviderOption.recommended(for: .en) == .openai)
        #expect(LLMProviderOption.recommended(for: .ja) == .openai)
    }

    @Test("All localized UI enums and format strings resolve cleanly across zh-Hans, en, and ja")
    func allLocalizedEnumsResolveCleanlyInAllLanguages() {
        let original = L10n.currentLanguage
        defer { L10n.setLanguage(original) }

        let leakedPrefixes = ["sidebar.", "settings.", "language.", "engines.", "llm.", "asr.", "hotkey.", "style.", "lang.", "mode.", "lexicon.", "mic.", "trigger.", "appearance.", "pillStyle."]

        for lang in ResolvedAppLanguage.allCases {
            L10n.setLanguage(lang)

            var rendered: [String] = []
            rendered += SidebarTab.allCases.map(\.title)
            rendered += SettingsSectionTab.allCases.map(\.title)
            rendered += AppAppearanceOption.allCases.map(\.title)
            rendered += FloatingPillStyleOption.allCases.map(\.title)
            rendered += TranslationLanguage.allCases.flatMap { [$0.displayName, $0.shortBadge] }
            rendered += TranslationSourceOption.allOptions.flatMap { [$0.displayName, $0.shortBadge] }
            rendered += [DictationMode.dictate, .rewriteSelection, .translate].map(\.localizedTitle)
            rendered += TriggerKeyOption.allCases.flatMap { [$0.displayName, $0.shortLabel, $0.compactSidebarLabel] }
            rendered += ASRProviderOption.allCases.flatMap { [$0.title, $0.shortName] }
            rendered += LLMProviderOption.allCases.flatMap { [$0.title, $0.shortName, $0.subtitle] }
            rendered += TriggerBehavior.allCases.map(\.displayName)
            rendered += FormattingStyle.allCases.map(\.displayName)
            rendered += LexiconCategory.allCases.map(\.localizedTitle)
            rendered += AudioInputDeviceCategory.allCases.map(\.sectionTitle)
            rendered += AppLanguageOption.allCases.flatMap { [$0.nativeTitle, $0.subtitle] }

            for text in rendered {
                #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                for prefix in leakedPrefixes {
                    #expect(!text.hasPrefix(prefix), "Leaked raw L10n key '\(text)' in \(lang.rawValue)")
                }
            }

            // Exercise format strings with arguments to ensure placeholder types match across all 3 languages
            #expect(L10n.f("sidebar.vip.daysLeft", 12).contains("12"))
            #expect(L10n.f("engines.vip.activeRemaining", 85).contains("85"))
            #expect(L10n.f("engines.vip.stripRemaining", 80, 15).contains("80"))
            #expect(L10n.f("engines.local.downloading", 42).contains("42"))
            let usage = L10n.f("settings.account.usageSummary", 1234, 2.5)
            #expect(usage.contains("1,234") && usage.contains("2.5"))
            #expect(L10n.f("engines.voucher.remaining", "TZ-1234", 12.5, 60.0).contains("TZ-1234"))
        }
    }
}
