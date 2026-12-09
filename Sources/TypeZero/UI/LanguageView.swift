import SwiftUI

// MARK: - Dedicated Language & Regional Engine Priority Tab

struct LanguageView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var scheme

    private let languageColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    private let speechLocaleOptions: [(code: String, labelKey: String, badge: String)] = [
        ("auto", "language.speech.auto", "AUTO"),
        ("zh-CN", "language.speech.zhCN", "ZH"),
        ("en-US", "language.speech.enUS", "EN"),
        ("ja-JP", "language.speech.jaJP", "JA"),
        ("yue", "language.speech.yue", "YUE"),
        ("ko-KR", "language.speech.koKR", "KO")
    ]

    var body: some View {
        let activeLang = appState.resolvedAppLanguage

        VStack(alignment: .leading, spacing: 18) {
            headerSection(activeLang: activeLang)
            interfaceLanguageSection
            speechRecognitionLocaleSection
        }
    }

    // MARK: - Header

    private func headerSection(activeLang: ResolvedAppLanguage) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.t("language.page.title"))
                    .font(TZFont.title(24))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(L10n.t("language.page.subtitle"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(TZTheme.inkSecondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "character.bubble.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(TZTheme.accent)
                Text(activeLang.nativeName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(TZTheme.accent)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5.5)
            .background(TZTheme.accentSoft)
            .clipShape(Capsule())
        }
    }

    // MARK: - Section 1: Interface Language Picker

    private var interfaceLanguageSection: some View {
        TZGroupedSection(title: L10n.t("language.section.interface")) {
            Text(L10n.t("language.section.instantHint"))
                .font(.system(size: 11))
                .foregroundStyle(TZTheme.inkMuted)
        } content: {
            LazyVGrid(columns: languageColumns, spacing: 10) {
                ForEach(AppLanguageOption.allCases) { option in
                    languageOptionCard(option)
                }
            }
            .padding(14)
        }
    }

    private func languageOptionCard(_ option: AppLanguageOption) -> some View {
        let isSelected = (appState.llmConfig.appLanguage == option)
        let badgeText: String = {
            switch option {
            case .system: return "AUTO"
            case .zhHans: return "中文"
            case .en: return "EN"
            case .ja: return "日本語"
            }
        }()

        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                appState.setAppLanguage(option)
            }
        } label: {
            HStack(alignment: .top, spacing: 11) {
                Text(badgeText)
                    .font(TZFont.mono(10.5, weight: .bold))
                    .foregroundStyle(isSelected ? .white : TZTheme.accent)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? TZTheme.accent : TZTheme.accentSoft)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(option.nativeTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(TZTheme.accent)
                        }
                    }

                    Text(option.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkMuted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isSelected ? TZTheme.accentSoft.opacity(scheme == .dark ? 0.55 : 0.65) : TZTheme.recessedWell.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? TZTheme.accent.opacity(0.65) : TZTheme.cardBorder,
                        lineWidth: isSelected ? 1.35 : 0.9
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Section 2: Dictation Speech Recognition Locale

    private var speechRecognitionLocaleSection: some View {
        TZGroupedSection(title: L10n.t("language.section.speechLocale")) {
            Text(L10n.t("language.speech.hint"))
                .font(.system(size: 11))
                .foregroundStyle(TZTheme.inkMuted)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.t("language.speech.desc"))
                    .font(.system(size: 12))
                    .foregroundStyle(TZTheme.inkSecondary)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 135, maximum: 220), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(speechLocaleOptions, id: \.code) { item in
                        let selected = (appState.llmConfig.speechLocale == item.code)
                        Button {
                            var updated = appState.llmConfig
                            updated.speechLocale = item.code
                            updated.speechLocaleExplicitlySet = true
                            appState.llmConfig = updated
                        } label: {
                            HStack(spacing: 7) {
                                Text(item.badge)
                                    .font(TZFont.mono(9.5, weight: .bold))
                                    .foregroundStyle(selected ? .white : TZTheme.inkMuted)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(selected ? TZTheme.accent : TZTheme.recessedWell)
                                    )
                                Text(L10n.t(item.labelKey))
                                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? TZTheme.inkPrimary : TZTheme.inkSecondary)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(TZTheme.accent)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(selected ? TZTheme.accentSoft.opacity(0.6) : TZTheme.recessedWell.opacity(0.55))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(selected ? TZTheme.accent.opacity(0.5) : TZTheme.cardBorder, lineWidth: 0.9)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
    }
}
