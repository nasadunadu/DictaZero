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
            regionalModelOrderSection(activeLang: activeLang)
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

    // MARK: - Section 2: Regional Model Order Preview

    private func regionalModelOrderSection(activeLang: ResolvedAppLanguage) -> some View {
        let orderedASR = appState.orderedASRProviders
        let orderedLLM = appState.orderedLLMProviders

        return TZGroupedSection(title: L10n.t("language.section.regionalOrder")) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    appState.selectedTab = .engines
                }
            } label: {
                HStack(spacing: 4) {
                    Text(L10n.t("language.action.openEngines"))
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(TZTheme.accent)
            }
            .buttonStyle(.plain)
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.t("language.regionalOrder.desc"))
                    .font(.system(size: 12))
                    .foregroundStyle(TZTheme.inkSecondary)

                // ASR order chips
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.t("language.regionalOrder.asrLabel"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)

                    HStack(spacing: 8) {
                        ForEach(Array(orderedASR.enumerated()), id: \.element.id) { index, provider in
                            orderChip(rank: index + 1, title: provider.shortName, highlighted: index == 0)
                        }
                    }
                }

                TZHairline()

                // LLM order chips (wrapped into 2 neat rows)
                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.t("language.regionalOrder.llmLabel"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 118, maximum: 180), spacing: 8)],
                        alignment: .leading,
                        spacing: 8
                    ) {
                        ForEach(Array(orderedLLM.enumerated()), id: \.element.id) { index, provider in
                            orderChip(rank: index + 1, title: provider.shortName, highlighted: index < 3)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    private func orderChip(rank: Int, title: String, highlighted: Bool) -> some View {
        HStack(spacing: 6) {
            Text("\(rank)")
                .font(TZFont.mono(10, weight: .bold))
                .foregroundStyle(highlighted ? .white : TZTheme.inkMuted)
                .frame(width: 17, height: 17)
                .background(Circle().fill(highlighted ? TZTheme.accent : TZTheme.recessedWell))

            Text(title)
                .font(.system(size: 11.5, weight: highlighted ? .semibold : .medium))
                .foregroundStyle(highlighted ? TZTheme.inkPrimary : TZTheme.inkSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(highlighted ? TZTheme.accentSoft.opacity(0.55) : TZTheme.recessedWell.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(highlighted ? TZTheme.accent.opacity(0.32) : TZTheme.cardBorder, lineWidth: 0.85)
        )
    }

    // MARK: - Section 3: Dictation Speech Recognition Locale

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
