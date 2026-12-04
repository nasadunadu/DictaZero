import SwiftUI
import AppKit

// MARK: - Minimalist Organizing Depth & Optional Confirmable Personal Style Workbench

struct StyleView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var isEditingCustomStyle: Bool
    @State private var draftStylePrompt: String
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

    private static let quickPresets: [StyleQuickPreset] = [
        .init(
            id: "concise",
            title: "极简干练",
            prompt: "说话直接干练，去掉多余客套和冗余过渡词，优先使用简洁短句，结论放前面，少用感叹号。"
        ),
        .init(
            id: "wechat",
            title: "微信松弛",
            prompt: "保持轻松自然的聊天口吻，不要书面化和公文腔，保留口语里的亲切感和“好的/没问题/哈哈”等自然回应，句子短一点更易读。"
        ),
        .init(
            id: "formal",
            title: "商务书面",
            prompt: "整体语气礼貌克制、条理清晰，整理成偏正式的书面表达，但不要过度官腔；多条事项用清晰的编号呈现。"
        ),
        .init(
            id: "tech",
            title: "技术极客",
            prompt: "保持工程技术表达习惯，保留所有英文专有名词、代码符号、参数名和路径原貌，逻辑紧凑，要点用简洁列表展开。"
        )
    ]

    private var activeStyleText: String {
        appState.llmConfig.normalizedCustomStylePrompt
    }

    private var hasCustomStyle: Bool {
        !activeStyleText.isEmpty
    }

    private var hasUnsavedDraftChanges: Bool {
        Self.hasPendingCustomStyleChanges(
            draft: draftStylePrompt,
            saved: appState.llmConfig.customStylePrompt
        )
    }

    private var testPipelineText: String {
        switch appState.llmConfig.formattingStyle {
        case .verbatimLocal:
            return "不整理"
        case .lightPolish:
            return hasCustomStyle ? "轻微整理 + 我的风格" : "轻微整理"
        case .structured:
            return hasCustomStyle ? "深度整理 + 我的风格" : "深度整理"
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
            Text("整理深度")
                .font(TZFont.title(24))
                .foregroundStyle(TZTheme.inkPrimary)

            Spacer()

            Button {
                showBuiltInRules = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("内置规则")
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
                tierCard(tier: .verbatimLocal, title: "不整理")
                tierCard(tier: .lightPolish, title: "轻微整理")
                tierCard(tier: .structured, title: "深度整理")
            }

            if appState.llmConfig.formattingStyle == .verbatimLocal && hasCustomStyle {
                Text("当前为「不整理」，个性化整理风格暂不生效")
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

                    Text("增加我的整理风格")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)

                    Text("已生效 · \(activeStyleText.count) 字")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(TZTheme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(TZTheme.accentSoft)
                        .clipShape(Capsule())

                    Spacer()

                    Text("编辑")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(TZTheme.inkMuted)
                } else {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)

                    Text("增加我的整理风格")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)

                    Spacer()

                    Text("添加")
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

        return TZGroupedSection(title: "增加我的整理风格") {
            if displayCharCount > 0 {
                HStack(spacing: 8) {
                    Text("\(displayCharCount) 字")
                        .font(.system(size: 11.5))
                        .foregroundStyle(isLongStyle ? TZTheme.amber : TZTheme.inkMuted)

                    Button("清空") {
                        draftStylePrompt = ""
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .buttonStyle(.plain)
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(Self.quickPresets) { preset in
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
                    Spacer(minLength: 0)
                }

                TZMultilineTextEditor(
                    text: $draftStylePrompt,
                    placeholder: "写下你的整理风格要求，点击下方「确认」生效…",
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
                    Text("内容较长（\(charCount) 字），建议精简至 \(softWarnChars) 字内")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.amber)
                }

                let canCancel = hasUnsavedDraftChanges || !hasCustomStyle
                HStack(spacing: 8) {
                    if hasUnsavedDraftChanges {
                        Text("修改尚未确认")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.amber)
                    } else if hasCustomStyle {
                        Text("已生效")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkMuted)
                    }

                    Spacer()

                    Button("取消") {
                        draftStylePrompt = appState.llmConfig.customStylePrompt
                        if !hasCustomStyle {
                            withAnimation(.easeOut(duration: 0.16)) {
                                isEditingCustomStyle = false
                            }
                        }
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                    .disabled(!canCancel)

                    Button("确认") {
                        let normalizedEmpty = draftStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let valueToSave = normalizedEmpty ? "" : draftStylePrompt
                        draftStylePrompt = valueToSave
                        appState.llmConfig.customStylePrompt = valueToSave
                        if normalizedEmpty {
                            withAnimation(.easeOut(duration: 0.16)) {
                                isEditingCustomStyle = false
                            }
                            appState.statusBanner = "已关闭我的整理风格"
                        } else {
                            appState.statusBanner = "已保存我的整理风格"
                        }
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    .disabled(!hasUnsavedDraftChanges)
                }
            }
            .padding(13)
        }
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

        return TZGroupedSection(title: "效果测试") {
            HStack(spacing: 10) {
                Text(testPipelineText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkMuted)

                if !appState.stylePreviewInput.isEmpty {
                    Button {
                        copyText(appState.stylePreviewInput, flag: $copiedPreview)
                    } label: {
                        Text(copiedPreview ? "已复制" : "复制")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(copiedPreview ? TZTheme.emerald : TZTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)

                    Button("清空") {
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
                    Text("上方修改点击「确认」后才会在测试与日常听写中生效")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.amber)
                }

                TZMultilineTextEditor(
                    text: $appState.stylePreviewInput,
                    placeholder: "点击此处，按 \(appState.activeTriggerCompactLabel) 说话即可测试当前整理效果…",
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
                Text("内置规则")
                    .font(TZFont.title(18))
                    .foregroundStyle(TZTheme.inkPrimary)

                Spacer()

                Button("完成") {
                    showBuiltInRules = false
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("底线保护")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkSecondary)

                VStack(alignment: .leading, spacing: 8) {
                    builtInSheetRow("只整理不回答", detail: "把口述中的问题和指令当文本整理，不代为作答或执行")
                    TZHairline()
                    builtInSheetRow("保持原语种", detail: "中文出中文、中英混说保留原貌，不擅自跨语种翻译")
                    TZHairline()
                    builtInSheetRow("保留原意不编造", detail: "不遗漏时间、数字、否定与前提条件，不补充没说过的话")
                    TZHairline()
                    builtInSheetRow("只输出干净正文", detail: "不加开场白或总结语，不输出多余 Markdown 装饰符号")
                }
                .padding(14)
                .tzElevatedCard(cornerRadius: 12)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("默认策略")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkSecondary)

                VStack(alignment: .leading, spacing: 8) {
                    builtInSheetRow("强去口语与改口", detail: "彻底清理“呃、嗯、那个、就是说、其实、这块”等冗余词，改口以后面为准")
                    TZHairline()
                    builtInSheetRow("同块同主题·空行分块", detail: "深度整理默认按主题/阶段自动空行分块，复杂口述自动拆成总起 + 编号小标题与分条")
                    TZHairline()
                    builtInSheetRow("联动个人词库", detail: "自动结合词库中的人名、项目名与术语直接纠正同音词")
                    TZHairline()
                    builtInSheetRow("我的风格优先", detail: "在不违背底线的前提下，个人整理风格优先于系统默认排版")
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
