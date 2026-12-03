import SwiftUI
import AppKit

// MARK: - Dedicated Bilingual Translation Tab (Beta)

struct BilingualTranslationView: View {
    @ObservedObject var appState: AppState

    private var recentTranslations: [DictationRecord] {
        Array(appState.history.filter { $0.mode == .translate }.prefix(5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            headerBar

            workflowRibbon

            hotkeyCard

            languageDirectionCard

            recentTranslationsCard
        }
    }

    // MARK: Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("双语翻译")
                        .font(TZFont.title(25))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text("Beta")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(TZTheme.cyan)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(TZTheme.cyan.opacity(0.14))
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(TZTheme.cyan.opacity(0.32), lineWidth: 0.8))
                }
                Text("独立于语音输入法的双语口述翻译通道 · 先纠错原稿，再按纠错稿翻译直上屏")
                    .font(.system(size: 12.5))
                    .foregroundStyle(TZTheme.inkMuted)
            }

            Spacer()

            HStack(spacing: 8) {
                Text(appState.llmConfig.enableTranslationHotkey ? "已启用" : "已关闭")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(appState.llmConfig.enableTranslationHotkey ? TZTheme.cyan : TZTheme.inkMuted)
                Toggle("", isOn: $appState.llmConfig.enableTranslationHotkey)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(TZTheme.cyan)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(TZTheme.cardElevated)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(TZTheme.cardBorder, lineWidth: 1))
        }
    }

    // MARK: 3-Step Workflow Ribbon

    private var workflowRibbon: some View {
        HStack(spacing: 10) {
            workflowStep(
                step: "1",
                title: "按独立翻译键开口说",
                detail: "当前触发键 \(appState.activeTranslateTriggerCompactLabel)，与日常口述完全独立"
            )
            workflowStep(
                step: "2",
                title: "先纠错源语原稿",
                detail: "自动纠同音错字、去口癖，悬浮胶囊实时亮绿核对"
            )
            workflowStep(
                step: "3",
                title: "译文直接上屏",
                detail: "严格基于已纠错原稿翻译，仅译文落入当前输入框"
            )
        }
    }

    private func workflowStep(step: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(step)
                    .font(TZFont.mono(10.5, weight: .bold))
                    .foregroundStyle(TZTheme.cyan)
                    .frame(width: 18, height: 18)
                    .background(TZTheme.cyan.opacity(0.14))
                    .clipShape(Circle())
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                    .lineLimit(1)
            }
            Text(detail)
                .font(.system(size: 11.2))
                .foregroundStyle(TZTheme.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(TZTheme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
        )
    }

    // MARK: Translation Hotkey Card

    private var hotkeyCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text("翻译触发快捷键")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text("自动防冲突检测，不会与日常听写键（\(appState.activeTriggerCompactLabel)）冲突")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkMuted)
                }

                Spacer()

                if appState.llmConfig.enableTranslationHotkey {
                    if appState.isRecordingTranslateShortcut {
                        HStack(spacing: 7) {
                            Text("按下任意修饰键或组合键…")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                                .background(Capsule().fill(TZTheme.cyan))
                            Button("取消") { appState.cancelShortcutCapture() }
                                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                        }
                    } else {
                        TZKeycapView(label: appState.activeTranslateTriggerCompactLabel, size: .medium, highlighted: false)

                        Menu("切换预设") {
                            ForEach(TriggerKeyOption.presetMatrixOrder) { opt in
                                Button {
                                    appState.setTranslateTriggerKey(opt)
                                } label: {
                                    HStack {
                                        Text(opt.displayName)
                                        if appState.translateTriggerKey == opt {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(TZTheme.cardElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 1))
                        .fixedSize()

                        Button {
                            appState.startShortcutCapture(for: .translate)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "record.circle")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(TZTheme.cyan)
                                Text("录制")
                            }
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                    }
                } else {
                    Text("开启右上角开关后可配置")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkMuted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(TZTheme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
        )
        .opacity(appState.llmConfig.enableTranslationHotkey ? 1.0 : 0.65)
    }

    // MARK: Language Direction Card

    private var languageDirectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text("翻译语种方向")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text("支持 Top 10 常用语种互译，菜单栏弹窗也可随时一键切换")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkMuted)
                }

                Spacer()

                Text("复用\(appState.isOfficialCloudTrialActive ? "超级 VIP" : appState.llmConfig.selectedProvider.shortName)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(TZTheme.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(TZTheme.accentSoft.opacity(0.75))
                    .clipShape(Capsule())
            }

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Text("说话语言")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkMuted)
                    Picker("", selection: Binding(
                        get: { appState.translationSourceOption },
                        set: { appState.setTranslationSource($0) }
                    )) {
                        ForEach(TranslationSourceOption.allOptions) { srcOpt in
                            Text(srcOpt.displayName).tag(srcOpt)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(TZTheme.cardElevated)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.9))

                Button {
                    appState.swapTranslationLanguages()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TZTheme.cyan)
                        .frame(width: 30, height: 30)
                        .background(TZTheme.cardElevated)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(TZTheme.cardBorder, lineWidth: 0.9))
                }
                .buttonStyle(.plain)
                .help("互换说话语言与目标语种")

                HStack(spacing: 6) {
                    Text("翻译为")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkMuted)
                    Picker("", selection: Binding(
                        get: { appState.llmConfig.translationTargetLanguage },
                        set: { appState.setTranslationTarget($0) }
                    )) {
                        ForEach(TranslationLanguage.allCases) { targetOpt in
                            Text(targetOpt.displayName).tag(targetOpt)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(TZTheme.cardElevated)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.9))

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(TZTheme.recessedWell.opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(TZTheme.hairline, lineWidth: 0.9)
            )

            if appState.needsCloudASRHintForTranslationSource {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.amber)
                    Text("离线 SenseVoice 仅支持中/英/日/韩语音输入，说「\(appState.translationSourceOption.displayName)」建议切换超级 VIP 或云端语音识别")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.amber)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(TZTheme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
        )
        .opacity(appState.llmConfig.enableTranslationHotkey ? 1.0 : 0.65)
    }

    // MARK: Recent Translation Records

    private var recentTranslationsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近翻译记录")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Spacer()
                if !recentTranslations.isEmpty {
                    Button("查看全部历史") {
                        appState.selectedTab = .history
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                }
            }

            if recentTranslations.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.system(size: 16))
                        .foregroundStyle(TZTheme.inkMuted)
                    Text("还没有翻译记录。点击任意输入框，按 \(appState.activeTranslateTriggerCompactLabel) 说一句试试吧。")
                        .font(.system(size: 12))
                        .foregroundStyle(TZTheme.inkMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
                .padding(.horizontal, 12)
                .background(TZTheme.recessedWell.opacity(0.6))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(recentTranslations.enumerated()), id: \.element.id) { idx, rec in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text("译 · \(rec.translationSummary ?? "语音翻译")")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(TZTheme.cyan)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(TZTheme.cyan.opacity(0.13))
                                    .clipShape(Capsule())
                                Text(rec.targetAppName)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(TZTheme.inkMuted)
                                Spacer()
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(rec.polishedText, forType: .string)
                                    appState.statusBanner = "已复制译文到剪贴板"
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 11))
                                        .foregroundStyle(TZTheme.inkMuted)
                                }
                                .buttonStyle(.plain)
                                .help("复制译文")
                            }

                            Text(rec.polishedText)
                                .font(.system(size: 12.8, weight: .medium))
                                .foregroundStyle(TZTheme.inkPrimary)
                                .textSelection(.enabled)

                            let sourceText = (rec.correctedSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                                ? (rec.correctedSource ?? rec.rawTranscript)
                                : rec.rawTranscript
                            HStack(alignment: .top, spacing: 5) {
                                Text("纠错原稿")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(TZTheme.emerald)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(TZTheme.emeraldSoft)
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                Text(sourceText)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(TZTheme.inkSecondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 10)

                        if idx < recentTranslations.count - 1 {
                            TZHairline(leadingInset: 0)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(TZTheme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
        )
    }
}
