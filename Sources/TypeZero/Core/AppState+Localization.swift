import Foundation

// MARK: - AppState + Interface Language & Regional Model Ordering

extension AppState {
    public var resolvedAppLanguage: ResolvedAppLanguage {
        llmConfig.appLanguage.resolved()
    }

    public var orderedASRProviders: [ASRProviderOption] {
        ASRProviderOption.ordered(for: resolvedAppLanguage)
    }

    public var orderedLLMProviders: [LLMProviderOption] {
        LLMProviderOption.ordered(for: resolvedAppLanguage)
    }

    public func setAppLanguage(_ option: AppLanguageOption) {
        guard llmConfig.appLanguage != option else { return }
        llmConfig.appLanguage = option
        L10n.setLanguage(option.resolved())
        objectWillChange.send()
    }

    public func syncLocalizationFromConfig() {
        L10n.setLanguage(llmConfig.appLanguage.resolved())
    }
}
