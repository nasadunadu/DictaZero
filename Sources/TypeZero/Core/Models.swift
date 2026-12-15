import Foundation

public enum SidebarTab: String, CaseIterable, Identifiable, Sendable {
    case home = "主页"
    case history = "历史"
    case dictionary = "词库"
    case personalization = "场景增强/习惯学习"
    case style = "整理深度"
    case translation = "双语翻译"
    case engines = "语音/文字引擎"
    case pet = "桌面搭子"
    case language = "语言"
    case settings = "设置"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return L10n.t("sidebar.home")
        case .history: return L10n.t("sidebar.history")
        case .dictionary: return L10n.t("sidebar.dictionary")
        case .personalization: return L10n.t("sidebar.personalization")
        case .style: return L10n.t("sidebar.style")
        case .translation: return L10n.t("sidebar.translation")
        case .engines: return L10n.t("sidebar.engines")
        case .pet: return L10n.t("sidebar.pet")
        case .language: return L10n.t("sidebar.language")
        case .settings: return L10n.t("sidebar.settings")
        }
    }

    public var icon: String {
        switch self {
        case .home: return "house"
        case .history: return "clock"
        case .dictionary: return "book.closed"
        case .personalization: return "brain.head.profile"
        case .style: return "paintbrush"
        case .translation: return "globe"
        case .engines: return "waveform"
        case .pet: return "cat"
        case .language: return "character.bubble"
        case .settings: return "gearshape"
        }
    }

    public var activeIcon: String {
        switch self {
        case .home: return "house.fill"
        case .history: return "clock.fill"
        case .dictionary: return "book.closed.fill"
        case .personalization: return "brain.head.profile"
        case .style: return "paintbrush.fill"
        case .translation: return "globe"
        case .engines: return "waveform"
        case .pet: return "cat.fill"
        case .language: return "character.bubble.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

public enum SettingsSectionTab: String, CaseIterable, Identifiable, Sendable {
    case general = "通用与快捷键"
    case account = "账户与关于"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return L10n.t("settings.tab.general")
        case .account: return L10n.t("settings.tab.account")
        }
    }

    public var icon: String {
        switch self {
        case .general: return "command"
        case .account: return "person.crop.circle"
        }
    }
}

public enum EnginePanelMode: String, Sendable {
    case official
    case custom
}

public enum AppAppearanceOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return L10n.t("appearance.system")
        case .light: return L10n.t("appearance.light")
        case .dark: return L10n.t("appearance.dark")
        }
    }
}

public enum FloatingPillStyleOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case obsidian = "obsidian"
    case frostedLight = "frostedLight"
    case system = "system"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .obsidian: return L10n.t("pillStyle.obsidian")
        case .frostedLight: return L10n.t("pillStyle.frostedLight")
        case .system: return L10n.t("pillStyle.system")
        }
    }
}

public enum TranslationLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case zhCN = "zh-CN"
    case en = "en"
    case ja = "ja"
    case es = "es"
    case ko = "ko"
    case fr = "fr"
    case de = "de"
    case zhTW = "zh-TW"
    case ru = "ru"
    case pt = "pt"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .zhCN: return L10n.t("lang.zhCN")
        case .en: return L10n.t("lang.en")
        case .ja: return L10n.t("lang.ja")
        case .es: return L10n.t("lang.es")
        case .ko: return L10n.t("lang.ko")
        case .fr: return L10n.t("lang.fr")
        case .de: return L10n.t("lang.de")
        case .zhTW: return L10n.t("lang.zhTW")
        case .ru: return L10n.t("lang.ru")
        case .pt: return L10n.t("lang.pt")
        }
    }

    public var shortBadge: String {
        switch self {
        case .zhCN: return L10n.t("lang.short.zhCN")
        case .en: return L10n.t("lang.short.en")
        case .ja: return L10n.t("lang.short.ja")
        case .es: return L10n.t("lang.short.es")
        case .ko: return L10n.t("lang.short.ko")
        case .fr: return L10n.t("lang.short.fr")
        case .de: return L10n.t("lang.short.de")
        case .zhTW: return L10n.t("lang.short.zhTW")
        case .ru: return L10n.t("lang.short.ru")
        case .pt: return L10n.t("lang.short.pt")
        }
    }

    public var promptName: String {
        switch self {
        case .zhCN: return "Simplified Chinese"
        case .en: return "English"
        case .ja: return "Japanese"
        case .es: return "Spanish"
        case .ko: return "Korean"
        case .fr: return "French"
        case .de: return "German"
        case .zhTW: return "Traditional Chinese"
        case .ru: return "Russian"
        case .pt: return "Portuguese"
        }
    }

    public var asrLocale: String {
        switch self {
        case .zhCN: return "zh-CN"
        case .en: return "en-US"
        case .ja: return "ja-JP"
        case .es: return "es-ES"
        case .ko: return "ko-KR"
        case .fr: return "fr-FR"
        case .de: return "de-DE"
        case .zhTW: return "zh-TW"
        case .ru: return "ru-RU"
        case .pt: return "pt-BR"
        }
    }

    /// SenseVoice local offline model natively supports Chinese, English, Japanese, and Korean.
    public var senseVoiceSupported: Bool {
        switch self {
        case .zhCN, .en, .ja, .ko, .zhTW:
            return true
        case .es, .fr, .de, .ru, .pt:
            return false
        }
    }

    public var usesChinesePostFormatting: Bool {
        self == .zhCN || self == .zhTW
    }
}

public enum TranslationSourceOption: Equatable, Hashable, Identifiable, Sendable {
    case auto
    case language(TranslationLanguage)

    public static var allOptions: [TranslationSourceOption] {
        [.auto] + TranslationLanguage.allCases.map { .language($0) }
    }

    public var id: String { rawValue }

    public var rawValue: String {
        switch self {
        case .auto: return "auto"
        case .language(let lang): return lang.rawValue
        }
    }

    public init(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "auto" {
            self = .auto
        } else if let lang = TranslationLanguage(rawValue: trimmed) {
            self = .language(lang)
        } else {
            self = .auto
        }
    }

    public var displayName: String {
        switch self {
        case .auto: return L10n.t("lang.auto")
        case .language(let lang): return lang.displayName
        }
    }

    public var shortBadge: String {
        switch self {
        case .auto: return L10n.t("lang.short.auto")
        case .language(let lang): return lang.shortBadge
        }
    }

    public var asrLocale: String {
        switch self {
        case .auto: return "auto"
        case .language(let lang): return lang.asrLocale
        }
    }

    public var isSupportedByLocalSenseVoice: Bool {
        switch self {
        case .auto: return true
        case .language(let lang): return lang.senseVoiceSupported
        }
    }
}

public enum DictationMode: String, Codable, Sendable {
    case dictate = "口述成稿"
    case rewriteSelection = "选中改写"
    case translate = "语音翻译"

    public var localizedTitle: String {
        switch self {
        case .dictate: return L10n.t("mode.dictate")
        case .rewriteSelection: return L10n.t("mode.rewriteSelection")
        case .translate: return L10n.t("mode.translate")
        }
    }
}

public enum PipelinePhase: Equatable {
    case idle
    case listening(livePreview: String, mode: DictationMode)
    case polishing(rawText: String, mode: DictationMode = .dictate)
    case completed(finalText: String, latencyMs: Int, mode: DictationMode = .dictate, sourceDraft: String = "")
    case savedToClipboard(textPreview: String)
    case error(message: String)
}

public enum TriggerKeyOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case fnKey = "fn"
    case leftOption = "leftOption"
    case rightOption = "rightOption"
    case leftCommand = "leftCommand"
    case rightCommand = "rightCommand"
    case leftControl = "leftControl"
    case rightControl = "rightControl"
    case leftShift = "leftShift"
    case rightShift = "rightShift"
    case optionSpace = "optionSpace"
    case custom = "custom"

    public var id: String { rawValue }

    /// Ordered 2×5 symmetric preset matrix (Row 1: Fn + Left/Right Option + Left/Right Command; Row 2: ⌥Space + Left/Right Control + Left/Right Shift).
    public static let presetMatrixOrder: [TriggerKeyOption] = [
        .fnKey, .leftOption, .rightOption, .leftCommand, .rightCommand,
        .optionSpace, .leftControl, .rightControl, .leftShift, .rightShift
    ]

    public var displayName: String {
        switch self {
        case .fnKey: return L10n.t("hotkey.fn.display")
        case .leftOption: return L10n.t("hotkey.leftOption.display")
        case .rightOption: return L10n.t("hotkey.rightOption.display")
        case .leftCommand: return L10n.t("hotkey.leftCommand.display")
        case .rightCommand: return L10n.t("hotkey.rightCommand.display")
        case .leftControl: return L10n.t("hotkey.leftControl.display")
        case .rightControl: return L10n.t("hotkey.rightControl.display")
        case .leftShift: return L10n.t("hotkey.leftShift.display")
        case .rightShift: return L10n.t("hotkey.rightShift.display")
        case .optionSpace: return "Option + Space (⌥Space)"
        case .custom: return L10n.t("hotkey.custom.display")
        }
    }

    public var shortLabel: String {
        switch self {
        case .fnKey: return L10n.t("hotkey.fn.short")
        case .leftOption: return L10n.t("hotkey.leftOption.short")
        case .rightOption: return L10n.t("hotkey.rightOption.short")
        case .leftCommand: return L10n.t("hotkey.leftCommand.short")
        case .rightCommand: return L10n.t("hotkey.rightCommand.short")
        case .leftControl: return L10n.t("hotkey.leftControl.short")
        case .rightControl: return L10n.t("hotkey.rightControl.short")
        case .leftShift: return L10n.t("hotkey.leftShift.short")
        case .rightShift: return L10n.t("hotkey.rightShift.short")
        case .optionSpace: return "⌥ + Space"
        case .custom: return L10n.t("hotkey.custom.short")
        }
    }

    public var compactSidebarLabel: String {
        switch self {
        case .fnKey: return L10n.t("hotkey.fn.compact")
        case .leftOption: return L10n.t("hotkey.leftOption.compact")
        case .rightOption: return L10n.t("hotkey.rightOption.compact")
        case .leftCommand: return L10n.t("hotkey.leftCommand.compact")
        case .rightCommand: return L10n.t("hotkey.rightCommand.compact")
        case .leftControl: return L10n.t("hotkey.leftControl.compact")
        case .rightControl: return L10n.t("hotkey.rightControl.compact")
        case .leftShift: return L10n.t("hotkey.leftShift.compact")
        case .rightShift: return L10n.t("hotkey.rightShift.compact")
        case .optionSpace: return "⌥ + Space"
        case .custom: return L10n.t("hotkey.custom.compact")
        }
    }

    /// Left-side typing modifiers frequently used in `⌘+C` / `⇧+A` / `⌃+C` combos — protected by hold-to-talk combo debounce.
    public var isComboProneLeftModifier: Bool {
        switch self {
        case .leftOption, .leftCommand, .leftControl, .leftShift:
            return true
        default:
            return false
        }
    }

    public var isSingleModifierKey: Bool {
        switch self {
        case .optionSpace, .custom:
            return false
        default:
            return true
        }
    }
}

public struct CustomHotkeySpec: Codable, Equatable, Sendable {
    public var keyCode: UInt16
    public var carbonModifiers: UInt32
    public var label: String

    /// Default custom shortcut: `⌃ + Space` (`kVK_Space = 49`, `controlKey = 4096`)
    public static let `default` = CustomHotkeySpec(keyCode: 49, carbonModifiers: 4096, label: "⌃ + Space")

    public init(keyCode: UInt16, carbonModifiers: UInt32, label: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.label = label
    }
}

public enum ASRProviderOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case volcSeedASR = "volcSeedASR"
    case openAIWhisper = "openAIWhisper"
    case localSenseVoice = "localSenseVoice"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .volcSeedASR: return L10n.t("asr.volcSeedASR.title")
        case .openAIWhisper: return L10n.t("asr.openAIWhisper.title")
        case .localSenseVoice: return L10n.t("asr.localSenseVoice.title")
        }
    }

    public var shortName: String {
        switch self {
        case .volcSeedASR: return L10n.t("asr.volcSeedASR.short")
        case .openAIWhisper: return "OpenAI / Groq"
        case .localSenseVoice: return L10n.t("asr.localSenseVoice.short")
        }
    }
}

public enum LLMProviderOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case deepseek = "deepseek"
    case volcengine = "volcengine"
    case dashscope = "dashscope"
    case openai = "openai"
    case gemini = "gemini"
    case anthropic = "anthropic"
    case custom = "custom"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .deepseek: return "DeepSeek 4 Flash"
        case .volcengine: return L10n.t("llm.volcengine.title")
        case .dashscope: return L10n.t("llm.dashscope.title")
        case .openai: return "OpenAI GPT"
        case .gemini: return "Google Gemini"
        case .anthropic: return "Anthropic Claude"
        case .custom: return L10n.t("llm.custom.title")
        }
    }

    public var shortName: String {
        switch self {
        case .deepseek: return "DeepSeek"
        case .volcengine: return L10n.t("llm.volcengine.short")
        case .dashscope: return L10n.t("llm.dashscope.short")
        case .openai: return "OpenAI"
        case .gemini: return "Gemini"
        case .anthropic: return "Claude"
        case .custom: return L10n.t("llm.custom.short")
        }
    }

    public var subtitle: String {
        switch self {
        case .deepseek: return L10n.t("llm.deepseek.subtitle")
        case .volcengine: return L10n.t("llm.volcengine.subtitle")
        case .dashscope: return L10n.t("llm.dashscope.subtitle")
        case .openai: return L10n.t("llm.openai.subtitle")
        case .gemini: return L10n.t("llm.gemini.subtitle")
        case .anthropic: return L10n.t("llm.anthropic.subtitle")
        case .custom: return L10n.t("llm.custom.subtitle")
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .deepseek: return "https://api.deepseek.com/v1"
        case .volcengine: return "https://ark.cn-beijing.volces.com/api/v3"
        case .dashscope: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .openai: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .custom: return "https://api.siliconflow.cn/v1"
        }
    }

    public var defaultModelName: String {
        switch self {
        case .deepseek: return "deepseek-flash"
        case .volcengine: return "doubao-seed-2-1-lite-260915"
        case .dashscope: return "qwen-flash"
        case .openai: return "gpt-4.1-mini"
        case .gemini: return "gemini-3.8-flash"
        case .anthropic: return "claude-haiku-5-5"
        case .custom: return "deepseek-ai/DeepSeek-V3"
        }
    }

    public static func infer(from baseURL: String) -> LLMProviderOption {
        let u = baseURL.lowercased()
        if u.contains("deepseek.com") { return .deepseek }
        if u.contains("volces.com") || u.contains("volcengine") { return .volcengine }
        if u.contains("aliyuncs.com") { return .dashscope }
        if u.contains("openai.com") { return .openai }
        if u.contains("generativelanguage.googleapis.com") { return .gemini }
        if u.contains("anthropic.com") { return .anthropic }
        return .custom
    }
}

public enum TriggerBehavior: String, CaseIterable, Codable, Identifiable {
    case tapToggle = "tapToggle"
    case holdToTalk = "holdToTalk"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tapToggle: return L10n.t("trigger.tapToggle")
        case .holdToTalk: return L10n.t("trigger.holdToTalk")
        }
    }
}

public enum FormattingStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case structured = "structured"
    case lightPolish = "lightPolish"
    case verbatimLocal = "verbatimLocal"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .structured: return L10n.t("style.structured.display")
        case .lightPolish: return L10n.t("style.lightPolish.display")
        case .verbatimLocal: return L10n.t("style.verbatimLocal.display")
        }
    }
}

public enum LexiconCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case person = "人名/称呼"
    case project = "项目/技术"
    case finance = "标的/商业"
    case memo = "纪要/备忘"
    case browser = "浏览高频"
    case autoLearned = "纠错自学习"

    public var id: String { rawValue }

    public var localizedTitle: String {
        switch self {
        case .person: return L10n.t("lexicon.category.person")
        case .project: return L10n.t("lexicon.category.project")
        case .finance: return L10n.t("lexicon.category.finance")
        case .memo: return L10n.t("lexicon.category.memo")
        case .browser: return L10n.t("lexicon.category.browser")
        case .autoLearned: return L10n.t("lexicon.category.autoLearned")
        }
    }
}

public struct LexiconEntry: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var term: String
    public var aliases: [String]
    public var phoneticKey: String
    public var category: LexiconCategory
    public var weight: Int
    public var hitCount: Int
    public var createdAt: Date
    public var domains: [SceneDomain]
    public var lastHitAt: Date?
    public var missRescueCount: Int
    public var source: LexiconSource

    public init(
        id: UUID = UUID(),
        term: String,
        aliases: [String] = [],
        phoneticKey: String = "",
        category: LexiconCategory = .project,
        weight: Int = 1,
        hitCount: Int = 0,
        createdAt: Date = Date(),
        domains: [SceneDomain] = [],
        lastHitAt: Date? = nil,
        missRescueCount: Int = 0,
        source: LexiconSource? = nil
    ) {
        self.id = id
        self.term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        self.aliases = aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        self.phoneticKey = phoneticKey.isEmpty ? PhoneticIndexer.normalize(term) : phoneticKey
        self.category = category
        self.weight = weight
        self.hitCount = hitCount
        self.createdAt = createdAt
        self.domains = domains
        self.lastHitAt = lastHitAt
        self.missRescueCount = missRescueCount
        self.source = source ?? (category == .autoLearned ? .autoLearned : (category == .browser || category == .memo ? .imported : .manual))
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        self.term = (try? c.decode(String.self, forKey: .term)) ?? ""
        self.aliases = (try? c.decode([String].self, forKey: .aliases)) ?? []
        let decodedPhonetic = (try? c.decode(String.self, forKey: .phoneticKey)) ?? ""
        self.phoneticKey = decodedPhonetic.isEmpty ? PhoneticIndexer.normalize(self.term) : decodedPhonetic
        let decodedCat = (try? c.decode(LexiconCategory.self, forKey: .category)) ?? .project
        self.category = decodedCat
        self.weight = (try? c.decode(Int.self, forKey: .weight)) ?? 5
        self.hitCount = (try? c.decode(Int.self, forKey: .hitCount)) ?? 0
        self.createdAt = (try? c.decode(Date.self, forKey: .createdAt)) ?? Date()
        self.domains = (try? c.decode([SceneDomain].self, forKey: .domains)) ?? []
        self.lastHitAt = try? c.decode(Date.self, forKey: .lastHitAt)
        self.missRescueCount = (try? c.decode(Int.self, forKey: .missRescueCount)) ?? 0
        self.source = (try? c.decode(LexiconSource.self, forKey: .source))
            ?? (decodedCat == .autoLearned ? .autoLearned : (decodedCat == .browser || decodedCat == .memo ? .imported : .manual))
    }
}

public struct DictationRecord: Identifiable, Codable, Sendable {
    public var id: UUID
    public var timestamp: Date
    public var rawTranscript: String
    public var polishedText: String
    public var durationSeconds: Double
    public var polishLatencyMs: Int
    public var targetAppName: String
    public var mode: DictationMode
    public var matchedTerms: [String]
    public var translationSummary: String?
    public var correctedSource: String?
    public var targetBundleID: String?
    public var sceneDomain: SceneDomain?
    public var inputKind: InputFieldKind?
    public var siteHint: String?

    public var characterCount: Int {
        polishedText.count
    }

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        rawTranscript: String,
        polishedText: String,
        durationSeconds: Double,
        polishLatencyMs: Int,
        targetAppName: String,
        mode: DictationMode = .dictate,
        matchedTerms: [String] = [],
        translationSummary: String? = nil,
        correctedSource: String? = nil,
        targetBundleID: String? = nil,
        sceneDomain: SceneDomain? = nil,
        inputKind: InputFieldKind? = nil,
        siteHint: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.rawTranscript = rawTranscript
        self.polishedText = polishedText
        self.durationSeconds = max(0.2, durationSeconds)
        self.polishLatencyMs = polishLatencyMs
        self.targetAppName = targetAppName
        self.mode = mode
        self.matchedTerms = matchedTerms
        self.translationSummary = translationSummary
        self.correctedSource = correctedSource
        self.targetBundleID = targetBundleID
        self.sceneDomain = sceneDomain
        self.inputKind = inputKind
        self.siteHint = siteHint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        self.timestamp = (try? c.decode(Date.self, forKey: .timestamp)) ?? Date()
        self.rawTranscript = (try? c.decode(String.self, forKey: .rawTranscript)) ?? ""
        self.polishedText = (try? c.decode(String.self, forKey: .polishedText)) ?? ""
        self.durationSeconds = max(0.2, (try? c.decode(Double.self, forKey: .durationSeconds)) ?? 0.2)
        self.polishLatencyMs = (try? c.decode(Int.self, forKey: .polishLatencyMs)) ?? 0
        self.targetAppName = (try? c.decode(String.self, forKey: .targetAppName)) ?? ""
        self.mode = (try? c.decode(DictationMode.self, forKey: .mode)) ?? .dictate
        self.matchedTerms = (try? c.decode([String].self, forKey: .matchedTerms)) ?? []
        self.translationSummary = try? c.decode(String.self, forKey: .translationSummary)
        self.correctedSource = try? c.decode(String.self, forKey: .correctedSource)
        self.targetBundleID = try? c.decode(String.self, forKey: .targetBundleID)
        self.sceneDomain = try? c.decode(SceneDomain.self, forKey: .sceneDomain)
        self.inputKind = try? c.decode(InputFieldKind.self, forKey: .inputKind)
        self.siteHint = try? c.decode(String.self, forKey: .siteHint)
    }
}

public struct LLMConfig: Codable, Equatable {
    public var selectedProvider: LLMProviderOption
    public var baseURL: String
    public var modelName: String
    public var customBaseURL: String
    public var providerModels: [String: String]
    public var formattingStyle: FormattingStyle
    public var asrProvider: ASRProviderOption
    public var openAIASRBaseURL: String
    public var openAIASRModel: String
    public var enableVolcSeedASR: Bool
    public var enableLiveInlineTyping: Bool
    public var enableFastBypassForShortPhrases: Bool
    public var stripTrailingPeriodInChatApps: Bool
    public var enablePanguSpacing: Bool
    public var enableWhisperAGC: Bool
    public var enableInstantMicWarmStandby: Bool
    public var enableAutoLearn: Bool
    public var enableAutoMuteDuringDictation: Bool
    public var showInDock: Bool
    public var speechLocale: String
    public var speechLocaleExplicitlySet: Bool
    public var useOfficialCloudTrial: Bool
    public var appearance: AppAppearanceOption
    public var floatingPillStyle: FloatingPillStyleOption
    public var customStylePrompt: String
    public var preferredMicDeviceUID: String
    public var preferredMicDeviceName: String
    public var enableTranslationHotkey: Bool
    public var translationSourceLanguage: String
    public var translationTargetLanguage: TranslationLanguage
    public var appLanguage: AppLanguageOption
    public var personalization: PersonalizationConfig
    public var enableDiagnosticTelemetry: Bool
    public var enableAccountLinkedDiagnostics: Bool
    public var historyRetentionLimit: Int

    public static let maxCustomStylePromptLength = 5000
    public static let customStyleSoftWarningLength = 800
    public static let `default` = LLMConfig()

    public var normalizedCustomStylePrompt: String {
        let trimmed = customStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.count <= Self.maxCustomStylePromptLength {
            return trimmed
        }
        return String(trimmed.prefix(Self.maxCustomStylePromptLength))
    }

    /// Maps `speechLocale` (`"auto"`, `"zh-CN"`, `"en-US"`, etc.) to sherpa-onnx SenseVoice language token.
    public static func senseVoiceLanguageCode(for speechLocale: String) -> String {
        let trimmed = speechLocale.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == "auto" {
            return "auto"
        }
        if trimmed == "yue" || trimmed == "zh-hk" || trimmed == "zh_hk" {
            return "yue"
        }
        let head = trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? trimmed
        switch head {
        case "zh", "en", "ja", "ko", "yue":
            return head
        default:
            return "auto"
        }
    }

    public init(
        selectedProvider: LLMProviderOption? = nil,
        baseURL: String = "https://api.deepseek.com/v1",
        modelName: String = "deepseek-flash",
        customBaseURL: String = "https://api.siliconflow.cn/v1",
        providerModels: [String: String] = [:],
        formattingStyle: FormattingStyle = .structured,
        asrProvider: ASRProviderOption? = nil,
        openAIASRBaseURL: String = "https://api.openai.com/v1",
        openAIASRModel: String = OpenAITranscriptionClient.defaultFileModel,
        enableVolcSeedASR: Bool = true,
        enableLiveInlineTyping: Bool = true,
        enableFastBypassForShortPhrases: Bool = true,
        stripTrailingPeriodInChatApps: Bool = true,
        enablePanguSpacing: Bool = true,
        enableWhisperAGC: Bool = true,
        enableInstantMicWarmStandby: Bool = false,
        enableAutoLearn: Bool = true,
        enableAutoMuteDuringDictation: Bool = true,
        showInDock: Bool = false,
        speechLocale: String = "auto",
        speechLocaleExplicitlySet: Bool = false,
        useOfficialCloudTrial: Bool = false,
        appearance: AppAppearanceOption = .system,
        floatingPillStyle: FloatingPillStyleOption = .obsidian,
        customStylePrompt: String = "",
        preferredMicDeviceUID: String = "auto",
        preferredMicDeviceName: String = "",
        enableTranslationHotkey: Bool = true,
        translationSourceLanguage: String = "auto",
        translationTargetLanguage: TranslationLanguage = .en,
        appLanguage: AppLanguageOption = .system,
        personalization: PersonalizationConfig = .default,
        enableDiagnosticTelemetry: Bool = true,
        enableAccountLinkedDiagnostics: Bool = false,
        historyRetentionLimit: Int = 1000
    ) {
        let resolvedProvider = selectedProvider ?? LLMProviderOption.infer(from: baseURL)
        self.selectedProvider = resolvedProvider
        self.baseURL = baseURL
        self.modelName = modelName
        self.customBaseURL = (resolvedProvider == .custom && !baseURL.isEmpty) ? baseURL : customBaseURL
        var mergedModels = providerModels
        mergedModels[resolvedProvider.rawValue] = modelName
        self.providerModels = mergedModels
        self.formattingStyle = formattingStyle
        let resolvedASR = asrProvider ?? (enableVolcSeedASR ? .volcSeedASR : .localSenseVoice)
        self.asrProvider = resolvedASR
        self.openAIASRBaseURL = openAIASRBaseURL
        self.openAIASRModel = openAIASRModel
        self.enableVolcSeedASR = (resolvedASR == .volcSeedASR)
        self.enableLiveInlineTyping = enableLiveInlineTyping
        self.enableFastBypassForShortPhrases = enableFastBypassForShortPhrases
        self.stripTrailingPeriodInChatApps = stripTrailingPeriodInChatApps
        self.enablePanguSpacing = enablePanguSpacing
        self.enableWhisperAGC = enableWhisperAGC
        self.enableInstantMicWarmStandby = enableInstantMicWarmStandby
        self.enableAutoLearn = enableAutoLearn
        self.enableAutoMuteDuringDictation = enableAutoMuteDuringDictation
        self.showInDock = showInDock
        self.speechLocale = speechLocale
        self.speechLocaleExplicitlySet = speechLocaleExplicitlySet
        self.useOfficialCloudTrial = useOfficialCloudTrial
        self.appearance = appearance
        self.floatingPillStyle = floatingPillStyle
        self.customStylePrompt = customStylePrompt
        self.preferredMicDeviceUID = preferredMicDeviceUID
        self.preferredMicDeviceName = preferredMicDeviceName
        self.enableTranslationHotkey = enableTranslationHotkey
        self.translationSourceLanguage = translationSourceLanguage
        self.translationTargetLanguage = translationTargetLanguage
        self.appLanguage = appLanguage
        self.personalization = personalization
        self.enableDiagnosticTelemetry = enableDiagnosticTelemetry
        self.enableAccountLinkedDiagnostics = enableAccountLinkedDiagnostics
        self.historyRetentionLimit = max(0, min(5000, historyRetentionLimit))
    }

    public mutating func selectASRProvider(_ provider: ASRProviderOption) {
        asrProvider = provider
        enableVolcSeedASR = (provider == .volcSeedASR)
    }

    public mutating func selectProvider(_ provider: LLMProviderOption) {
        // Persist current provider's edits before switching
        providerModels[selectedProvider.rawValue] = modelName
        if selectedProvider == .custom && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            customBaseURL = baseURL
        }
        selectedProvider = provider
        baseURL = (provider == .custom) ? customBaseURL : provider.defaultBaseURL
        let savedModel = providerModels[provider.rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        modelName = savedModel.isEmpty ? provider.defaultModelName : savedModel
    }

    public mutating func syncActiveEndpointEdits() {
        providerModels[selectedProvider.rawValue] = modelName
        if selectedProvider == .custom && !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            customBaseURL = baseURL
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedURL = (try? c.decode(String.self, forKey: .baseURL)) ?? "https://api.deepseek.com/v1"
        let decodedModel = (try? c.decode(String.self, forKey: .modelName)) ?? "deepseek-flash"
        let upgradedModel = (decodedModel == "deepseek-chat" || decodedModel.isEmpty) ? "deepseek-flash" : decodedModel
        let inferredProvider = LLMProviderOption.infer(from: decodedURL)
        let resolvedProvider = (try? c.decode(LLMProviderOption.self, forKey: .selectedProvider)) ?? inferredProvider

        self.selectedProvider = resolvedProvider
        self.baseURL = decodedURL
        self.modelName = upgradedModel
        let decodedCustomURL = (try? c.decode(String.self, forKey: .customBaseURL)) ?? ""
        if !decodedCustomURL.isEmpty {
            self.customBaseURL = decodedCustomURL
        } else {
            self.customBaseURL = (resolvedProvider == .custom) ? decodedURL : LLMProviderOption.custom.defaultBaseURL
        }
        var modelsMap = (try? c.decode([String: String].self, forKey: .providerModels)) ?? [:]
        if let savedEp = UserDefaults.standard.string(forKey: "tz_ark_ep_id"),
           !savedEp.isEmpty,
           modelsMap[LLMProviderOption.volcengine.rawValue] == nil {
            modelsMap[LLMProviderOption.volcengine.rawValue] = savedEp
        }
        modelsMap[resolvedProvider.rawValue] = upgradedModel
        self.providerModels = modelsMap

        self.formattingStyle = (try? c.decode(FormattingStyle.self, forKey: .formattingStyle)) ?? .structured
        let legacyVolcFlag = (try? c.decode(Bool.self, forKey: .enableVolcSeedASR)) ?? true
        let resolvedASR = (try? c.decode(ASRProviderOption.self, forKey: .asrProvider))
            ?? (legacyVolcFlag ? .volcSeedASR : .localSenseVoice)
        self.asrProvider = resolvedASR
        let decodedOpenAIASRURL = (try? c.decode(String.self, forKey: .openAIASRBaseURL)) ?? "https://api.openai.com/v1"
        self.openAIASRBaseURL = decodedOpenAIASRURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "https://api.openai.com/v1" : decodedOpenAIASRURL
        let decodedOpenAIASRModel = (try? c.decode(String.self, forKey: .openAIASRModel)) ?? OpenAITranscriptionClient.defaultFileModel
        self.openAIASRModel = OpenAITranscriptionClient.migrateDeprecatedOpenAIModel(
            decodedOpenAIASRModel,
            baseURL: self.openAIASRBaseURL
        )
        self.enableVolcSeedASR = (resolvedASR == .volcSeedASR)
        self.enableLiveInlineTyping = (try? c.decode(Bool.self, forKey: .enableLiveInlineTyping)) ?? true
        self.enableFastBypassForShortPhrases = (try? c.decode(Bool.self, forKey: .enableFastBypassForShortPhrases)) ?? true
        self.stripTrailingPeriodInChatApps = (try? c.decode(Bool.self, forKey: .stripTrailingPeriodInChatApps)) ?? true
        self.enablePanguSpacing = (try? c.decode(Bool.self, forKey: .enablePanguSpacing)) ?? true
        self.enableWhisperAGC = (try? c.decode(Bool.self, forKey: .enableWhisperAGC)) ?? true
        self.enableInstantMicWarmStandby = (try? c.decode(Bool.self, forKey: .enableInstantMicWarmStandby)) ?? false
        self.enableAutoLearn = (try? c.decode(Bool.self, forKey: .enableAutoLearn)) ?? true
        self.enableAutoMuteDuringDictation = (try? c.decode(Bool.self, forKey: .enableAutoMuteDuringDictation)) ?? true
        self.showInDock = (try? c.decode(Bool.self, forKey: .showInDock)) ?? false
        let explicitlySetLocale = (try? c.decode(Bool.self, forKey: .speechLocaleExplicitlySet)) ?? false
        let decodedLocale = ((try? c.decode(String.self, forKey: .speechLocale)) ?? "auto")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.speechLocaleExplicitlySet = explicitlySetLocale
        // Auto-migrate legacy v0.5.4 configs where `speechLocale` was hardcoded to `"zh-CN"` without UI control
        // so English/bilingual users no longer trigger forced `language=zh` translation in ASR models.
        if !explicitlySetLocale && (decodedLocale.isEmpty || decodedLocale == "zh-CN") {
            self.speechLocale = "auto"
        } else {
            self.speechLocale = decodedLocale.isEmpty ? "auto" : decodedLocale
        }
        self.useOfficialCloudTrial = (try? c.decode(Bool.self, forKey: .useOfficialCloudTrial)) ?? false
        self.appearance = (try? c.decode(AppAppearanceOption.self, forKey: .appearance)) ?? .system
        self.floatingPillStyle = (try? c.decode(FloatingPillStyleOption.self, forKey: .floatingPillStyle)) ?? .obsidian
        self.customStylePrompt = (try? c.decode(String.self, forKey: .customStylePrompt)) ?? ""
        let decodedMicUID = ((try? c.decode(String.self, forKey: .preferredMicDeviceUID)) ?? "auto")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.preferredMicDeviceUID = decodedMicUID.isEmpty ? "auto" : decodedMicUID
        self.preferredMicDeviceName = (try? c.decode(String.self, forKey: .preferredMicDeviceName)) ?? ""
        self.enableTranslationHotkey = (try? c.decode(Bool.self, forKey: .enableTranslationHotkey)) ?? true
        let decodedTransSrc = ((try? c.decode(String.self, forKey: .translationSourceLanguage)) ?? "auto")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.translationSourceLanguage = decodedTransSrc.isEmpty ? "auto" : decodedTransSrc
        self.translationTargetLanguage = (try? c.decode(TranslationLanguage.self, forKey: .translationTargetLanguage)) ?? .en
        self.appLanguage = (try? c.decode(AppLanguageOption.self, forKey: .appLanguage)) ?? .system
        self.personalization = (try? c.decode(PersonalizationConfig.self, forKey: .personalization)) ?? .default
        self.enableDiagnosticTelemetry = (try? c.decode(Bool.self, forKey: .enableDiagnosticTelemetry)) ?? true
        self.enableAccountLinkedDiagnostics = (try? c.decode(Bool.self, forKey: .enableAccountLinkedDiagnostics)) ?? false
        let decodedRetention = (try? c.decode(Int.self, forKey: .historyRetentionLimit)) ?? 1000
        self.historyRetentionLimit = max(0, min(5000, decodedRetention))
    }
}
