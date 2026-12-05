import Foundation

// MARK: - App Interface Language & Regional Engine Ordering

public enum ResolvedAppLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case zhHans = "zh-Hans"
    case en = "en"
    case ja = "ja"

    public var id: String { rawValue }

    /// Native display name always shown in the language's own script.
    public var nativeName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        }
    }

    /// Compact 1-2 character badge for sidebar / pill chips.
    public var shortBadge: String {
        switch self {
        case .zhHans: return "中"
        case .en: return "EN"
        case .ja: return "あ"
        }
    }

    /// BCP-47 locale identifier used for formatting dates/numbers.
    public var localeIdentifier: String {
        switch self {
        case .zhHans: return "zh_CN"
        case .en: return "en_US"
        case .ja: return "ja_JP"
        }
    }

    public var locale: Locale {
        Locale(identifier: localeIdentifier)
    }

    /// True for English / Japanese international regions where global ASR/LLM providers are prioritized.
    public var isInternationalRegion: Bool {
        self != .zhHans
    }

    public static func fromSystemPreferredLanguages(_ preferred: [String] = Locale.preferredLanguages) -> ResolvedAppLanguage {
        for raw in preferred {
            let lower = raw.lowercased()
            if lower.hasPrefix("zh") {
                return .zhHans
            }
            if lower.hasPrefix("ja") {
                return .ja
            }
            if lower.hasPrefix("en") {
                return .en
            }
        }
        return .en
    }
}

public enum AppLanguageOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case zhHans = "zh-Hans"
    case en = "en"
    case ja = "ja"

    public var id: String { rawValue }

    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> ResolvedAppLanguage {
        switch self {
        case .system:
            return ResolvedAppLanguage.fromSystemPreferredLanguages(preferredLanguages)
        case .zhHans:
            return .zhHans
        case .en:
            return .en
        case .ja:
            return .ja
        }
    }

    public var nativeTitle: String {
        switch self {
        case .system: return L10n.t("language.option.system")
        case .zhHans: return "简体中文"
        case .en: return "English"
        case .ja: return "日本語"
        }
    }

    public var subtitle: String {
        switch self {
        case .system:
            let resolvedLang = resolved()
            return L10n.f("language.option.system.subtitle", resolvedLang.nativeName)
        case .zhHans:
            return L10n.t("language.option.zhHans.subtitle")
        case .en:
            return L10n.t("language.option.en.subtitle")
        case .ja:
            return L10n.t("language.option.ja.subtitle")
        }
    }
}

// MARK: - Regional ASR / LLM Provider Ordering

public extension ASRProviderOption {
    /// Returns ASR providers ordered for the active interface language region.
    /// - `zhHans`: Doubao Seed-ASR 2.0 first, followed by OpenAI / Groq and local SenseVoice.
    /// - `en` / `ja`: OpenAI / Groq and local SenseVoice first, with Doubao Seed-ASR 2.0 last.
    static func ordered(for language: ResolvedAppLanguage) -> [ASRProviderOption] {
        switch language {
        case .zhHans:
            return [.volcSeedASR, .openAIWhisper, .localSenseVoice]
        case .en, .ja:
            return [.openAIWhisper, .localSenseVoice, .volcSeedASR]
        }
    }

    static func recommended(for language: ResolvedAppLanguage) -> ASRProviderOption {
        ordered(for: language).first ?? .openAIWhisper
    }
}

public extension LLMProviderOption {
    /// Returns LLM providers ordered for the active interface language region.
    /// - `zhHans`: DeepSeek -> Volcengine -> DashScope -> OpenAI -> Gemini -> Claude -> Custom.
    /// - `en`: OpenAI -> Anthropic Claude -> Google Gemini -> DeepSeek -> Custom -> DashScope -> Volcengine.
    /// - `ja`: OpenAI -> Google Gemini -> Anthropic Claude -> DeepSeek -> Custom -> DashScope -> Volcengine.
    static func ordered(for language: ResolvedAppLanguage) -> [LLMProviderOption] {
        switch language {
        case .zhHans:
            return [.deepseek, .volcengine, .dashscope, .openai, .gemini, .anthropic, .custom]
        case .en:
            return [.openai, .anthropic, .gemini, .deepseek, .custom, .dashscope, .volcengine]
        case .ja:
            return [.openai, .gemini, .anthropic, .deepseek, .custom, .dashscope, .volcengine]
        }
    }

    static func recommended(for language: ResolvedAppLanguage) -> LLMProviderOption {
        ordered(for: language).first ?? .openai
    }
}

// MARK: - Thread-Safe Runtime L10n Engine (Instant In-App Language Switching)

public enum L10n {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var language: ResolvedAppLanguage = ResolvedAppLanguage.fromSystemPreferredLanguages()
        var tables: [ResolvedAppLanguage: [String: String]] = [:]
    }

    private static let storage = Storage()

    public static var currentLanguage: ResolvedAppLanguage {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.language
    }

    public static func setLanguage(_ language: ResolvedAppLanguage) {
        storage.lock.lock()
        storage.language = language
        storage.lock.unlock()
    }

    /// Looks up a localized string for the active language (falls back to English -> zh-Hans -> key).
    public static func t(_ key: String) -> String {
        let lang = currentLanguage
        return lookup(key, in: lang)
            ?? (lang != .en ? lookup(key, in: .en) : nil)
            ?? (lang != .zhHans ? lookup(key, in: .zhHans) : nil)
            ?? key
    }

    /// Looks up a localized string for an explicit language (useful for previews and unit tests).
    public static func t(_ key: String, language: ResolvedAppLanguage) -> String {
        return lookup(key, in: language)
            ?? (language != .en ? lookup(key, in: .en) : nil)
            ?? (language != .zhHans ? lookup(key, in: .zhHans) : nil)
            ?? key
    }

    /// Formats a localized template string using `String(format:locale:arguments:)`.
    public static func f(_ key: String, _ args: CVarArg...) -> String {
        let format = t(key)
        return String(format: format, locale: currentLanguage.locale, arguments: args)
    }

    /// Inline trilingual helper for dynamic or view-local phrases.
    public static func tr(_ zh: String, en: String, ja: String) -> String {
        switch currentLanguage {
        case .zhHans: return zh
        case .en: return en
        case .ja: return ja
        }
    }

    private static func lookup(_ key: String, in language: ResolvedAppLanguage) -> String? {
        storage.lock.lock()
        if let cached = storage.tables[language] {
            storage.lock.unlock()
            return cached[key]
        }
        storage.lock.unlock()

        let loaded = loadTable(for: language)
        storage.lock.lock()
        storage.tables[language] = loaded
        storage.lock.unlock()
        return loaded[key]
    }

    private static func loadTable(for language: ResolvedAppLanguage) -> [String: String] {
        let lprojDir = "\(language.rawValue).lproj"

        // 1. Packaged .app bundle: check Bundle.main first so production .app never depends on SwiftPM Bundle.module!
        if let mainRes = Bundle.main.resourceURL {
            let mainCandidates = [
                mainRes
                    .appendingPathComponent("Localization", isDirectory: true)
                    .appendingPathComponent(lprojDir, isDirectory: true)
                    .appendingPathComponent("Localizable.strings"),
                mainRes
                    .appendingPathComponent(lprojDir, isDirectory: true)
                    .appendingPathComponent("Localizable.strings")
            ]
            for url in mainCandidates {
                if FileManager.default.fileExists(atPath: url.path),
                   let dict = NSDictionary(contentsOf: url) as? [String: String] {
                    return dict
                }
            }
        }

        // 2. SwiftPM fallback (used in `swift test` and `swift run`)
        if let moduleRes = Bundle.module.resourceURL {
            let moduleCandidates = [
                moduleRes
                    .appendingPathComponent("Localization", isDirectory: true)
                    .appendingPathComponent(lprojDir, isDirectory: true)
                    .appendingPathComponent("Localizable.strings"),
                moduleRes
                    .appendingPathComponent(lprojDir, isDirectory: true)
                    .appendingPathComponent("Localizable.strings")
            ]
            for url in moduleCandidates {
                if FileManager.default.fileExists(atPath: url.path),
                   let dict = NSDictionary(contentsOf: url) as? [String: String] {
                    return dict
                }
            }
        }
        return [:]
    }
}
