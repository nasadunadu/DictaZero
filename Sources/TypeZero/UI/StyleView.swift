import SwiftUI
import AppKit

// MARK: - Minimalist Organizing Depth & Optional Confirmable Personal Style Workbench

struct StyleView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var isEditingCustomStyle: Bool
    @State private var draftStylePrompt: String
    @State private var showBuiltInRules: Bool = false
    @State private var previewScene: AppToneProfile = .instantMessaging
    @State private var isTestingStyle: Bool = false
    @State private var previewOutput: String
    @State private var defaultBaselineOutput: String
    @State private var isCompareMode: Bool
    @State private var previewError: String = ""
    @State private var copiedPreview: Bool = false
    @State private var copiedDefault: Bool = false

    init(
        appState: AppState,
        initialExpandedCustomStyle: Bool = false,
        initialPreviewOutput: String = "",
        initialDefaultBaselineOutput: String = "",
        initialCompareMode: Bool = false
    ) {
        self.appState = appState
        self._isEditingCustomStyle = State(initialValue: initialExpandedCustomStyle)
        self._draftStylePrompt = State(initialValue: appState.llmConfig.customStylePrompt)
        self._previewOutput = State(initialValue: initialPreviewOutput)
        self._defaultBaselineOutput = State(initialValue: initialDefaultBaselineOutput)
        self._isCompareMode = State(initialValue: initialCompareMode)
    }

    private struct StyleQuickPreset: Identifiable {
        let id: String
        let title: String
        let prompt: String
    }

    private struct StyleSamplePreset: Identifiable {
        let id: String
        let title: String
        let scene: AppToneProfile
        let rawSpeech: String

        static let meeting = StyleSamplePreset(
            id: "meeting",
            title: "会议改期",
            scene: .instantMessaging,
            rawSpeech: "嗯那个帮我同步一下两件事第一周三下午两点开会不对周三我不在改周四下午三点吧顺便把会议室订好第二新版的风格页今天晚上前测完就能发"
        )
        static let casual = StyleSamplePreset(
            id: "casual",
            title: "日常吐槽",
            scene: .instantMessaging,
            rawSpeech: "我觉得现在这个流程其实有点绕就是说每次改完设置还要切去别的软件试一下才能知道效果不太直观能不能就在页面里直接点一下看结果呀"
        )
        static let techMixed = StyleSamplePreset(
            id: "techMixed",
            title: "中英技术",
            scene: .aiPromptAndNotes,
            rawSpeech: "我们把 DeepSeek 的 system prompt 保持静态这样可以命中 KV cache 然后用户的 custom style 放到 user message 里面延迟基本不增加"
        )

        static let all: [StyleSamplePreset] = [meeting, casual, techMixed]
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
        draftStylePrompt != appState.llmConfig.customStylePrompt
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
        .onChange(of: appState.stylePreviewAutoRunTick) { _, _ in
            let trimmed = appState.stylePreviewInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            runPreview(compareWithDefault: hasCustomStyle && appState.llmConfig.formattingStyle != .verbatimLocal)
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

                HStack(spacing: 8) {
                    if hasUnsavedDraftChanges {
                        Text("修改尚未确认")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.amber)
                    }

                    Spacer()

                    Button("取消") {
                        draftStylePrompt = appState.llmConfig.customStylePrompt
                        withAnimation(.easeOut(duration: 0.16)) {
                            isEditingCustomStyle = false
                        }
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                    Button("确认") {
                        let normalizedEmpty = draftStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        appState.llmConfig.customStylePrompt = draftStylePrompt
                        withAnimation(.easeOut(duration: 0.16)) {
                            isEditingCustomStyle = false
                        }
                        appState.statusBanner = normalizedEmpty ? "已关闭我的整理风格" : "已保存我的整理风格"
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                }
            }
            .padding(13)
        }
    }

    // MARK: - Block 3: 效果测试 (At Very Bottom)

    private var effectTestSection: some View {
        let trimmedInput = appState.stylePreviewInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRecordingPreview = appState.isRecordingStylePreviewVoice

        return TZGroupedSection(title: "效果测试") {
            Text(testPipelineText)
                .font(.system(size: 11.5))
                .foregroundStyle(TZTheme.inkMuted)
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if isEditingCustomStyle && hasUnsavedDraftChanges {
                    Text("上方修改点击「确认」后才会在测试与日常听写中生效")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.amber)
                }

                TZMultilineTextEditor(
                    text: $appState.stylePreviewInput,
                    placeholder: "输入或点下方「开口说」，测试当前最终效果…",
                    fontSize: 12.5,
                    lineSpacing: 3.5,
                    textInset: NSSize(width: 6, height: 8),
                    role: .stylePreviewRawInput
                )
                .frame(height: 62)
                .background(TZTheme.recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isRecordingPreview ? TZTheme.crimson.opacity(0.65) : TZTheme.hairline, lineWidth: isRecordingPreview ? 1.4 : 1)
                )

                if isRecordingPreview {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(TZTheme.crimson)
                            .frame(width: 6.5, height: 6.5)
                        Text("正在聆听…说完点「停止」或再按一次触发键")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.crimson)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        appState.toggleStylePreviewVoiceCapture()
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: isRecordingPreview ? "stop.fill" : "mic.fill")
                                .font(.system(size: 10.5, weight: .bold))
                            Text(isRecordingPreview ? "停止" : "开口说")
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isRecordingPreview ? Color.white : TZTheme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isRecordingPreview ? TZTheme.crimson : TZTheme.accentSoft)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        ForEach(StyleSamplePreset.all) { sample in
                            Button(sample.title) {
                                appState.stylePreviewInput = sample.rawSpeech
                                previewScene = sample.scene
                            }
                        }
                        if let latest = appState.history.first {
                            Divider()
                            Button("最近一条听写") {
                                appState.stylePreviewInput = latest.rawTranscript
                            }
                        }
                    } label: {
                        Text("示例")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.inkSecondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(TZTheme.recessedWell)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(TZTheme.hairline, lineWidth: 0.85)
                    )

                    Menu {
                        Button("即时聊天") { previewScene = .instantMessaging }
                        Button("邮件文档") { previewScene = .emailAndFormalDoc }
                        Button("笔记提问") { previewScene = .aiPromptAndNotes }
                        Button("代码终端") { previewScene = .shellTerminal }
                    } label: {
                        Text(sceneTitle(previewScene))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.inkSecondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(TZTheme.recessedWell)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(TZTheme.hairline, lineWidth: 0.85)
                    )

                    if !appState.stylePreviewInput.isEmpty {
                        Button("清空") {
                            appState.stylePreviewInput = ""
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkMuted)
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    if hasCustomStyle && appState.llmConfig.formattingStyle != .verbatimLocal {
                        Button("对比默认") {
                            runPreview(compareWithDefault: true)
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                        .disabled(isTestingStyle || isRecordingPreview || trimmedInput.isEmpty)
                    }

                    Button {
                        runPreview(compareWithDefault: false)
                    } label: {
                        HStack(spacing: 5) {
                            if isTestingStyle {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(isTestingStyle ? "测试中…" : "测试")
                        }
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    .disabled(isTestingStyle || isRecordingPreview || trimmedInput.isEmpty)
                }

                if !previewError.isEmpty {
                    HStack(spacing: 8) {
                        TZInlineFeedbackBanner(message: previewError, isWarning: true)
                        if previewError.contains("API Key") {
                            Button("去配置") {
                                appState.enginePanelTargetMode = .custom
                                withAnimation(.easeOut(duration: 0.14)) {
                                    appState.selectedTab = .engines
                                }
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                        }
                    }
                }

                if !previewOutput.isEmpty {
                    if isCompareMode && !defaultBaselineOutput.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            previewResultCard(
                                title: "默认效果",
                                text: defaultBaselineOutput,
                                highlighted: false,
                                copied: copiedDefault
                            ) {
                                copyText(defaultBaselineOutput, flag: $copiedDefault)
                            }

                            previewResultCard(
                                title: "我的风格",
                                text: previewOutput,
                                highlighted: true,
                                copied: copiedPreview
                            ) {
                                copyText(previewOutput, flag: $copiedPreview)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                    } else {
                        previewResultCard(
                            title: "效果预览",
                            text: previewOutput,
                            highlighted: hasCustomStyle,
                            copied: copiedPreview
                        ) {
                            copyText(previewOutput, flag: $copiedPreview)
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(13)
        }
    }

    // MARK: - Result Card

    private func previewResultCard(
        title: String,
        text: String,
        highlighted: Bool,
        copied: Bool,
        onCopy: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(highlighted ? TZTheme.accent : TZTheme.inkSecondary)

                Spacer()

                Button(action: onCopy) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(copied ? TZTheme.emerald : TZTheme.inkMuted)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Text(text)
                .font(.system(size: 13))
                .lineSpacing(4.5)
                .foregroundStyle(TZTheme.inkPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(12)
                .background(TZTheme.cardElevated)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(highlighted ? TZTheme.accent.opacity(0.32) : TZTheme.hairline, lineWidth: 1)
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
                    builtInSheetRow("去除口癖与改口", detail: "自动清理“嗯、啊、那个”，改口时只保留最终意图")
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

    // MARK: - Actions & Helpers

    private func sceneTitle(_ scene: AppToneProfile) -> String {
        switch scene {
        case .instantMessaging:
            return "即时聊天"
        case .emailAndFormalDoc:
            return "邮件文档"
        case .aiPromptAndNotes:
            return "笔记提问"
        case .shellTerminal:
            return "代码终端"
        }
    }

    private func copyText(_ value: String, flag: Binding<Bool>) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        flag.wrappedValue = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
            flag.wrappedValue = false
        }
    }

    private func runPreview(compareWithDefault: Bool) {
        let trimmed = appState.stylePreviewInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isTestingStyle else { return }
        isTestingStyle = true
        previewError = ""
        copiedPreview = false
        copiedDefault = false
        let runAB = compareWithDefault && hasCustomStyle && appState.llmConfig.formattingStyle != .verbatimLocal

        Task {
            do {
                if runAB {
                    async let customTask = appState.runStylePreview(
                        sampleText: trimmed,
                        toneProfile: previewScene,
                        ignoreCustomStyle: false
                    )
                    async let baselineTask = appState.runStylePreview(
                        sampleText: trimmed,
                        toneProfile: previewScene,
                        ignoreCustomStyle: true
                    )
                    let customRes = try await customTask
                    let baselineRes = try? await baselineTask
                    await MainActor.run {
                        previewOutput = customRes.output
                        if let baselineRes {
                            defaultBaselineOutput = baselineRes.output
                            isCompareMode = true
                        } else {
                            defaultBaselineOutput = ""
                            isCompareMode = false
                        }
                        isTestingStyle = false
                    }
                } else {
                    let res = try await appState.runStylePreview(
                        sampleText: trimmed,
                        toneProfile: previewScene,
                        ignoreCustomStyle: false
                    )
                    await MainActor.run {
                        defaultBaselineOutput = ""
                        isCompareMode = false
                        previewOutput = res.output
                        isTestingStyle = false
                    }
                }
            } catch {
                await MainActor.run {
                    previewError = error.localizedDescription
                    isTestingStyle = false
                }
            }
        }
    }
}
