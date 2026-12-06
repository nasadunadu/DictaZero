import Foundation
import Testing
@testable import TypeZeroKit

struct GoldenCorpusPayload: Decodable, Sendable {
    struct FuzzyPair: Decodable, Sendable, CustomTestStringConvertible {
        let id: String
        let termA: String
        let termB: String
        let shouldMatch: Bool
        var testDescription: String { "\(id): \(termA) <-> \(termB)" }
    }

    struct FormattingCase: Decodable, Sendable, CustomTestStringConvertible {
        let id: String
        let input: String
        let appName: String
        let bundleID: String
        let customStyle: String
        let applyChineseRules: Bool
        let expected: String
        var testDescription: String { id }
    }

    struct AntiTranslationCase: Decodable, Sendable, CustomTestStringConvertible {
        let id: String
        let rawInput: String
        let llmOutput: String
        let expected: String
        var testDescription: String { id }
    }

    struct StructuredTranslationCase: Decodable, Sendable, CustomTestStringConvertible {
        let id: String
        let rawLLM: String
        let fallbackSource: String
        let expectedSource: String
        let expectedTranslation: String
        var testDescription: String { id }
    }

    struct IMEAntiPoisonCase: Decodable, Sendable, CustomTestStringConvertible {
        let id: String
        let injected: String
        let edited: String
        let expectAccepted: Bool
        let expectedWrong: String?
        let expectedCorrected: String?
        var testDescription: String { id }
    }

    struct LegacyConfigCase: Decodable, Sendable, CustomTestStringConvertible {
        let id: String
        let json: String
        let expectedASR: String
        let expectedOpenAIModel: String
        let expectedSpeechLocale: String
        let expectedInlineTyping: Bool
        var testDescription: String { id }
    }

    let fuzzyPhoneticPairs: [FuzzyPair]
    let postFormattingCases: [FormattingCase]
    let antiTranslationCases: [AntiTranslationCase]
    let structuredTranslationCases: [StructuredTranslationCase]
    let imeAntiPoisonCases: [IMEAntiPoisonCase]
    let legacyConfigs: [LegacyConfigCase]

    static let shared: GoldenCorpusPayload = {
        guard let url = Bundle.module.url(forResource: "golden_corpus", withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(GoldenCorpusPayload.self, from: data) else {
            return GoldenCorpusPayload(
                fuzzyPhoneticPairs: [],
                postFormattingCases: [],
                antiTranslationCases: [],
                structuredTranslationCases: [],
                imeAntiPoisonCases: [],
                legacyConfigs: []
            )
        }
        return decoded
    }()
}

@Suite("Declarative JSON Golden Corpus Regression", .tags(.t1, .flow, .boundary))
struct GoldenCorpusTests {
    @Test("Golden corpus JSON fixture loads non-empty tables")
    func fixtureLoaded() {
        #expect(!GoldenCorpusPayload.shared.fuzzyPhoneticPairs.isEmpty)
        #expect(!GoldenCorpusPayload.shared.postFormattingCases.isEmpty)
        #expect(!GoldenCorpusPayload.shared.legacyConfigs.isEmpty)
    }

    @Test("Fuzzy phonetic skeleton table-driven pairs", arguments: GoldenCorpusPayload.shared.fuzzyPhoneticPairs)
    func fuzzyPhoneticSkeleton(pair: GoldenCorpusPayload.FuzzyPair) {
        let matched = (PhoneticIndexer.fuzzySkeleton(pair.termA) == PhoneticIndexer.fuzzySkeleton(pair.termB))
        #expect(matched == pair.shouldMatch)
    }

    @Test("Post-formatting rules across apps and custom styles", arguments: GoldenCorpusPayload.shared.postFormattingCases)
    func postFormattingMatrix(tc: GoldenCorpusPayload.FormattingCase) {
        var cfg = LLMConfig.default
        cfg.customStylePrompt = tc.customStyle
        let ctx = ActiveScreenContext(
            appName: tc.appName,
            bundleID: tc.bundleID,
            windowTitle: "",
            selectedText: "",
            precedingText: "",
            hasFocusedTextInput: true
        )
        let actual = PolishEngine.applyPostFormattingRules(
            tc.input,
            context: ctx,
            config: cfg,
            applyChineseRules: tc.applyChineseRules
        )
        #expect(actual == tc.expected)
    }

    @Test("Anti-translation hallucination circuit breaker", arguments: GoldenCorpusPayload.shared.antiTranslationCases)
    func antiTranslationGuard(tc: GoldenCorpusPayload.AntiTranslationCase) {
        let guarded = PolishEngine.guardAgainstUnexpectedTranslation(rawInput: tc.rawInput, llmOutput: tc.llmOutput)
        #expect(guarded == tc.expected)
    }

    @Test("Structured two-stage <source>/<translation> parser", arguments: GoldenCorpusPayload.shared.structuredTranslationCases)
    func structuredTranslationParser(tc: GoldenCorpusPayload.StructuredTranslationCase) {
        let parsed = PolishEngine.parseStructuredTranslation(tc.rawLLM, fallbackSource: tc.fallbackSource)
        #expect(parsed.correctedSource == tc.expectedSource)
        #expect(parsed.translation == tc.expectedTranslation)
    }

    @Test("IME Pinyin pre-edit anti-poisoning auto-learn gate", arguments: GoldenCorpusPayload.shared.imeAntiPoisonCases)
    func imeAntiPoisonMatrix(tc: GoldenCorpusPayload.IMEAntiPoisonCase) {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("tz_corpus_\(UUID().uuidString).json")
        defer { try? FileManager.default.trashItem(at: tmpURL, resultingItemURL: nil) }
        let store = PersonalLexiconStore(customStorageURL: tmpURL)
        let learned = store.learnFromManualEditIfApplicable(injectedText: tc.injected, editedBoxValue: tc.edited)
        #expect((learned != nil) == tc.expectAccepted)
        #expect(learned?.wrong == tc.expectedWrong)
        #expect(learned?.corrected == tc.expectedCorrected)
    }

    @Test("Cross-version config.json forward migration matrix", arguments: GoldenCorpusPayload.shared.legacyConfigs)
    func legacyConfigHydration(tc: GoldenCorpusPayload.LegacyConfigCase) throws {
        let decoded = try JSONDecoder().decode(LLMConfig.self, from: Data(tc.json.utf8))
        #expect(decoded.asrProvider.rawValue == tc.expectedASR)
        #expect(decoded.openAIASRModel == tc.expectedOpenAIModel)
        #expect(decoded.speechLocale == tc.expectedSpeechLocale)
        #expect(decoded.enableLiveInlineTyping == tc.expectedInlineTyping)
    }

    @Test("Submit-time AutoLearn captures rapid pre-Enter homophone fixes (e.g. 杨木路/量目录 -> 良睦路) while blocking IME preedit")
    @MainActor
    func submitTimeAutoLearnRegression() {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_autolearn_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.trashItem(at: tmpDir, resultingItemURL: nil) }
        let appState = AppState(forQAPreview: true, isolatedStorageDirectory: tmpDir)

        // Case 1: Live box already cleared by Enter, fallback to cached pre-send snapshot (杨木路 -> 良睦路)
        let ok1 = appState.evaluateAutoLearnOnSubmit(
            injectedText: "杨木路的牌子不用立在路上，还是放在墙上吧。\n\n还是要稍微没有这种违和感。",
            liveBoxValue: "",
            lastObservedSnapshot: "良睦路的牌子不用立在路上，还是放在墙上吧。\n\n还是要稍微没有这种违和感。"
        )
        #expect(ok1 == true)
        #expect(appState.lexiconStore.entries.contains { $0.category == .autoLearned && ($0.term == "良睦路" || $0.term == "良睦") })

        // Case 2: Live box still holds edited text on Enter keyDown (量目录 -> 良睦路)
        let ok2 = appState.evaluateAutoLearnOnSubmit(
            injectedText: "量目录这个我手动纠错了很多次，但都没有生效，怎么回事啊？",
            liveBoxValue: "良睦路这个我手动纠错了很多次，但都没有生效，怎么回事啊？",
            lastObservedSnapshot: nil
        )
        #expect(ok2 == true)
        #expect(appState.lexiconStore.entries.contains { $0.category == .autoLearned && ($0.term == "良睦路" || $0.term == "良睦") })

        // Case 3: Uncommitted IME Pinyin preedit is still strictly blocked on Enter
        let blocked = appState.evaluateAutoLearnOnSubmit(
            injectedText: "量目录这个我手动纠错了很多次",
            liveBoxValue: "liang'mu'lu这个我手动纠错了很多次",
            lastObservedSnapshot: nil
        )
        #expect(blocked == false)
    }
}
