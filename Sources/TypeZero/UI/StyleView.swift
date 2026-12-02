import SwiftUI
import AppKit

// MARK: - Personal Writing Style Workbench
// Ordered Top-to-Bottom Pipeline:
// 1. System Default Rules -> 2. Personal Style Override -> 3. Bottom Live Effect Verification (with Voice & A/B Compare)

struct StyleView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var showTierExamples: Bool = false
    @State private var showBuiltInRules: Bool = false
    @State private var previewScene: AppToneProfile = .instantMessaging
    @State private var isTestingStyle: Bool = false
    @State private var previewOutput: String = ""
    @State private var previewMeta: String = ""
    @State private var defaultBaselineOutput: String = ""
    @State private var defaultBaselineMeta: String = ""
    @State private var isCompareMode: Bool = false
    @State private var previewError: String = ""
    @State private var copiedPreview: Bool = false
    @State private var copiedDefault: Bool = false

    private struct StyleQuickPreset: Identifiable {
        let id: String
        let title: String
        let icon: String
        let prompt: String
    }

    private struct StyleSamplePreset: Identifiable {
        let id: String
        let title: String
        let scene: AppToneProfile
        let rawSpeech: String

        static let meeting = StyleSamplePreset(
            id: "meeting",
            title: "会议改期 + 列点",
            scene: .instantMessaging,
            rawSpeech: "嗯那个帮我同步一下两件事第一周三下午两点开会不对周三我不在改周四下午三点吧顺便把会议室订好第二新版的风格页今天晚上前测完就能发"
        )
        static let casual = StyleSamplePreset(
            id: "casual",
            title: "日常沟通吐槽",
            scene: .instantMessaging,
            rawSpeech: "我觉得现在这个流程其实有点绕就是说每次改完设置还要切去别的软件试一下才能知道效果不太直观能不能就在页面里直接点一下看结果呀"
        )
        static let techMixed = StyleSamplePreset(
            id: "techMixed",
            title: "中英技术沟通",
            scene: .aiPromptAndNotes,
            rawSpeech: "我们把 DeepSeek 的 system prompt 保持静态这样可以命中 KV cache 然后用户的 custom style 放到 user message 里面延迟基本不增加"
        )

        static let all: [StyleSamplePreset] = [meeting, casual, techMixed]
    }

    private static let quickPresets: [StyleQuickPreset] = [
        .init(
            id: "concise",
            title: "极简干练",
            icon: "bolt.fill",
            prompt: "说话直接干练，去掉多余客套和冗余过渡词，优先使用简洁短句，结论放前面，少用感叹号。"
        ),
        .init(
            id: "wechat",
            title: "微信松弛感",
            icon: "bubble.left.and.bubble.right.fill",
            prompt: "保持轻松自然的聊天口吻，不要书面化和公文腔，保留口语里的亲切感和“好的/没问题/哈哈”等自然回应，句子短一点更易读。"
        ),
        .init(
            id: "formal",
            title: "商务书面",
            icon: "envelope.fill",
            prompt: "整体语气礼貌克制、条理清晰，整理成偏正式的书面表达，但不要过度官腔；多条事项用清晰的编号呈现。"
        ),
        .init(
            id: "tech",
            title: "技术极客",
            icon: "chevron.left.forwardslash.chevron.right",
            prompt: "保持工程技术表达习惯，保留所有英文专有名词、代码符号、参数名和路径原貌，逻辑紧凑，要点用简洁列表展开。"
        )
    ]

    private var activeStyleText: String {
        appState.llmConfig.normalizedCustomStylePrompt
    }

    private var hasCustomStyle: Bool {
        !activeStyleText.isEmpty
    }

    private var allowsBlankLines: Bool {
        PolishEngine.userStyleAllowsBlankLines(activeStyleText)
    }

    private var activeEngineBadge: String {
        if appState.llmConfig.formattingStyle == .verbatimLocal {
            return "原声直出（本地）"
        }
        if appState.isOfficialCloudTrialActive {
            return "TypeZero 自研云端引擎"
        }
        return "\(appState.llmConfig.selectedProvider.shortName) · \(appState.llmConfig.modelName)"
    }

    private var headerStatusPill: (text: String, dot: Color, fg: Color, bg: Color) {
        if appState.llmConfig.formattingStyle == .verbatimLocal {
            return ("不整理（原声直出）", TZTheme.inkMuted.opacity(0.6), TZTheme.inkSecondary, TZTheme.recessedWell)
        }
        if hasCustomStyle {
            return ("默认规则 + 个人风格生效中", TZTheme.accent, TZTheme.accent, TZTheme.accentSoft)
        }
        return ("系统默认规则生效中", TZTheme.emerald, TZTheme.emerald, TZTheme.emeraldSoft)
    }

    private var verificationPipelineBadge: String {
        switch appState.llmConfig.formattingStyle {
        case .verbatimLocal:
            return "不整理（原声直出）"
        case .lightPolish:
            return hasCustomStyle ? "轻度整理 + 个人风格 (\(activeStyleText.count) 字)" : "轻度整理（系统默认）"
        case .structured:
            return hasCustomStyle ? "深度整理 + 个人风格 (\(activeStyleText.count) 字)" : "深度整理（系统默认）"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            headerSection
            defaultRulesSection
            customStyleSection
            livePreviewSection
        }
        .onChange(of: appState.stylePreviewAutoRunTick) { _, _ in
            let trimmed = appState.stylePreviewInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            runPreview(compareWithDefault: hasCustomStyle && appState.llmConfig.formattingStyle != .verbatimLocal)
        }
    }

    // MARK: - Header

    private var headerSection: some View {
        let pill = headerStatusPill

        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("个人风格")
                    .font(TZFont.title(24))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text("从上到下依次生效：系统默认规则 → 叠加你的个人风格 → 最底部实时验证最终效果")
                    .font(.system(size: 12.5))
                    .foregroundStyle(TZTheme.inkSecondary)
            }
            Spacer()
            HStack(spacing: 5.5) {
                Circle()
                    .fill(pill.dot)
                    .frame(width: 6.5, height: 6.5)
                Text(pill.text)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(pill.fg)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(pill.bg)
            .clipShape(Capsule())
        }
    }

    // MARK: - Section 1: System Default Formatting Rules + Built-In Guardrails

    private var defaultRulesSection: some View {
        TZGroupedSection(title: "① 系统默认整理规则（基础层）") {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showTierExamples.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Text(showTierExamples ? "收起示例" : "查看示例")
                    Image(systemName: showTierExamples ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(TZTheme.accent)
            }
            .buttonStyle(.plain)
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Text("整理程度")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        Spacer()
                        TZSegmentedBar(
                            items: [
                                .init(title: "不整理", isSelected: appState.llmConfig.formattingStyle == .verbatimLocal) {
                                    appState.llmConfig.formattingStyle = .verbatimLocal
                                },
                                .init(title: "轻度整理", isSelected: appState.llmConfig.formattingStyle == .lightPolish) {
                                    appState.llmConfig.formattingStyle = .lightPolish
                                },
                                .init(title: "深度整理", isSelected: appState.llmConfig.formattingStyle == .structured) {
                                    appState.llmConfig.formattingStyle = .structured
                                }
                            ],
                            compact: true
                        )
                        .frame(width: 290)
                    }

                    Text(tierSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(TZTheme.inkSecondary)

                    if appState.llmConfig.formattingStyle == .verbatimLocal {
                        TZInlineFeedbackBanner(
                            message: "当前为「不整理（原声直出）」，听写仅经本地词库修词直接上屏；下方个人风格设定在切换为「轻度整理」或「深度整理」后生效。",
                            isWarning: true
                        )
                    }

                    if showTierExamples {
                        tierComparisonDrawer
                    }
                }
                .padding(16)

                TZHairline(leadingInset: 16)

                styleSwitchRow(
                    icon: "bubble.left.fill",
                    tint: TZTheme.cyan,
                    title: "聊天与终端去除结尾句号",
                    subtitle: "在微信、飞书、Slack 与终端等场景自动去掉末尾句号，沟通更自然",
                    isOn: $appState.llmConfig.stripTrailingPeriodInChatApps
                )

                TZHairline(leadingInset: 54)

                styleSwitchRow(
                    icon: "textformat.abc",
                    tint: TZTheme.accent,
                    title: "中英文盘古留白与数字规整",
                    subtitle: "自动在中英文与阿拉伯数字间补齐清爽空格（如「下午 3 点开会」）",
                    isOn: $appState.llmConfig.enablePanguSpacing
                )

                TZHairline(leadingInset: 54)

                styleSwitchRow(
                    icon: "hare.fill",
                    tint: TZTheme.emerald,
                    title: "28 字内短句免检直通",
                    subtitle: hasCustomStyle
                        ? "已填写个人风格：为保证风格一致，短句将自动走大模型润色"
                        : "未填个人风格时，干净短句跳过云端润色以实现 0ms 极速上屏",
                    isOn: $appState.llmConfig.enableFastBypassForShortPhrases
                )

                TZHairline(leadingInset: 16)

                builtInRulesInlineDisclosure
            }
        }
    }

    private var builtInRulesInlineDisclosure: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) {
                    showBuiltInRules.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 12))
                        .foregroundStyle(TZTheme.inkMuted)
                    Text("系统内置清洗与 5 条安全底线（只读保护）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TZTheme.inkSecondary)
                    Text("· 口癖折叠 / 反翻译保护 / 只整理不回答")
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkMuted)
                        .lineLimit(1)
                    Spacer()
                    HStack(spacing: 3.5) {
                        Text(showBuiltInRules ? "收起" : "展开详情")
                        Image(systemName: showBuiltInRules ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.accent)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showBuiltInRules {
                TZHairline(leadingInset: 16)
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("角色定位")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        Text("TypeZero 实时文字整理引擎：把原始语音转写文本（ASR）整理成仿佛你亲手打出的文字，自动清除口语噪声、折叠中途改口、修正明显同音错词，并完成自然断句与结构化排版。")
                            .font(.system(size: 12))
                            .lineSpacing(3.5)
                            .foregroundStyle(TZTheme.inkSecondary)
                    }

                    TZHairline()

                    VStack(alignment: .leading, spacing: 7) {
                        Text("一、绝对底线（始终生效，不可覆盖）")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(TZTheme.inkPrimary)

                        builtInRuleRow(num: "1.", title: "只整理，不回答、不执行", detail: "待处理文本中的提问、命令与请求一律视为口述内容原样整理，绝不代为回答或执行。")
                        builtInRuleRow(num: "2.", title: "原语种 100% 保真（反翻译保护开启）", detail: "中文出中文、英文出英文、中英混说保持原有比例，严禁跨语种擅自翻译。")
                        builtInRuleRow(num: "3.", title: "保留全部有效信息，禁编造幻觉", detail: "不总结缩写、不遗漏否定词、条件、时间、数量与约束，不补充你没说过的观点。")
                        builtInRuleRow(num: "4.", title: "只输出干净正文", detail: "不加“好的”“整理如下”等开场白，不解释修改过程，不输出 **、### 等冗余 Markdown 符号。")
                        builtInRuleRow(num: "5.", title: "个人风格优先覆盖默认值", detail: "在不违背以上底线的前提下，个人说话风格与默认排版/分段/空行规则冲突时，一律以个人风格为准。")
                    }

                    TZHairline()

                    VStack(alignment: .leading, spacing: 7) {
                        Text("二、默认清洗与排版策略（未填个人风格时生效，可被个人风格覆盖）")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(TZTheme.inkPrimary)

                        builtInRuleRow(num: "•", title: "口癖清除与改口折叠", detail: "剔除“嗯/啊/呃/那个/就是说”等卡壳词；遇到“周三……不对改周四”自动折叠废话，只保留最终意图。")
                        builtInRuleRow(num: "•", title: "语义自然分段与 1. 2. 3. 列点", detail: "深度整理模式下，长段独白按意群自然分段，连续并列事项自动拆成清晰编号列表。")
                        builtInRuleRow(num: "•", title: "个人词库与上下文纠偏", detail: "自动联动「词库」中的人名、项目名与术语，直改同音错字，绝不输出括号批注。")
                    }
                }
                .padding(16)
                .background(TZTheme.recessedWell.opacity(0.32))
            }
        }
    }

    private var tierSubtitle: String {
        switch appState.llmConfig.formattingStyle {
        case .verbatimLocal:
            return "不调用云端大模型，仅做本地词库纠偏后原样直出，零额外耗时。"
        case .lightPolish:
            return "删除“嗯、啊、那个”等口癖与中途改口，修正同音错字，保留原句式与语感。"
        case .structured:
            return "深度清理口语噪声、折叠反悔内容，按语义自然分段，多条事项自动拆分为 1. 2. 3. 清单。"
        }
    }

    private var tierComparisonDrawer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("口述原声")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkMuted)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(TZTheme.recessedWell)
                    .clipShape(Capsule())
                Text("“嗯那个有两个事第一个周三开会不对改周四三点第二个把接口测一下”")
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkSecondary)
            }

            HStack(alignment: .top, spacing: 8) {
                tierExampleCard(
                    title: "不整理",
                    active: appState.llmConfig.formattingStyle == .verbatimLocal,
                    text: "嗯那个有两个事第一个周三开会不对改周四三点第二个把接口测一下"
                )
                tierExampleCard(
                    title: "轻度整理",
                    active: appState.llmConfig.formattingStyle == .lightPolish,
                    text: "有两个事，第一个周四三点开会，第二个把接口测一下。"
                )
                tierExampleCard(
                    title: "深度整理",
                    active: appState.llmConfig.formattingStyle == .structured,
                    text: "有 2 件事：\n1. 周四 3 点开会；\n2. 把接口测一下。"
                )
            }
        }
        .padding(12)
        .background(TZTheme.recessedWell.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(TZTheme.hairline, lineWidth: 1)
        )
    }

    private func tierExampleCard(title: String, active: Bool, text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? TZTheme.accent : TZTheme.inkSecondary)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(TZTheme.inkPrimary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(9)
        .background(active ? TZTheme.cardElevated : TZTheme.cardBg.opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(active ? TZTheme.accent.opacity(0.45) : TZTheme.hairline, lineWidth: active ? 1.1 : 0.8)
        )
    }

    // MARK: - Section 2: Personal Style Override (Higher Priority than Default Formatting)

    private var customStyleSection: some View {
        let charCount = appState.llmConfig.customStylePrompt.count
        let maxChars = LLMConfig.maxCustomStylePromptLength
        let softWarnChars = LLMConfig.customStyleSoftWarningLength
        let isLongStyle = charCount >= softWarnChars

        return TZGroupedSection(title: "② 我的个人说话风格（个性化覆盖层 · 优先级高于默认排版）") {
            HStack(spacing: 8) {
                Text(hasCustomStyle ? "已生效 · 覆盖默认排版" : "留空 · 走默认")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(hasCustomStyle ? TZTheme.accent : TZTheme.inkMuted)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(hasCustomStyle ? TZTheme.accentSoft : TZTheme.recessedWell)
                    .clipShape(Capsule())

                Text("\(charCount) / \(maxChars)")
                    .font(TZFont.mono(11, weight: .medium))
                    .foregroundStyle(charCount >= maxChars ? TZTheme.crimson : (isLongStyle ? TZTheme.amber : TZTheme.inkMuted))

                if !appState.llmConfig.customStylePrompt.isEmpty {
                    Button("清空") {
                        appState.llmConfig.customStylePrompt = ""
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Text("快捷参考：")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkMuted)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(Self.quickPresets) { preset in
                                let isMatched = appState.llmConfig.customStylePrompt.trimmingCharacters(in: .whitespacesAndNewlines) == preset.prompt
                                Button {
                                    appState.llmConfig.customStylePrompt = preset.prompt
                                } label: {
                                    HStack(spacing: 4.5) {
                                        Image(systemName: preset.icon)
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(preset.title)
                                            .font(.system(size: 11.5, weight: .medium))
                                    }
                                    .foregroundStyle(isMatched ? TZTheme.accent : TZTheme.inkSecondary)
                                    .padding(.horizontal, 9.5)
                                    .padding(.vertical, 5)
                                    .background(isMatched ? TZTheme.accentSoft : TZTheme.recessedWell)
                                    .clipShape(Capsule())
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(isMatched ? TZTheme.accent.opacity(0.40) : TZTheme.hairline, lineWidth: 0.9)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                TZMultilineTextEditor(
                    text: $appState.llmConfig.customStylePrompt,
                    placeholder: "这里默认留空，可按需填写你个人的说话风格、措辞习惯或排版偏好（支持键盘打字或点进框内直接语音口述，最高支持 5,000 字）。例如：\n• 说话直接干练，去掉客套废话，优先使用短句\n• 不同意群之间用空行分开，要点用 - 列出\n• 保留英文术语与产品名原貌",
                    fontSize: 13,
                    lineSpacing: 3.5,
                    maxLength: LLMConfig.maxCustomStylePromptLength,
                    textInset: NSSize(width: 6, height: 10),
                    role: .standard
                )
                .frame(height: 156)
                .background(TZTheme.recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(isLongStyle ? TZTheme.amber.opacity(0.45) : (hasCustomStyle ? TZTheme.accent.opacity(0.32) : TZTheme.cardBorder), lineWidth: 1)
                )

                if allowsBlankLines {
                    HStack(spacing: 7) {
                        Image(systemName: "text.alignleft")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(TZTheme.emerald)
                        Text(appState.llmConfig.formattingStyle == .verbatimLocal
                             ? "✓ 已识别「空行分块」规则：将当前整理程度切换为「轻度整理」或「深度整理」后，客户端会自动保留空行（\\n\\n）。"
                             : "✓ 已检测到「空行分块」规则：客户端已自动放行并保留空行（\\n\\n）不被压平。")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.emerald)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TZTheme.emeraldSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                if isLongStyle {
                    TZInlineFeedbackBanner(
                        message: "⚠️ 当前自定义风格已达 \(charCount) 字（建议 \(softWarnChars) 字内）：过长的自定义规则会明显增加大模型首包推理耗时、损害上屏速度，若感觉变慢请适当精简（最高支持 5,000 字）。",
                        isWarning: true
                    )
                }

                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.emerald)
                    Text("输入（或框内直接按快捷键口述）即自动保存并全局生效；除反翻译与只整理底线外，与默认规则冲突处均以这里为准。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkMuted)
                }
            }
            .padding(16)
        }
    }

    // MARK: - Section 3: Final Effect Verification (At the Very Bottom: Default + Personal Style)

    private var livePreviewSection: some View {
        let trimmedInput = appState.stylePreviewInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRecordingPreview = appState.isRecordingStylePreviewVoice

        return TZGroupedSection(title: "③ 最终效果验证（默认规则 + 个人风格）") {
            HStack(spacing: 7) {
                Text(verificationPipelineBadge)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(hasCustomStyle ? TZTheme.accent : TZTheme.emerald)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(hasCustomStyle ? TZTheme.accentSoft : TZTheme.emeraldSoft)
                    .clipShape(Capsule())

                Text(activeEngineBadge)
                    .font(TZFont.mono(11, weight: .medium))
                    .foregroundStyle(TZTheme.inkMuted)
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Button {
                        appState.toggleStylePreviewVoiceCapture()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isRecordingPreview ? "stop.fill" : "mic.fill")
                                .font(.system(size: 10.5, weight: .bold))
                            Text(isRecordingPreview ? "停止并试跑" : "开口试说")
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isRecordingPreview ? Color.white : TZTheme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isRecordingPreview ? TZTheme.crimson : TZTheme.accentSoft)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(isRecordingPreview ? Color.clear : TZTheme.accent.opacity(0.38), lineWidth: 0.9)
                        )
                    }
                    .buttonStyle(.plain)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6.5) {
                            ForEach(StyleSamplePreset.all) { sample in
                                let selected = (trimmedInput == sample.rawSpeech)
                                Button {
                                    appState.stylePreviewInput = sample.rawSpeech
                                    previewScene = sample.scene
                                } label: {
                                    Text(sample.title)
                                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(selected ? TZTheme.accent : TZTheme.inkSecondary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4.5)
                                        .background(selected ? TZTheme.accentSoft : TZTheme.recessedWell)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            if let latest = appState.history.first {
                                let selected = (trimmedInput == latest.rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines))
                                Button {
                                    appState.stylePreviewInput = latest.rawTranscript
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.system(size: 10))
                                        Text("用最近一条听写")
                                    }
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? TZTheme.accent : TZTheme.inkSecondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4.5)
                                    .background(selected ? TZTheme.accentSoft : TZTheme.recessedWell)
                                    .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !appState.stylePreviewInput.isEmpty {
                        Button("清空") {
                            appState.stylePreviewInput = ""
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkMuted)
                        .buttonStyle(.plain)
                    }
                }

                TZMultilineTextEditor(
                    text: $appState.stylePreviewInput,
                    placeholder: "直接打字、粘贴，或点左上方「开口试说」/ 在框内按快捷键说出测试口语，再点下方按钮预览最终效果…",
                    fontSize: 12.5,
                    lineSpacing: 3,
                    textInset: NSSize(width: 6, height: 8),
                    role: .stylePreviewRawInput
                )
                .frame(height: 82)
                .background(TZTheme.recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isRecordingPreview ? TZTheme.crimson.opacity(0.65) : TZTheme.hairline, lineWidth: isRecordingPreview ? 1.4 : 1)
                )

                if isRecordingPreview {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(TZTheme.crimson)
                            .frame(width: 7, height: 7)
                        Text("正在聆听测试口语… 说完点「停止并试跑」或再按一次触发键，将自动填入原文并生成对比效果")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.crimson)
                    }
                }

                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Text("模拟场景")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.inkMuted)
                        TZSegmentedBar(
                            items: [
                                .init(title: "即时聊天", isSelected: previewScene == .instantMessaging) {
                                    previewScene = .instantMessaging
                                },
                                .init(title: "邮件文档", isSelected: previewScene == .emailAndFormalDoc) {
                                    previewScene = .emailAndFormalDoc
                                },
                                .init(title: "笔记提问", isSelected: previewScene == .aiPromptAndNotes) {
                                    previewScene = .aiPromptAndNotes
                                }
                            ],
                            compact: true
                        )
                        .frame(width: 244)
                    }

                    Spacer()

                    if hasCustomStyle && appState.llmConfig.formattingStyle != .verbatimLocal {
                        Button {
                            runPreview(compareWithDefault: true)
                        } label: {
                            HStack(spacing: 4.5) {
                                Image(systemName: "rectangle.split.2x1")
                                    .font(.system(size: 11))
                                Text("对比默认 vs 个性化")
                            }
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                        .disabled(isTestingStyle || isRecordingPreview || trimmedInput.isEmpty)
                    }

                    Button {
                        runPreview(compareWithDefault: false)
                    } label: {
                        HStack(spacing: 5.5) {
                            if isTestingStyle {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(isTestingStyle ? "正在生成预览…" : "测试最终效果")
                        }
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true))
                    .disabled(isTestingStyle || isRecordingPreview || trimmedInput.isEmpty)
                }

                if !previewError.isEmpty {
                    HStack(spacing: 10) {
                        TZInlineFeedbackBanner(message: "❌ \(previewError)")
                        if previewError.contains("API Key") {
                            Button("去配置") {
                                appState.enginePanelTargetMode = .custom
                                withAnimation(.easeOut(duration: 0.14)) {
                                    appState.selectedTab = .engines
                                }
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true))
                        }
                    }
                }

                if !previewOutput.isEmpty {
                    if isCompareMode && !defaultBaselineOutput.isEmpty {
                        HStack(alignment: .top, spacing: 12) {
                            previewResultCard(
                                title: "系统默认整理（不含个人风格）",
                                badge: nil,
                                meta: defaultBaselineMeta,
                                text: defaultBaselineOutput,
                                highlighted: false,
                                copied: copiedDefault
                            ) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(defaultBaselineOutput, forType: .string)
                                copiedDefault = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                    copiedDefault = false
                                }
                            }

                            previewResultCard(
                                title: "叠加个人风格（最终实际生效）",
                                badge: "实际输出",
                                meta: previewMeta,
                                text: previewOutput,
                                highlighted: true,
                                copied: copiedPreview
                            ) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(previewOutput, forType: .string)
                                copiedPreview = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                    copiedPreview = false
                                }
                            }
                        }
                        .padding(.top, 2)
                    } else {
                        previewResultCard(
                            title: "最终上屏效果",
                            badge: appState.llmConfig.formattingStyle == .verbatimLocal
                                ? "原声直出"
                                : (hasCustomStyle ? "默认 + 个人风格" : "系统默认"),
                            meta: previewMeta,
                            text: previewOutput,
                            highlighted: hasCustomStyle,
                            copied: copiedPreview
                        ) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(previewOutput, forType: .string)
                            copiedPreview = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                copiedPreview = false
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }
            .padding(16)
        }
    }

    private func previewResultCard(
        title: String,
        badge: String?,
        meta: String,
        text: String,
        highlighted: Bool,
        copied: Bool,
        onCopy: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: highlighted ? "sparkles" : "text.bubble.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(highlighted ? TZTheme.accent : TZTheme.inkSecondary)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)

                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(highlighted ? TZTheme.accent : TZTheme.inkSecondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(highlighted ? TZTheme.accentSoft : TZTheme.recessedWell)
                        .clipShape(Capsule())
                }

                if !meta.isEmpty {
                    Text(meta)
                        .font(TZFont.mono(10.5, weight: .medium))
                        .foregroundStyle(TZTheme.emerald)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(TZTheme.emeraldSoft)
                        .clipShape(Capsule())
                }

                Spacer()

                Button(action: onCopy) {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10))
                        Text(copied ? "已复制" : "复制")
                    }
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))
            }

            Text(text)
                .font(.system(size: 13.5))
                .lineSpacing(4.5)
                .foregroundStyle(TZTheme.inkPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(TZTheme.cardElevated)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(highlighted ? TZTheme.accent.opacity(0.36) : TZTheme.hairline, lineWidth: 1)
                )
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: - Helpers

    private func styleSwitchRow(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkMuted)
            }

            Spacer()

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(TZTheme.accent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11.5)
    }

    private func builtInRuleRow(num: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text(num)
                .font(TZFont.mono(12, weight: .semibold))
                .foregroundStyle(TZTheme.accent)
                .frame(width: 18, alignment: .leading)
            (Text(title + "：").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(TZTheme.inkPrimary)
                + Text(detail).font(.system(size: 12.5)).foregroundStyle(TZTheme.inkSecondary))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func formatPreviewMeta(ttftMs: Int, totalMs: Int, usedLocalOnly: Bool) -> String {
        usedLocalOnly ? "本地直出 · 0ms" : "首字 \(ttftMs)ms · 总耗时 \(totalMs)ms"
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
                        previewMeta = formatPreviewMeta(
                            ttftMs: customRes.ttftMs,
                            totalMs: customRes.totalMs,
                            usedLocalOnly: customRes.usedLocalOnly
                        )
                        if let baselineRes {
                            defaultBaselineOutput = baselineRes.output
                            defaultBaselineMeta = formatPreviewMeta(
                                ttftMs: baselineRes.ttftMs,
                                totalMs: baselineRes.totalMs,
                                usedLocalOnly: baselineRes.usedLocalOnly
                            )
                            isCompareMode = true
                        } else {
                            defaultBaselineOutput = ""
                            defaultBaselineMeta = ""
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
                        defaultBaselineMeta = ""
                        isCompareMode = false
                        previewOutput = res.output
                        previewMeta = formatPreviewMeta(
                            ttftMs: res.ttftMs,
                            totalMs: res.totalMs,
                            usedLocalOnly: res.usedLocalOnly
                        )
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
