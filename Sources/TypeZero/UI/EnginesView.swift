import SwiftUI
import AppKit

// MARK: - Minimalist 闪电说-Style Dual Engines View (Symmetrical Confirm + 2-Column Provider Cards + Modal Sheets)

struct EnginesView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var scheme
    @AppStorage("tz_engine_guide_dismissed") private var guideDismissed: Bool = false

    @State private var draftMode: EnginePanelMode = .official
    @State private var draftASR: ASRProviderOption = .volcSeedASR
    @State private var draftLLM: LLMProviderOption = .deepseek
    @State private var isApplyingEngineChange: Bool = false
    @State private var applyEngineError: String = ""
    @State private var activeSheet: EngineConfigSheet? = nil

    @State private var draftLLMKey: String = ""
    @State private var draftLLMModel: String = ""
    @State private var draftLLMBaseURL: String = ""
    @State private var showVoucherDrawer: Bool = false
    @State private var justClaimedTrial: Bool = false
    @State private var resendCooldown: Int = 0
    @State private var cooldownTimer: Timer? = nil

    private enum EngineConfigSheet: Identifiable {
        case officialVIP
        case volcASR
        case openAIASR
        case localASR
        case llm(LLMProviderOption)

        var id: String {
            switch self {
            case .officialVIP: return "officialVIP"
            case .volcASR: return "volcASR"
            case .openAIASR: return "openAIASR"
            case .localASR: return "localASR"
            case .llm(let p): return "llm_\(p.rawValue)"
            }
        }
    }

    // MARK: - Pure Testable Helpers

    nonisolated static func hasPendingSelection(
        activeOfficial: Bool,
        activeASR: ASRProviderOption,
        activeLLM: LLMProviderOption,
        draftOfficial: Bool,
        draftASR: ASRProviderOption,
        draftLLM: LLMProviderOption
    ) -> Bool {
        if draftOfficial != activeOfficial {
            return true
        }
        if !draftOfficial {
            return draftASR != activeASR || draftLLM != activeLLM
        }
        return false
    }

    nonisolated static func shouldShowRecommendationGuide(
        hasPersonalASR: Bool,
        hasPersonalLLM: Bool,
        dismissed: Bool
    ) -> Bool {
        !dismissed && !(hasPersonalASR && hasPersonalLLM)
    }

    // MARK: - Derived State

    private var hasPendingChanges: Bool {
        Self.hasPendingSelection(
            activeOfficial: appState.isOfficialCloudTrialActive,
            activeASR: appState.llmConfig.asrProvider,
            activeLLM: appState.llmConfig.selectedProvider,
            draftOfficial: draftMode == .official,
            draftASR: draftASR,
            draftLLM: draftLLM
        )
    }

    private var hasPersonalASRConfigured: Bool {
        appState.hasPersonalBYOKASRReady || appState.senseVoiceLoaded
    }

    private var hasPersonalLLMConfigured: Bool {
        LLMProviderOption.allCases.contains { isLLMConfigured($0) }
    }

    private var dualEngineStatusPill: (text: String, ready: Bool) {
        if appState.isOfficialCloudTrialActive {
            return ("超级 VIP", true)
        }
        guard appState.hasAnyEngineReady else {
            return ("待配置", false)
        }
        let asr: String = {
            switch appState.llmConfig.asrProvider {
            case .volcSeedASR: return "豆包 2.0"
            case .openAIWhisper: return appState.isGroqASRSelected ? "Groq" : "OpenAI"
            case .localSenseVoice: return "离线"
            }
        }()
        if appState.llmConfig.formattingStyle == .verbatimLocal {
            return ("\(asr) · 原声", true)
        }
        return ("\(asr) · \(appState.llmConfig.selectedProvider.shortName)", true)
    }

    private let gridColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection

            if Self.shouldShowRecommendationGuide(
                hasPersonalASR: hasPersonalASRConfigured,
                hasPersonalLLM: hasPersonalLLMConfigured,
                dismissed: guideDismissed
            ) {
                compactRecommendationBar
            }

            masterEngineSection
            asrProvidersSection
            llmProvidersSection
            speechLocaleSection
        }
        .sheet(item: $activeSheet) { sheet in
            sheetBody(for: sheet)
                .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
        }
        .onAppear {
            syncDraftsFromState(targetOverride: appState.enginePanelTargetMode)
            appState.enginePanelTargetMode = nil
        }
        .onChange(of: appState.enginePanelTargetMode) { _, target in
            if let target {
                withAnimation(.easeOut(duration: 0.14)) {
                    syncDraftsFromState(targetOverride: target)
                }
                appState.enginePanelTargetMode = nil
            }
        }
        .onChange(of: appState.isOfficialCloudTrialActive) { _, isOfficial in
            draftMode = isOfficial ? .official : .custom
        }
        .onChange(of: appState.llmConfig.asrProvider) { _, newASR in
            draftASR = newASR
        }
        .onChange(of: appState.llmConfig.selectedProvider) { _, newLLM in
            draftLLM = newLLM
        }
        .onDisappear {
            cooldownTimer?.invalidate()
            cooldownTimer = nil
        }
    }

    // MARK: - Header & Conditional 1-Line Recommendation Bar

    private var headerSection: some View {
        let status = dualEngineStatusPill

        return HStack(alignment: .center, spacing: 12) {
            Text("语音/文字引擎")
                .font(TZFont.title(24))
                .foregroundStyle(TZTheme.inkPrimary)

            Spacer()

            HStack(spacing: 5.5) {
                Circle()
                    .fill(status.ready ? TZTheme.emerald : TZTheme.amber)
                    .frame(width: 6.5, height: 6.5)
                Text(status.text)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(status.ready ? TZTheme.emerald : TZTheme.amber)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(status.ready ? TZTheme.emeraldSoft : TZTheme.amberSoft)
            .clipShape(Capsule())
        }
    }

    private var compactRecommendationBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 12))
                .foregroundStyle(TZTheme.accent)

            Text("推荐搭配：豆包语音 2.0 + DeepSeek")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(TZTheme.inkPrimary)

            Spacer()

            Button {
                NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
            } label: {
                HStack(spacing: 3) {
                    Text("配置教程")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(TZTheme.accent)
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    guideDismissed = true
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(TZTheme.inkMuted)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9.5)
        .background(TZTheme.accentSoft.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(TZTheme.accent.opacity(0.22), lineWidth: 0.9)
        )
    }

    // MARK: - Block 1: 默认引擎 (Symmetrical Mode + Dropdowns + Confirm Footer)

    private var masterEngineSection: some View {
        TZGroupedSection(title: "默认引擎") {
            Text("全局生效")
                .font(.system(size: 11))
                .foregroundStyle(TZTheme.inkMuted)
        } content: {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 10) {
                    engineModeCard(
                        mode: .official,
                        title: "超级 VIP",
                        subtitle: "自研云端 · 免配置",
                        icon: "crown.fill",
                        isActive: appState.isOfficialCloudTrialActive,
                        gradient: [Color(red: 0.44, green: 0.36, blue: 1.0), Color(red: 0.06, green: 0.72, blue: 0.64)]
                    )

                    engineModeCard(
                        mode: .custom,
                        title: "自定义引擎",
                        subtitle: "自选语音与文字大模型",
                        icon: "key.fill",
                        isActive: !appState.isOfficialCloudTrialActive,
                        gradient: [Color(red: 0.14, green: 0.56, blue: 0.96), Color(red: 0.36, green: 0.32, blue: 0.92)]
                    )
                }

                if draftMode == .custom {
                    HStack(spacing: 12) {
                        modelDropdownColumn(
                            label: "语音识别模型",
                            menu: AnyView(
                                Picker("", selection: $draftASR) {
                                    ForEach(ASRProviderOption.allCases) { opt in
                                        Text(asrPickerLabel(opt)).tag(opt)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            )
                        )

                        modelDropdownColumn(
                            label: "文字整理模型",
                            menu: AnyView(
                                Picker("", selection: $draftLLM) {
                                    ForEach(LLMProviderOption.allCases) { opt in
                                        Text(llmPickerLabel(opt)).tag(opt)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            )
                        )
                    }
                    .onChange(of: draftASR) { _, _ in applyEngineError = "" }
                    .onChange(of: draftLLM) { _, _ in applyEngineError = "" }
                } else {
                    officialSummaryStrip
                }

                TZHairline()

                HStack(spacing: 10) {
                    if isApplyingEngineChange {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("校验切换中…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(TZTheme.inkSecondary)
                        }
                    } else if !applyEngineError.isEmpty {
                        Text(applyEngineError)
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.crimson)
                            .lineLimit(2)
                    } else if hasPendingChanges {
                        Text("待确认生效")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.amber)
                    } else {
                        Text("已生效")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkMuted)
                    }

                    Spacer()

                    if hasPendingChanges && !isApplyingEngineChange {
                        Button("取消") {
                            resetDraftsToActive()
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                    }

                    Button(isApplyingEngineChange ? "切换中…" : "确认使用") {
                        confirmEngineSelection()
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    .disabled(!hasPendingChanges || isApplyingEngineChange)
                }
            }
            .padding(14)
        }
    }

    private func engineModeCard(
        mode: EnginePanelMode,
        title: String,
        subtitle: String,
        icon: String,
        isActive: Bool,
        gradient: [Color]
    ) -> some View {
        let isSelected = (draftMode == mode)
        let isDarkUI = (scheme == .dark)

        return Button {
            applyEngineError = ""
            withAnimation(.easeOut(duration: 0.14)) {
                draftMode = mode
            }
        } label: {
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .shadow(color: gradient[0].opacity(isSelected || isActive ? 0.28 : 0.12), radius: 4, y: 1.5)
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isActive {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(TZTheme.emerald)
                            .frame(width: 5.5, height: 5.5)
                        Text("生效中")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(TZTheme.emerald)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(TZTheme.emeraldSoft)
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected
                    ? (isDarkUI ? Color(red: 0.15, green: 0.15, blue: 0.26) : Color(red: 0.955, green: 0.950, blue: 1.000))
                    : TZTheme.recessedWell.opacity(0.55)
            )
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? TZTheme.accent.opacity(0.80)
                            : (isActive ? TZTheme.emerald.opacity(0.45) : TZTheme.cardBorder),
                        lineWidth: isSelected ? 1.4 : 0.9
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func modelDropdownColumn(label: String, menu: AnyView) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(TZTheme.inkSecondary)

            menu
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TZTheme.recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                        .strokeBorder(TZTheme.hairline, lineWidth: 0.9)
                )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var officialSummaryStrip: some View {
        if let user = appState.cloudUser {
            let trial = user.effectiveTrial
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(trial.isUsable ? (trial.isLow ? TZTheme.amber : TZTheme.emerald) : TZTheme.inkMuted)
                        .frame(width: 6.5, height: 6.5)
                    Text(user.email)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .lineLimit(1)
                }

                if trial.isUsable {
                    Text("剩余 \(trial.remainingPercent)% · 剩 \(trial.daysRemaining ?? 0) 天")
                        .font(TZFont.mono(11, weight: .medium))
                        .foregroundStyle(trial.isLow ? TZTheme.amber : TZTheme.inkSecondary)

                    ProgressView(value: Double(trial.remainingPercent) / 100.0)
                        .tint(trial.isLow ? TZTheme.amber : TZTheme.accent)
                        .frame(maxWidth: 140)
                } else {
                    Text(trial.isExpired ? "体验期已满" : "体验额度已用完")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.amber)
                }

                Spacer()

                Button("详情") {
                    activeSheet = .officialVIP
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(TZTheme.recessedWell.opacity(0.60))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        } else {
            HStack(spacing: 10) {
                Text("邮箱验证免费领取 1 个月自研云端引擎")
                    .font(.system(size: 12))
                    .foregroundStyle(TZTheme.inkSecondary)
                Spacer()
                Button("去登录") {
                    activeSheet = .officialVIP
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(TZTheme.recessedWell.opacity(0.60))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    // MARK: - Block 2: 语音识别服务商 (2-Column Minimalist Cards)

    private var asrProvidersSection: some View {
        let vipActive = appState.isOfficialCloudTrialActive
        let vipReady = (appState.cloudUser?.effectiveTrial.isUsable == true)
        let vipStatus: String = {
            if vipActive, let rem = appState.cloudUser?.effectiveTrial.remainingPercent {
                return "生效中 · 剩余 \(rem)%"
            }
            if let user = appState.cloudUser {
                return user.effectiveTrial.isUsable ? "已登录 · 点击管理" : "额度已结束"
            }
            return "登录领 1 个月免费"
        }()

        let volcActive = !vipActive && appState.llmConfig.asrProvider == .volcSeedASR
        let volcConfigured = isASRConfigured(.volcSeedASR)
        let volcStatus: String = volcActive
            ? "生效中"
            : (volcConfigured ? "已配置" : "点击配置")

        let openaiActive = !vipActive && appState.llmConfig.asrProvider == .openAIWhisper
        let openaiConfigured = isASRConfigured(.openAIWhisper)
        let openaiName = appState.isGroqASRSelected ? "Groq Whisper" : "OpenAI Whisper"
        let openaiStatus: String = openaiActive
            ? "生效中 · \(openaiName)"
            : (openaiConfigured ? "已配置 · \(openaiName)" : "点击配置")

        let localActive = !vipActive && appState.llmConfig.asrProvider == .localSenseVoice
        let localStatus: String = {
            if appState.isDownloadingOfflineModel {
                return String(format: "下载中 %.0f%%", appState.offlineDownloadProgress * 100)
            }
            if localActive { return "生效中 · 886MB" }
            return appState.senseVoiceLoaded ? "已就绪 · 886MB" : "点击下载 · 永久免费"
        }()

        return VStack(alignment: .leading, spacing: 9) {
            Text("语音识别服务商")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(TZTheme.inkPrimary)

            LazyVGrid(columns: gridColumns, spacing: 10) {
                providerCard(
                    title: "TypeZero 超级 VIP",
                    badge: "自研",
                    badgeAccent: true,
                    statusText: vipStatus,
                    isReady: vipReady,
                    isActive: vipActive,
                    icon: "crown.fill",
                    gradient: [Color(red: 0.44, green: 0.36, blue: 1.0), Color(red: 0.06, green: 0.72, blue: 0.64)]
                ) {
                    activeSheet = .officialVIP
                }

                providerCard(
                    title: "豆包语音 2.0",
                    badge: "推荐",
                    badgeAccent: true,
                    statusText: volcStatus,
                    isReady: volcConfigured,
                    isActive: volcActive,
                    icon: "waveform",
                    gradient: [Color(red: 0.44, green: 0.36, blue: 1.0), Color(red: 0.28, green: 0.46, blue: 0.98)]
                ) {
                    activeSheet = .volcASR
                }

                providerCard(
                    title: "OpenAI / Groq",
                    badge: nil,
                    badgeAccent: false,
                    statusText: openaiStatus,
                    isReady: openaiConfigured,
                    isActive: openaiActive,
                    icon: "cloud.fill",
                    gradient: [Color(red: 0.06, green: 0.65, blue: 0.92), Color(red: 0.12, green: 0.44, blue: 0.94)]
                ) {
                    activeSheet = .openAIASR
                }

                providerCard(
                    title: "SenseVoice Small",
                    badge: "本地",
                    badgeAccent: false,
                    statusText: localStatus,
                    isReady: appState.senseVoiceLoaded,
                    isActive: localActive,
                    icon: "cpu.fill",
                    gradient: [Color(red: 0.08, green: 0.72, blue: 0.45), Color(red: 0.04, green: 0.54, blue: 0.34)]
                ) {
                    activeSheet = .localASR
                }
            }
        }
    }

    // MARK: - Block 3: 文字整理服务商 (2-Column Minimalist Cards)

    private var llmProvidersSection: some View {
        let vipActive = appState.isOfficialCloudTrialActive

        return VStack(alignment: .leading, spacing: 9) {
            Text("文字整理服务商")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(TZTheme.inkPrimary)

            LazyVGrid(columns: gridColumns, spacing: 10) {
                ForEach(LLMProviderOption.allCases) { provider in
                    let isActive = !vipActive && appState.llmConfig.selectedProvider == provider
                    let configured = isLLMConfigured(provider)
                    let model = modelName(for: provider)
                    let statusText: String = isActive
                        ? "生效中 · \(model)"
                        : (configured ? "已配置 · \(model)" : "点击配置")
                    let badge: String? = provider == .deepseek ? "推荐" : (provider == .custom ? "本地/兼容" : nil)

                    providerCard(
                        title: provider.shortName,
                        badge: badge,
                        badgeAccent: provider == .deepseek,
                        statusText: statusText,
                        isReady: configured,
                        isActive: isActive,
                        icon: llmProviderIcon(provider),
                        gradient: llmProviderGradient(provider)
                    ) {
                        loadLLMDraft(for: provider)
                        activeSheet = .llm(provider)
                    }
                }
            }
        }
    }

    private func providerCard(
        title: String,
        badge: String?,
        badgeAccent: Bool,
        statusText: String,
        isReady: Bool,
        isActive: Bool,
        icon: String,
        gradient: [Color],
        action: @escaping () -> Void
    ) -> some View {
        let isDarkUI = (scheme == .dark)

        return Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                        Image(systemName: icon)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 24, height: 24)

                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .lineLimit(1)

                    if let badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(badgeAccent ? TZTheme.accent : TZTheme.inkSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(badgeAccent ? TZTheme.accentSoft : TZTheme.recessedWell)
                            .clipShape(Capsule())
                    }

                    Spacer(minLength: 4)

                    let brightGreen = Color(red: 0.07, green: 0.80, blue: 0.44)
                    ZStack {
                        if isActive || isReady {
                            Circle()
                                .fill(brightGreen.opacity(isActive ? 0.28 : 0.22))
                                .frame(width: 16, height: 16)
                            Circle()
                                .fill(brightGreen)
                                .frame(width: 9, height: 9)
                                .shadow(color: brightGreen.opacity(isActive ? 0.65 : 0.48), radius: 4)
                        } else {
                            Circle()
                                .fill(TZTheme.inkMuted.opacity(0.30))
                                .frame(width: 7.5, height: 7.5)
                        }
                    }
                    .frame(width: 16, height: 16)
                }

                HStack(spacing: 4) {
                    Text(statusText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isActive ? TZTheme.emerald : TZTheme.inkMuted)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(TZTheme.inkMuted)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(
                        isDarkUI
                            ? Color.white.opacity(isActive ? 0.08 : 0.045)
                            : Color.white.opacity(isActive ? 0.90 : 0.76)
                    )
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isActive ? TZTheme.emerald.opacity(0.55) : TZTheme.cardBorder,
                        lineWidth: isActive ? 1.2 : 0.9
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Block 4: 识别语言 (Single Clean Row)

    private var speechLocaleSection: some View {
        TZGroupedSection(title: "识别语言") {
            HStack(spacing: 12) {
                Text("说话语种偏好")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)

                Spacer()

                TZSegmentedBar(
                    items: [
                        .init(title: "自动识别", isSelected: appState.llmConfig.speechLocale == "auto") {
                            appState.setSpeechLocale("auto")
                        },
                        .init(title: "锁定中文", isSelected: appState.llmConfig.speechLocale == "zh-CN") {
                            appState.setSpeechLocale("zh-CN")
                        },
                        .init(title: "锁定英文", isSelected: appState.llmConfig.speechLocale == "en-US") {
                            appState.setSpeechLocale("en-US")
                        }
                    ],
                    compact: true
                )
                .frame(width: 280)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
        }
    }

    // MARK: - Provider Modal Sheets

    @ViewBuilder
    private func sheetBody(for sheet: EngineConfigSheet) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(sheetTitle(sheet))
                    .font(TZFont.title(18))
                    .foregroundStyle(TZTheme.inkPrimary)

                Spacer()

                Button("完成") {
                    activeSheet = nil
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
            }

            switch sheet {
            case .officialVIP:
                officialVIPSheetContent
            case .volcASR:
                volcASRSheetContent
            case .openAIASR:
                openAIASRSheetContent
            case .localASR:
                localASRSheetContent
            case .llm(let provider):
                llmSheetContent(provider)
            }
        }
        .padding(22)
        .frame(width: 490)
        .background(TZCanvasBackdrop())
    }

    private func sheetTitle(_ sheet: EngineConfigSheet) -> String {
        switch sheet {
        case .officialVIP: return "TypeZero 超级 VIP"
        case .volcASR: return "豆包语音 2.0"
        case .openAIASR: return "OpenAI / Groq 语音识别"
        case .localASR: return "SenseVoice 本地离线"
        case .llm(let p): return p.title
        }
    }

    @ViewBuilder
    private var officialVIPSheetContent: some View {
        if let user = appState.cloudUser {
            let trial = user.effectiveTrial
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(user.email)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        Text(trial.isUsable ? "自研云端语音 + 智能成文双引擎可用" : (trial.isExpired ? "1 个月体验已到期" : "免费体验包已用完"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkSecondary)
                    }
                    Spacer()
                    if let days = trial.daysRemaining, trial.isUsable {
                        Text("剩余 \(days) 天")
                            .font(TZFont.mono(11, weight: .semibold))
                            .foregroundStyle(TZTheme.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(TZTheme.accentSoft)
                            .clipShape(Capsule())
                    }
                }

                if trial.isUsable {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("免费体验包剩余")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(TZTheme.inkSecondary)
                            Spacer()
                            Text("\(trial.remainingPercent)%")
                                .font(TZFont.metric(18))
                                .foregroundStyle(trial.isLow ? TZTheme.amber : TZTheme.emerald)
                        }
                        ProgressView(value: Double(trial.remainingPercent) / 100.0)
                            .tint(trial.isLow ? TZTheme.amber : TZTheme.accent)
                        HStack(spacing: 16) {
                            Label(
                                String(format: "语音 %.1f / %d 分钟", trial.asrUsedMinutes, trial.asrQuotaMinutes),
                                systemImage: "mic.fill"
                            )
                            Label(
                                "成文 \(trial.llmUsedCount) / \(trial.llmQuotaCount) 次",
                                systemImage: "sparkles"
                            )
                        }
                        .font(TZFont.mono(11))
                        .foregroundStyle(TZTheme.inkMuted)
                    }
                    .padding(12)
                    .background(TZTheme.recessedWell.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                HStack(spacing: 8) {
                    Button("刷新") {
                        Task { await appState.refreshCloudAccount() }
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))

                    Spacer()

                    if trial.isUsable && !appState.llmConfig.useOfficialCloudTrial {
                        Button("立即启用") {
                            appState.setUseOfficialCloudTrial(true)
                            draftMode = .official
                            activeSheet = nil
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    }
                }

                if justClaimedTrial {
                    TZInlineFeedbackBanner(message: "1 个月 TypeZero 自研云端引擎已免费激活。")
                }
            }
            .padding(14)
            .tzElevatedCard(cornerRadius: 12)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("邮箱登录，免费领取 1 个月自研云端引擎")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)

                if !appState.cloudCodeSent {
                    HStack(spacing: 8) {
                        TextField("输入常用邮箱", text: $appState.cloudEmailInput)
                            .tzRecessedInput()
                            .onSubmit { triggerSendCode() }
                        Button(appState.isCloudAuthBusy ? "发送中…" : "获取验证码") {
                            triggerSendCode()
                        }
                        .buttonStyle(TZPrimaryButtonStyle(compact: false, capsule: false))
                        .disabled(appState.isCloudAuthBusy)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text("6 位验证码已发送至 \(appState.cloudEmailInput)")
                                .font(.system(size: 12))
                                .foregroundStyle(TZTheme.inkSecondary)
                            Spacer()
                            Button("换邮箱") {
                                appState.cloudCodeSent = false
                                appState.cloudCodeInput = ""
                            }
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkMuted)
                            .buttonStyle(.plain)

                            Button(resendCooldown > 0 ? "\(resendCooldown)s" : "重发") {
                                triggerSendCode()
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(resendCooldown > 0 ? TZTheme.inkMuted : TZTheme.accent)
                            .buttonStyle(.plain)
                            .disabled(resendCooldown > 0 || appState.isCloudAuthBusy)
                        }

                        HStack(spacing: 8) {
                            TextField("输入 6 位验证码", text: $appState.cloudCodeInput)
                                .tzRecessedInput()
                                .font(TZFont.mono(14, weight: .bold))
                                .frame(maxWidth: 200)
                                .onSubmit { triggerVerifyCode() }
                            Button(appState.isCloudAuthBusy ? "激活中…" : "验证领取") {
                                triggerVerifyCode()
                            }
                            .buttonStyle(TZAccentButtonStyle(compact: false, capsule: false))
                            .disabled(appState.isCloudAuthBusy)
                        }
                    }
                }

                if !appState.cloudAuthMessage.isEmpty {
                    TZInlineFeedbackBanner(message: appState.cloudAuthMessage)
                }
            }
            .padding(14)
            .tzElevatedCard(cornerRadius: 12)
        }
    }

    private var volcASRSheetContent: some View {
        let isActivating = (appState.activatingASRProvider == .volcSeedASR)
        let isActive = !appState.isOfficialCloudTrialActive && (appState.llmConfig.asrProvider == .volcSeedASR)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("火山豆包流式语音 2.0")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Spacer()
                Button {
                    NSWorkspace.shared.open(CloudAuthClient.doubaoGuideURL)
                } label: {
                    HStack(spacing: 3) {
                        Text("开通教程")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.accent)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                Text("API Key")
                    .font(TZFont.mono(11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                SecureField("粘贴火山豆包语音 API Key", text: $appState.volcSpeechKeyInput)
                    .tzRecessedInput(compact: true)
                    .onSubmit { appState.saveVolcSpeechAPIKey() }
            }

            HStack(spacing: 8) {
                Button("保存") { appState.saveVolcSpeechAPIKey() }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                Button(appState.isProbingSeedASR ? "测速中…" : "⚡ 测速") {
                    Task { await appState.runSeedASRProbe() }
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                .disabled(appState.isProbingSeedASR || appState.activatingASRProvider != nil)

                Spacer()

                if !isActive {
                    Button(isActivating ? "校验中…" : "校验并启用") {
                        Task {
                            if await appState.activateASRProvider(.volcSeedASR) {
                                draftMode = .custom
                                draftASR = .volcSeedASR
                                if appState.llmConfig.useOfficialCloudTrial {
                                    appState.setUseOfficialCloudTrial(false)
                                }
                            }
                        }
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    .disabled(appState.activatingASRProvider != nil)
                }
            }

            if showVoucherDrawer || appState.hasDoubaoVoucher {
                TZVoucherDrawerView(appState: appState) {
                    withAnimation(.easeOut(duration: 0.14)) { showVoucherDrawer = false }
                }
            } else {
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { showVoucherDrawer = true }
                } label: {
                    HStack(spacing: 4) {
                        Text("使用兑换码")
                        Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .semibold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                }
                .buttonStyle(.plain)
            }

            if let err = appState.asrActivationErrors[.volcSeedASR], !err.isEmpty {
                TZInlineFeedbackBanner(message: err, isWarning: true)
            } else if !appState.lastSeedASRProbeSummary.isEmpty {
                TZInlineFeedbackBanner(message: appState.lastSeedASRProbeSummary)
            }
        }
        .padding(14)
        .tzElevatedCard(cornerRadius: 12)
    }

    private var openAIASRSheetContent: some View {
        let isActivating = (appState.activatingASRProvider == .openAIWhisper)
        let isActive = !appState.isOfficialCloudTrialActive && (appState.llmConfig.asrProvider == .openAIWhisper)

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Text("预设")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                presetChip("OpenAI 实时流式", active: !appState.isGroqASRSelected && appState.llmConfig.openAIASRModel == OpenAITranscriptionClient.defaultLiveModel) {
                    appState.applyOpenAIASRPreset(baseURL: "https://api.openai.com/v1", model: OpenAITranscriptionClient.defaultLiveModel)
                }
                presetChip("OpenAI 高精", active: !appState.isGroqASRSelected && appState.llmConfig.openAIASRModel == OpenAITranscriptionClient.defaultFileModel) {
                    appState.applyOpenAIASRPreset(baseURL: "https://api.openai.com/v1", model: OpenAITranscriptionClient.defaultFileModel)
                }
                presetChip("Groq Turbo", active: appState.isGroqASRSelected) {
                    appState.applyOpenAIASRPreset(baseURL: "https://api.groq.com/openai/v1", model: "whisper-large-v3-turbo")
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Text("接口")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                TextField("https://api.openai.com/v1", text: $appState.llmConfig.openAIASRBaseURL)
                    .tzRecessedInput(compact: true)
                TextField("模型 ID", text: $appState.llmConfig.openAIASRModel)
                    .tzRecessedInput(compact: true)
                    .frame(width: 170)
            }

            HStack(spacing: 8) {
                Text("API Key")
                    .font(TZFont.mono(11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                SecureField(
                    appState.isOpenAIASRReusingLLMKey ? "已复用 OpenAI 密钥（可留空）" : "粘贴 OpenAI / Groq API Key",
                    text: $appState.openAIASRKeyInput
                )
                .tzRecessedInput(compact: true)
                .onSubmit { appState.saveOpenAIASRConfig() }
            }

            HStack(spacing: 8) {
                Button("保存") { appState.saveOpenAIASRConfig() }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                Button(appState.isProbingOpenAIASR ? "测速中…" : "⚡ 测速") {
                    Task { await appState.runOpenAIASRProbe() }
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                .disabled(appState.isProbingOpenAIASR || appState.activatingASRProvider != nil)

                Spacer()

                if !isActive {
                    Button(isActivating ? "校验中…" : "校验并启用") {
                        Task {
                            if await appState.activateASRProvider(.openAIWhisper) {
                                draftMode = .custom
                                draftASR = .openAIWhisper
                                if appState.llmConfig.useOfficialCloudTrial {
                                    appState.setUseOfficialCloudTrial(false)
                                }
                            }
                        }
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    .disabled(appState.activatingASRProvider != nil)
                }
            }

            if let err = appState.asrActivationErrors[.openAIWhisper], !err.isEmpty {
                TZInlineFeedbackBanner(message: err, isWarning: true)
            } else if !appState.lastOpenAIASRProbeSummary.isEmpty {
                TZInlineFeedbackBanner(message: appState.lastOpenAIASRProbeSummary)
            }
        }
        .padding(14)
        .tzElevatedCard(cornerRadius: 12)
    }

    private var localASRSheetContent: some View {
        let isActivating = (appState.activatingASRProvider == .localSenseVoice)
        let isActive = !appState.isOfficialCloudTrialActive && (appState.llmConfig.asrProvider == .localSenseVoice)

        return VStack(alignment: .leading, spacing: 12) {
            if appState.isDownloadingOfflineModel {
                HStack(spacing: 10) {
                    ProgressView(value: appState.offlineDownloadProgress).tint(TZTheme.accent)
                    Text(appState.offlineDownloadStatusText)
                        .font(TZFont.mono(11))
                        .foregroundStyle(TZTheme.accent)
                        .lineLimit(1)
                    Button("取消") { appState.cancelOfflineModelDownload() }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, destructive: true))
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(appState.senseVoiceFullFP32 ? "886MB SenseVoice FP32 模型已就绪" : "下载 886MB 本机离线语音模型")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text("音频仅留在本机内存处理，兼作云端断网热备。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                }

                HStack(spacing: 8) {
                    if !appState.senseVoiceFullFP32 {
                        Button("下载离线模型") { appState.startOfflineModelDownload() }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                    }
                    Spacer()
                    if !isActive {
                        Button(isActivating ? "切换中…" : "立即启用") {
                            Task {
                                if await appState.activateASRProvider(.localSenseVoice) {
                                    draftMode = .custom
                                    draftASR = .localSenseVoice
                                    if appState.llmConfig.useOfficialCloudTrial {
                                        appState.setUseOfficialCloudTrial(false)
                                    }
                                }
                            }
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                        .disabled(appState.activatingASRProvider != nil)
                    }
                }
            }

            if let err = appState.asrActivationErrors[.localSenseVoice], !err.isEmpty {
                TZInlineFeedbackBanner(message: err, isWarning: true)
            }
        }
        .padding(14)
        .tzElevatedCard(cornerRadius: 12)
    }

    private func llmSheetContent(_ provider: LLMProviderOption) -> some View {
        let isActive = !appState.isOfficialCloudTrialActive && (appState.llmConfig.selectedProvider == provider)
        let isActivating = (appState.activatingLLMProvider == provider)
        let activationError = appState.llmActivationErrors[provider]
        let benchmarkSummary = appState.llmProviderBenchmarkSummaries[provider]
            ?? (isActive ? appState.lastBenchmarkSummary : "")

        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(provider.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .lineLimit(2)
                Spacer()
                if provider == .deepseek {
                    Button {
                        NSWorkspace.shared.open(CloudAuthClient.deepseekGuideURL)
                    } label: {
                        HStack(spacing: 3) {
                            Text("开通教程")
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if provider == .custom {
                HStack(spacing: 8) {
                    Text("接口")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .frame(width: 56, alignment: .leading)
                    TextField("https://api.siliconflow.cn/v1", text: $draftLLMBaseURL)
                        .tzRecessedInput(compact: true)
                    TextField("模型 ID", text: $draftLLMModel)
                        .tzRecessedInput(compact: true)
                        .frame(width: 170)
                }
            } else {
                HStack(spacing: 8) {
                    Text("模型")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .frame(width: 56, alignment: .leading)
                    TextField("模型 ID", text: $draftLLMModel)
                        .tzRecessedInput(compact: true)
                }
            }

            HStack(spacing: 8) {
                Text("API Key")
                    .font(TZFont.mono(11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                SecureField(
                    provider == .custom ? "API Key（本地 Ollama 可留空）" : "粘贴 \(provider.shortName) API Key",
                    text: $draftLLMKey
                )
                .tzRecessedInput(compact: true)
                .onSubmit { saveCurrentLLMDraft(for: provider) }
            }

            HStack(spacing: 8) {
                Button("保存") { saveCurrentLLMDraft(for: provider) }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))

                Button(appState.isBenchmarkingLLM ? "测速中…" : "⚡ 测速") {
                    Task {
                        await appState.runLLMProviderBenchmark(
                            provider: provider,
                            baseURL: draftLLMBaseURL,
                            modelName: draftLLMModel,
                            apiKey: draftLLMKey
                        )
                    }
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                .disabled(appState.isBenchmarkingLLM || appState.activatingLLMProvider != nil)

                Spacer()

                if !isActive {
                    Button(isActivating ? "校验中…" : "校验并启用") {
                        Task {
                            if await appState.activateLLMProvider(
                                provider,
                                baseURL: draftLLMBaseURL,
                                modelName: draftLLMModel,
                                apiKey: draftLLMKey
                            ) {
                                draftMode = .custom
                                draftLLM = provider
                                if appState.llmConfig.useOfficialCloudTrial {
                                    appState.setUseOfficialCloudTrial(false)
                                }
                            }
                        }
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    .disabled(appState.activatingLLMProvider != nil)
                }
            }

            if let err = activationError, !err.isEmpty {
                TZInlineFeedbackBanner(message: err, isWarning: true)
            } else if !benchmarkSummary.isEmpty {
                TZInlineFeedbackBanner(message: benchmarkSummary)
            }
        }
        .padding(14)
        .tzElevatedCard(cornerRadius: 12)
    }

    // MARK: - Actions & Helpers

    private func syncDraftsFromState(targetOverride: EnginePanelMode? = nil) {
        if let targetOverride {
            draftMode = targetOverride
        } else if appState.isOfficialCloudTrialActive {
            draftMode = .official
        } else if appState.hasPersonalBYOKASRReady
                    || (appState.llmConfig.asrProvider == .localSenseVoice && appState.senseVoiceLoaded)
                    || appState.isCloudTrialEnded {
            draftMode = .custom
        } else {
            draftMode = .official
        }
        draftASR = appState.llmConfig.asrProvider
        draftLLM = appState.llmConfig.selectedProvider
        applyEngineError = ""
    }

    private func resetDraftsToActive() {
        applyEngineError = ""
        withAnimation(.easeOut(duration: 0.14)) {
            draftMode = appState.isOfficialCloudTrialActive ? .official : .custom
            draftASR = appState.llmConfig.asrProvider
            draftLLM = appState.llmConfig.selectedProvider
        }
    }

    private func confirmEngineSelection() {
        applyEngineError = ""
        if draftMode == .official {
            if let user = appState.cloudUser, user.effectiveTrial.isUsable {
                appState.setUseOfficialCloudTrial(true)
            } else {
                activeSheet = .officialVIP
            }
            return
        }

        let targetASR = draftASR
        let targetLLM = draftLLM

        if !isASRConfigured(targetASR) {
            applyEngineError = "请先配置「\(asrShortTitle(targetASR))」后再确认启用"
            activeSheet = asrSheet(for: targetASR)
            return
        }

        if appState.llmConfig.formattingStyle != .verbatimLocal && !isLLMConfigured(targetLLM) {
            applyEngineError = "请先配置「\(targetLLM.shortName)」API Key 后再确认启用"
            loadLLMDraft(for: targetLLM)
            activeSheet = .llm(targetLLM)
            return
        }

        isApplyingEngineChange = true
        let switchingFromOfficial = appState.isOfficialCloudTrialActive
        let needASR = switchingFromOfficial || (targetASR != appState.llmConfig.asrProvider)
        let needLLM = (appState.llmConfig.formattingStyle != .verbatimLocal)
            && (switchingFromOfficial || targetLLM != appState.llmConfig.selectedProvider)

        Task {
            if needASR {
                let ok = await appState.activateASRProvider(targetASR)
                if !ok {
                    await MainActor.run {
                        applyEngineError = appState.asrActivationErrors[targetASR] ?? "语音引擎校验未通过"
                        isApplyingEngineChange = false
                    }
                    return
                }
            }

            if needLLM {
                let savedKey = KeychainHelper.loadAPIKey(for: targetLLM)
                let savedURL = (targetLLM == .custom && !appState.llmConfig.customBaseURL.isEmpty)
                    ? appState.llmConfig.customBaseURL
                    : targetLLM.defaultBaseURL
                let savedModel = (appState.llmConfig.selectedProvider == targetLLM)
                    ? appState.llmConfig.modelName
                    : (appState.llmConfig.providerModels[targetLLM.rawValue] ?? targetLLM.defaultModelName)
                let ok = await appState.activateLLMProvider(
                    targetLLM,
                    baseURL: savedURL,
                    modelName: savedModel,
                    apiKey: savedKey
                )
                if !ok {
                    await MainActor.run {
                        applyEngineError = appState.llmActivationErrors[targetLLM] ?? "文字整理模型校验未通过"
                        isApplyingEngineChange = false
                    }
                    return
                }
            }

            await MainActor.run {
                if appState.llmConfig.useOfficialCloudTrial {
                    appState.setUseOfficialCloudTrial(false)
                }
                draftMode = .custom
                draftASR = appState.llmConfig.asrProvider
                draftLLM = appState.llmConfig.selectedProvider
                isApplyingEngineChange = false
            }
        }
    }

    private func isASRConfigured(_ provider: ASRProviderOption) -> Bool {
        switch provider {
        case .volcSeedASR:
            return appState.hasOwnVolcSpeechKey
                || (appState.hasDoubaoVoucher && !appState.isDoubaoVoucherExhaustedOrRevoked)
        case .openAIWhisper:
            return appState.hasEffectiveOpenAIASRKey
        case .localSenseVoice:
            return appState.senseVoiceLoaded
        }
    }

    private func isLLMConfigured(_ provider: LLMProviderOption) -> Bool {
        let hasKey = appState.savedProviderKeyFlags[provider] ?? false
        let isLocalCustom = (provider == .custom) && PolishEngine.isKeylessLocalEndpoint(appState.llmConfig.customBaseURL)
        return hasKey || isLocalCustom
    }

    private func modelName(for provider: LLMProviderOption) -> String {
        if appState.llmConfig.selectedProvider == provider {
            return appState.llmConfig.modelName
        }
        return appState.llmConfig.providerModels[provider.rawValue] ?? provider.defaultModelName
    }

    private func asrShortTitle(_ provider: ASRProviderOption) -> String {
        switch provider {
        case .volcSeedASR: return "豆包语音 2.0"
        case .openAIWhisper: return "OpenAI / Groq"
        case .localSenseVoice: return "SenseVoice 本地离线"
        }
    }

    private func asrPickerLabel(_ provider: ASRProviderOption) -> String {
        let base = asrShortTitle(provider)
        return isASRConfigured(provider) ? base : "\(base)（未配置）"
    }

    private func llmPickerLabel(_ provider: LLMProviderOption) -> String {
        let base = "\(provider.shortName) · \(modelName(for: provider))"
        return isLLMConfigured(provider) ? base : "\(provider.shortName)（未配置）"
    }

    private func asrSheet(for provider: ASRProviderOption) -> EngineConfigSheet {
        switch provider {
        case .volcSeedASR: return .volcASR
        case .openAIWhisper: return .openAIASR
        case .localSenseVoice: return .localASR
        }
    }

    private func llmProviderIcon(_ provider: LLMProviderOption) -> String {
        switch provider {
        case .deepseek: return "sparkles"
        case .volcengine: return "flame.fill"
        case .dashscope: return "cloud.fill"
        case .openai: return "bolt.fill"
        case .gemini: return "diamond.fill"
        case .anthropic: return "aqi.medium"
        case .custom: return "server.rack"
        }
    }

    private func llmProviderGradient(_ provider: LLMProviderOption) -> [Color] {
        switch provider {
        case .deepseek: return [Color(red: 0.30, green: 0.42, blue: 0.98), Color(red: 0.46, green: 0.34, blue: 0.96)]
        case .volcengine: return [Color(red: 0.96, green: 0.44, blue: 0.24), Color(red: 0.88, green: 0.28, blue: 0.36)]
        case .dashscope: return [Color(red: 0.98, green: 0.56, blue: 0.16), Color(red: 0.92, green: 0.38, blue: 0.18)]
        case .openai: return [Color(red: 0.08, green: 0.68, blue: 0.54), Color(red: 0.06, green: 0.52, blue: 0.44)]
        case .gemini: return [Color(red: 0.16, green: 0.56, blue: 0.96), Color(red: 0.48, green: 0.36, blue: 0.98)]
        case .anthropic: return [Color(red: 0.80, green: 0.46, blue: 0.28), Color(red: 0.66, green: 0.34, blue: 0.24)]
        case .custom: return [Color(red: 0.38, green: 0.44, blue: 0.54), Color(red: 0.26, green: 0.30, blue: 0.38)]
        }
    }

    private func presetChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? TZTheme.accent : TZTheme.inkSecondary)
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4.5)
                .background(active ? TZTheme.accentSoft : TZTheme.recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(active ? TZTheme.accent.opacity(0.45) : TZTheme.cardBorder, lineWidth: 0.9))
        }
        .buttonStyle(.plain)
    }

    private func loadLLMDraft(for provider: LLMProviderOption) {
        draftLLMKey = KeychainHelper.loadAPIKey(for: provider)
        if appState.llmConfig.selectedProvider == provider {
            draftLLMModel = appState.llmConfig.modelName
            draftLLMBaseURL = appState.llmConfig.baseURL
        } else {
            draftLLMModel = appState.llmConfig.providerModels[provider.rawValue] ?? provider.defaultModelName
            draftLLMBaseURL = (provider == .custom && !appState.llmConfig.customBaseURL.isEmpty)
                ? appState.llmConfig.customBaseURL
                : provider.defaultBaseURL
        }
    }

    private func saveCurrentLLMDraft(for provider: LLMProviderOption) {
        appState.saveLLMProviderDraft(
            provider: provider,
            baseURL: draftLLMBaseURL,
            modelName: draftLLMModel,
            apiKey: draftLLMKey
        )
    }

    private func triggerSendCode() {
        Task {
            await appState.sendCloudEmailCode()
            if appState.cloudCodeSent {
                startCooldown()
            }
        }
    }

    private func triggerVerifyCode() {
        Task {
            await appState.verifyCloudEmailCode()
            if appState.cloudUser != nil {
                justClaimedTrial = true
                draftMode = .official
            }
        }
    }

    private func startCooldown() {
        cooldownTimer?.invalidate()
        resendCooldown = 60
        cooldownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
            Task { @MainActor in
                if resendCooldown > 1 {
                    resendCooldown -= 1
                } else {
                    resendCooldown = 0
                    timer.invalidate()
                }
            }
        }
    }
}

// MARK: - Shared Doubao Voucher Redemption Drawer

struct TZVoucherDrawerView: View {
    @ObservedObject var appState: AppState
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("朋友兑换码（优先消耗赠送时长，用完自动切回自有 Key）")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                Spacer()
                if !appState.hasDoubaoVoucher, let onDismiss {
                    Button("收起") {
                        onDismiss()
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(TZTheme.inkMuted)
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                TextField("粘贴兑换码，如 TZ-XXXX-XXXX", text: $appState.doubaoVoucherInput)
                    .tzRecessedInput(compact: true)
                    .font(TZFont.mono(12))
                    .onSubmit { Task { await appState.saveDoubaoVoucherCode() } }
                Button("兑换激活") { Task { await appState.saveDoubaoVoucherCode() } }
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: false))
                if appState.hasDoubaoVoucher {
                    Button("移除") {
                        appState.clearDoubaoVoucherCode()
                        onDismiss?()
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                }
            }

            if let vp = appState.voucherProfile, appState.hasDoubaoVoucher {
                let pct = vp.quotaMinutes > 0 ? min(1.0, vp.usedMinutes / vp.quotaMinutes) : 1.0
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(String(format: "%@ · 剩 %.1f / %.0f 分钟", vp.code, vp.remainingMinutes, vp.quotaMinutes))
                            .font(TZFont.mono(11, weight: .semibold))
                            .foregroundStyle((vp.exhausted || vp.revoked) ? TZTheme.crimson : TZTheme.inkPrimary)
                        Spacer()
                        Button("刷新") {
                            Task { await appState.refreshVoucherStatusIfApplicable(notifyUserOnLowOrExhausted: true) }
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                    }
                    ProgressView(value: pct)
                        .tint((vp.exhausted || vp.revoked) ? TZTheme.crimson : TZTheme.accent)
                }
            }
        }
        .padding(11)
        .background(TZTheme.accentSoft.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(TZTheme.accent.opacity(0.24), lineWidth: 1))
    }
}
