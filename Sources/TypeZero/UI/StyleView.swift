import SwiftUI
import AppKit

// MARK: - Minimalist Organizing Depth & Optional Confirmable Personal Style Workbench

struct StyleView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var isEditingCustomStyle: Bool
    @State private var draftStylePrompt: String
    @State private var selectedStyleScope: SceneDomain? = nil
    @State private var pendingScopeDrafts: [String: String] = [:]
    @State private var showBuiltInRules: Bool = false
    @State private var copiedPreview: Bool = false
    @State private var isTestBoxFocused: Bool = false

    init(
        appState: AppState,
        initialExpandedCustomStyle: Bool? = nil
    ) {
        self.appState = appState
        let defaultExpanded = Self.shouldDefaultExpandCustomStyle(appState.llmConfig.customStylePrompt)
        self._isEditingCustomStyle = State(initialValue: initialExpandedCustomStyle ?? defaultExpanded)
        self._draftStylePrompt = State(initialValue: appState.llmConfig.customStylePrompt)
    }

    nonisolated static func shouldDefaultExpandCustomStyle(_ savedPrompt: String) -> Bool {
        !savedPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    nonisolated static func hasPendingCustomStyleChanges(draft: String, saved: String) -> Bool {
        let savedTrimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        let draftTrimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if savedTrimmed.isEmpty && draftTrimmed.isEmpty {
            return false
        }
        return draft != saved
    }

    private struct StyleQuickPreset: Identifiable {
        let id: String
        let title: String
        let prompt: String
    }

    private var quickPresets: [StyleQuickPreset] {
        [
            .init(id: "concise", title: L10n.t("style.preset.concise.title"), prompt: L10n.t("style.preset.concise.prompt")),
            .init(id: "wechat", title: L10n.t("style.preset.casual.title"), prompt: L10n.t("style.preset.casual.prompt")),
            .init(id: "formal", title: L10n.t("style.preset.formal.title"), prompt: L10n.t("style.preset.formal.prompt")),
            .init(id: "tech", title: L10n.t("style.preset.tech.title"), prompt: L10n.t("style.preset.tech.prompt"))
        ]
    }

    private var selectedScopeKey: String {
        selectedStyleScope?.rawValue ?? "__global__"
    }

    private var savedPromptForSelectedScope: String {
        if let dom = selectedStyleScope {
            return appState.llmConfig.personalization.styleOverride(for: dom)
        }
        return appState.llmConfig.customStylePrompt
    }

    private var hasSavedPromptForSelectedScope: Bool {
        !savedPromptForSelectedScope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var activeStyleText: String {
        appState.llmConfig.normalizedCustomStylePrompt
    }

    private var hasCustomStyle: Bool {
        !activeStyleText.isEmpty || (appState.llmConfig.personalization.isEnabled && appState.llmConfig.personalization.activeStyleOverrideCount > 0)
    }

    private var hasUnsavedDraftChanges: Bool {
        Self.hasPendingCustomStyleChanges(
            draft: draftStylePrompt,
            saved: savedPromptForSelectedScope
        )
    }

    private var testPipelineText: String {
        switch appState.llmConfig.formattingStyle {
        case .verbatimLocal:
            return L10n.t("style.tier.none")
        case .lightPolish:
            return hasCustomStyle ? L10n.t("style.pipeline.lightCustom") : L10n.t("style.tier.light")
        case .structured:
            return hasCustomStyle ? L10n.t("style.pipeline.deepCustom") : L10n.t("style.tier.deep")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            tierSection
            customStyleSection
            effectTestSection
        }
        .sheet(isPresented: $showBuiltInRules) {
            builtInRulesSheet
                .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
        }
        .onChange(of: appState.llmConfig.customStylePrompt) { _, newValue in
            if !isEditingCustomStyle {
                draftStylePrompt = newValue
            }
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(L10n.t("sidebar.style"))
                .font(TZFont.title(24))
                .foregroundStyle(TZTheme.inkPrimary)

            Spacer()

            Button {
                showBuiltInRules = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11.5, weight: .medium))
                    Text(L10n.t("style.builtInRules"))
                        .font(.system(size: 12, weight: .medium))
                }
            }
            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
        }
    }

    // MARK: - Block 1: 整理深度（只展示选项名称，无繁琐说明）

    private var tierSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                tierCard(tier: .verbatimLocal, title: L10n.t("style.tier.none"))
                tierCard(tier: .lightPolish, title: L10n.t("style.tier.light"))
                tierCard(tier: .structured, title: L10n.t("style.tier.deep"))
            }

            if appState.llmConfig.formattingStyle == .verbatimLocal && hasCustomStyle {
                Text(L10n.t("style.verbatimWarning"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.amber)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func tierCard(tier: FormattingStyle, title: String) -> some View {
        let selected = (appState.llmConfig.formattingStyle == tier)
        let isDark = (scheme == .dark)

        return Button {
            appState.llmConfig.formattingStyle = tier
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(selected ? TZTheme.inkPrimary : TZTheme.inkPrimary.opacity(0.86))

                Spacer()

                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)
                } else {
                    Circle()
                        .strokeBorder(TZTheme.cardBorder, lineWidth: 1.2)
                        .frame(width: 14.5, height: 14.5)
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 13, style: .continuous).fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.13, green: 0.14, blue: 0.20).opacity(0.84), Color(red: 0.09, green: 0.10, blue: 0.14).opacity(0.88)]
                                : [Color.white.opacity(0.88), Color(red: 0.975, green: 0.978, blue: 1.000).opacity(0.78)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    if selected {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(TZTheme.accent.opacity(isDark ? 0.14 : 0.055))
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        selected ? TZTheme.accent.opacity(0.75) : TZTheme.cardBorder,
                        lineWidth: selected ? 1.4 : 0.9
                    )
            )
            .shadow(
                color: selected
                    ? TZTheme.accent.opacity(isDark ? 0.22 : 0.10)
                    : Color.black.opacity(isDark ? 0.24 : 0.03),
                radius: selected ? 10 : 4,
                x: 0,
                y: selected ? 4 : 2
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Block 2: 增加我的整理风格（默认收起 + 显式取消/确认）

    @ViewBuilder
    private var customStyleSection: some View {
        if isEditingCustomStyle {
            expandedCustomStyleSection
        } else {
            collapsedCustomStyleCard
        }
    }

    private var collapsedCustomStyleCard: some View {
        let isDark = (scheme == .dark)

        return Button {
            selectedStyleScope = nil
            draftStylePrompt = appState.llmConfig.customStylePrompt
            withAnimation(.easeOut(duration: 0.16)) {
                isEditingCustomStyle = true
            }
        } label: {
            HStack(spacing: 10) {
                if hasCustomStyle {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)

                    Text(L10n.t("style.custom.title"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)

                    let activeBadgeText: String = {
                        if !activeStyleText.isEmpty {
                            return L10n.f("style.custom.activeChars", activeStyleText.count)
                        }
                        let sceneCount = appState.llmConfig.personalization.activeStyleOverrideCount
                        return L10n.f("style.custom.sceneCountBadge", sceneCount)
                    }()
                    Text(activeBadgeText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(TZTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(TZTheme.accentSoft)
                        .clipShape(Capsule())

                    Spacer()

                    Text(L10n.t("common.edit"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(TZTheme.inkMuted)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)

                    Text(L10n.t("style.custom.title"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)

                    Spacer()

                    Text(L10n.t("dict.add.submit"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(TZTheme.accent)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(TZTheme.inkMuted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color(red: 0.13, green: 0.14, blue: 0.20).opacity(0.84), Color(red: 0.09, green: 0.10, blue: 0.14).opacity(0.88)]
                                : [Color.white.opacity(0.86), Color(red: 0.975, green: 0.978, blue: 1.000).opacity(0.76)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(TZTheme.cardBorder, lineWidth: 0.9)
            )
            .shadow(
                color: Color(red: 0.28, green: 0.26, blue: 0.56).opacity(isDark ? 0.22 : 0.075),
                radius: 12,
                x: 0,
                y: 4
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var expandedCustomStyleSection: some View {
        let charCount = draftStylePrompt.count
        let displayCharCount = draftStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines).count
        let softWarnChars = LLMConfig.customStyleSoftWarningLength
        let isLongStyle = charCount >= softWarnChars

        return TZGroupedSection(title: L10n.t("style.custom.title")) {
            if displayCharCount > 0 {
                HStack(spacing: 8) {
                    Text(L10n.f("style.charCount", displayCharCount))
                        .font(.system(size: 11.5))
                        .foregroundStyle(isLongStyle ? TZTheme.amber : TZTheme.inkMuted)

                    Button(L10n.t("common.clear")) {
                        draftStylePrompt = ""
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .buttonStyle(.plain)
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                // Scene scope selector: Global Default vs Per-Scene Overrides
                HStack(spacing: 6) {
                    styleScopePill(title: L10n.t("style.scope.global"), scope: nil, hasOverride: !appState.llmConfig.normalizedCustomStylePrompt.isEmpty)
                    ForEach(SceneDomain.styleOverridableDomains) { domain in
                        styleScopePill(
                            title: domain.shortLabel,
                            scope: domain,
                            hasOverride: !appState.llmConfig.personalization.styleOverride(for: domain).isEmpty
                        )
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 6) {
                    if let scopeDomain = selectedStyleScope {
                        Button {
                            draftStylePrompt = scopeDomain.recommendedStylePresetPrompt
                        } label: {
                            Text(L10n.t("personalization.sceneStyle.useRecommended"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(TZTheme.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4.5)
                                .background(TZTheme.accentSoft)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    } else {
                        ForEach(quickPresets) { preset in
                            let isMatched = draftStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines) == preset.prompt
                            Button {
                                draftStylePrompt = preset.prompt
                            } label: {
                                Text(preset.title)
                                    .font(.system(size: 11.5, weight: isMatched ? .semibold : .medium))
                                    .foregroundStyle(isMatched ? TZTheme.accent : TZTheme.inkSecondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4.5)
                                    .background(isMatched ? TZTheme.accentSoft : TZTheme.recessedWell)
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(isMatched ? TZTheme.accent.opacity(0.42) : TZTheme.hairline, lineWidth: 0.85)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer(minLength: 0)
                }

                if let scopeDomain = selectedStyleScope, !appState.llmConfig.personalization.isEnabled {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.amber)
                        Text(L10n.f("style.custom.personalizationOffBanner", scopeDomain.shortLabel))
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkSecondary)
                        Spacer()
                        Button(L10n.t("style.custom.enableNow")) {
                            var updated = appState.llmConfig
                            updated.personalization.isEnabled = true
                            appState.llmConfig = updated
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(TZTheme.amberSoft.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                TZMultilineTextEditor(
                    text: $draftStylePrompt,
                    placeholder: L10n.t("style.custom.placeholder"),
                    fontSize: 13,
                    lineSpacing: 4,
                    maxLength: LLMConfig.maxCustomStylePromptLength,
                    textInset: NSSize(width: 6, height: 9),
                    role: .standard
                )
                .frame(height: 142)
                .background(TZTheme.recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isLongStyle ? TZTheme.amber.opacity(0.45) : TZTheme.hairline, lineWidth: 1)
                )

                if isLongStyle {
                    Text(L10n.f("style.custom.longWarning", charCount, softWarnChars))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.amber)
                }

                let canCancel = hasUnsavedDraftChanges || !hasCustomStyle
                HStack(spacing: 8) {
                    if hasUnsavedDraftChanges {
                        Text(L10n.t("style.custom.unsaved"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.amber)
                    } else if hasSavedPromptForSelectedScope {
                        Text(L10n.t("engines.apply.active"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkMuted)
                    }

                    Spacer()

                    Button(L10n.t("common.cancel")) {
                        pendingScopeDrafts.removeValue(forKey: selectedScopeKey)
                        draftStylePrompt = savedPromptForSelectedScope
                        if !hasCustomStyle {
                            withAnimation(.easeOut(duration: 0.16)) {
                                isEditingCustomStyle = false
                            }
                        }
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                    .disabled(!canCancel)

                    Button(L10n.t("common.confirm")) {
                        let normalizedEmpty = draftStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let valueToSave = normalizedEmpty ? "" : draftStylePrompt
                        draftStylePrompt = valueToSave
                        pendingScopeDrafts.removeValue(forKey: selectedScopeKey)
                        if let dom = selectedStyleScope {
                            var updated = appState.llmConfig
                            updated.personalization.setStyleOverride(valueToSave, for: dom)
                            appState.llmConfig = updated
                            appState.statusBanner = normalizedEmpty
                                ? L10n.f("personalization.sceneStyle.clearedBanner", dom.shortLabel)
                                : L10n.f("personalization.sceneStyle.savedBanner", dom.shortLabel)
                        } else {
                            appState.llmConfig.customStylePrompt = valueToSave
                            if normalizedEmpty && appState.llmConfig.personalization.activeStyleOverrideCount == 0 {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isEditingCustomStyle = false
                                }
                                appState.statusBanner = L10n.t("style.custom.disabledBanner")
                            } else {
                                appState.statusBanner = L10n.t("style.custom.savedBanner")
                            }
                        }
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    .disabled(!hasUnsavedDraftChanges)
                }
            }
            .padding(13)
        }
    }

    private func stashCurrentDraftBeforeScopeSwitch() {
        if hasUnsavedDraftChanges {
            pendingScopeDrafts[selectedScopeKey] = draftStylePrompt
        } else {
            pendingScopeDrafts.removeValue(forKey: selectedScopeKey)
        }
    }

    private func styleScopePill(title: String, scope: SceneDomain?, hasOverride: Bool) -> some View {
        let active = (selectedStyleScope == scope)
        return Button {
            guard selectedStyleScope != scope else { return }
            stashCurrentDraftBeforeScopeSwitch()
            selectedStyleScope = scope
            let nextKey = scope?.rawValue ?? "__global__"
            draftStylePrompt = pendingScopeDrafts[nextKey] ?? savedPromptForSelectedScope
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                if hasOverride {
                    Circle()
                        .fill(active ? Color.white : TZTheme.accent)
                        .frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(active ? Color.white : TZTheme.inkSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(active ? TZTheme.accent : TZTheme.recessedWell)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Block 3: 效果测试 (Empty Live Dictation Box at Bottom)

    private var effectTestSection: some View {
        let isDictationActive: Bool = {
            switch appState.phase {
            case .listening, .polishing:
                return true
            default:
                return false
            }
        }()

        return TZGroupedSection(title: L10n.t("style.test.title")) {
            HStack(spacing: 10) {
                Text(testPipelineText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkMuted)

                if !appState.stylePreviewInput.isEmpty {
                    Button {
                        copyText(appState.stylePreviewInput, flag: $copiedPreview)
                    } label: {
                        Text(copiedPreview ? L10n.t("common.copied") : L10n.t("common.copy"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(copiedPreview ? TZTheme.emerald : TZTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)

                    Button(L10n.t("common.clear")) {
                        appState.stylePreviewInput = ""
                        copiedPreview = false
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkMuted)
                    .buttonStyle(.plain)
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if isEditingCustomStyle && hasUnsavedDraftChanges {
                    Text(L10n.t("style.test.unsavedHint"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.amber)
                }

                TZMultilineTextEditor(
                    text: $appState.stylePreviewInput,
                    placeholder: L10n.f("style.test.placeholder", appState.activeTriggerCompactLabel),
                    fontSize: 13,
                    lineSpacing: 4,
                    textInset: NSSize(width: 7, height: 9),
                    role: .standard,
                    onFocusChange: { isTestBoxFocused = $0 }
                )
                .frame(height: 128)
                .background(TZTheme.recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            isTestBoxFocused
                                ? TZTheme.accent.opacity(isDictationActive ? 0.75 : 0.42)
                                : TZTheme.hairline,
                            lineWidth: isTestBoxFocused ? (isDictationActive ? 1.4 : 1.1) : 1
                        )
                )
            }
            .padding(13)
        }
    }

    // MARK: - Built-In Rules Sheet

    private var builtInRulesSheet: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(L10n.t("style.builtInRules"))
                    .font(TZFont.title(18))
                    .foregroundStyle(TZTheme.inkPrimary)

                Spacer()

                Button(L10n.t("common.done")) {
                    showBuiltInRules = false
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("style.rules.guardrails"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkSecondary)

                VStack(alignment: .leading, spacing: 8) {
                    builtInSheetRow(L10n.t("style.rules.g1.title"), detail: L10n.t("style.rules.g1.detail"))
                    TZHairline()
                    builtInSheetRow(L10n.t("style.rules.g2.title"), detail: L10n.t("style.rules.g2.detail"))
                    TZHairline()
                    builtInSheetRow(L10n.t("style.rules.g3.title"), detail: L10n.t("style.rules.g3.detail"))
                    TZHairline()
                    builtInSheetRow(L10n.t("style.rules.g4.title"), detail: L10n.t("style.rules.g4.detail"))
                }
                .padding(14)
                .tzElevatedCard(cornerRadius: 12)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.t("style.rules.defaults"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkSecondary)

                VStack(alignment: .leading, spacing: 8) {
                    builtInSheetRow(L10n.t("style.rules.d1.title"), detail: L10n.t("style.rules.d1.detail"))
                    TZHairline()
                    builtInSheetRow(L10n.t("style.rules.d2.title"), detail: L10n.t("style.rules.d2.detail"))
                    TZHairline()
                    builtInSheetRow(L10n.t("style.rules.d3.title"), detail: L10n.t("style.rules.d3.detail"))
                    TZHairline()
                    builtInSheetRow(L10n.t("style.rules.d4.title"), detail: L10n.t("style.rules.d4.detail"))
                }
                .padding(14)
                .tzElevatedCard(cornerRadius: 12)
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(TZCanvasBackdrop())
    }

    private func builtInSheetRow(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2.5) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TZTheme.inkPrimary)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(TZTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Helpers

    private func copyText(_ value: String, flag: Binding<Bool>) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        flag.wrappedValue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            flag.wrappedValue = false
        }
    }
}
