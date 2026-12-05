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
}
