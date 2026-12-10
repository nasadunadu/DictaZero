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
    @State private var justClaimedTrial: Bool = false
    @State private var resendCooldown: Int = 0
    @State private var cooldownTimer: Timer? = nil

    // Apply for Official VIP Redeem Code form state
    @State private var applyUseCase: String = ""
    @State private var applyOccupation: String = ""
    @State private var applyReason: String = ""
    @State private var applyContact: String = ""
    @State private var isSubmittingApplication: Bool = false
    @State private var applyFeedback: String = ""
    @State private var applyFeedbackIsError: Bool = false
    @State private var applySubmitted: Bool = false
    @State private var applySubmittedContact: String = ""

    private enum EngineConfigSheet: Identifiable {
        case officialVIP
        case applyVipCode
        case volcASR
        case openAIASR
        case localASR
        case llm(LLMProviderOption)

        var id: String {
            switch self {
            case .officialVIP: return "officialVIP"
            case .applyVipCode: return "applyVipCode"
            case .volcASR: return "volcASR"
            case .openAIASR: return "openAIASR"
            case .localASR: return "localASR"
            case .llm(let p): return "llm_\(p.rawValue)"
            }
        }
    }

    // MARK: - Pure Testable Helpers

    nonisolated static func quotaUsageProgress(usedPercent: Int, isExhausted: Bool) -> Double {
        if isExhausted { return 1.0 }
        return max(0.0, min(1.0, Double(usedPercent) / 100.0))
    }

    nonisolated static func resolvedVipApplicationRecipient(
        contact: String,
        accountEmail: String?,
        isGuestAccount: Bool
    ) -> String {
        let trimmedContact = contact.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedContact.isEmpty { return trimmedContact }
        guard !isGuestAccount, let email = accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else {
            return ""
        }
        return email
    }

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

    private var hasPersonalASRConfigured: Bool {
        appState.hasPersonalBYOKASRReady || appState.senseVoiceLoaded
    }

    private var hasPersonalLLMConfigured: Bool {
        LLMProviderOption.allCases.contains { isLLMConfigured($0) }
    }

    private var dualEngineStatusPill: (text: String, ready: Bool) {
        if appState.isOfficialCloudTrialActive {
            return (L10n.t("sidebar.badge.superVIP"), true)
        }
        guard appState.hasAnyEngineReady else {
            return (L10n.t("sidebar.enginePill.setup"), false)
        }
        let asr: String = {
            switch appState.llmConfig.asrProvider {
            case .volcSeedASR: return L10n.t("asr.volcSeedASR.pill")
            case .openAIWhisper: return appState.isGroqASRSelected ? "Groq" : "OpenAI"
            case .localSenseVoice: return L10n.t("sidebar.enginePill.offline")
            }
        }()
        if appState.llmConfig.formattingStyle == .verbatimLocal {
            return ("\(asr) · \(L10n.t("engines.status.verbatim"))", true)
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

            if draftMode == .custom && Self.shouldShowRecommendationGuide(
                hasPersonalASR: hasPersonalASRConfigured,
                hasPersonalLLM: hasPersonalLLMConfigured,
                dismissed: guideDismissed
            ) {
                compactRecommendationBar
            }

            masterEngineSection

            if draftMode == .official {
                officialBenefitsBannerSection
            } else {
                asrProvidersSection
                llmProvidersSection
            }
        }
        .sheet(item: $activeSheet, onDismiss: {
            draftASR = appState.llmConfig.asrProvider
            draftLLM = appState.llmConfig.selectedProvider
        }) { sheet in
            sheetBody(for: sheet)
                .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
        }
        .onAppear {
            syncDraftsFromState(targetOverride: appState.enginePanelTargetMode)
            appState.enginePanelTargetMode = nil
            Task { await appState.refreshCloudAccount() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if appState.hasPendingVipApplication {
                Task { await appState.refreshCloudAccount() }
            }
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
            if isOfficial {
                draftMode = .official
            }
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
            Text(L10n.t("engines.title"))
                .font(TZFont.title(24))
                .foregroundStyle(TZTheme.inkPrimary)

            Spacer()

            Button {
                appState.showOnboardingSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "book.pages")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text(L10n.t("engines.action.onboarding"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(TZTheme.inkSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(TZTheme.recessedWell)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)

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

            Text(L10n.t("engines.recommend.banner"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(TZTheme.inkPrimary)

            Spacer()

            Button {
                NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
            } label: {
                HStack(spacing: 3) {
                    Text(L10n.t("engines.recommend.guide"))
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

    // MARK: - Block 1: 默认引擎 (顶部双卡直接互斥切换生效，无冗余底部确认条)

    private var masterEngineSection: some View {
        TZGroupedSection(title: L10n.t("engines.default.title")) {
            Text(L10n.t("engines.default.hint"))
                .font(.system(size: 11))
                .foregroundStyle(TZTheme.inkMuted)
        } content: {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 10) {
                    engineModeCard(
                        mode: .official,
                        title: L10n.t("sidebar.badge.superVIP"),
                        subtitle: L10n.t("engines.mode.official.subtitle"),
                        icon: "crown.fill",
                        isActive: appState.isOfficialCloudTrialActive,
                        gradient: [Color(red: 0.44, green: 0.36, blue: 1.0), Color(red: 0.06, green: 0.72, blue: 0.64)],
                        onActivate: { activateOfficialEngine() }
                    )

                    engineModeCard(
                        mode: .custom,
                        title: L10n.t("engines.mode.custom.title"),
                        subtitle: L10n.t("engines.mode.custom.subtitle"),
                        icon: "key.fill",
                        isActive: !appState.isOfficialCloudTrialActive,
                        gradient: [Color(red: 0.14, green: 0.56, blue: 0.96), Color(red: 0.36, green: 0.32, blue: 0.92)],
                        onActivate: { activateCustomEngine() }
                    )
                }

                if isApplyingEngineChange {
                    HStack(spacing: 7) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.t("engines.apply.verifying"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkSecondary)
                        Spacer()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(TZTheme.recessedWell.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                } else if !applyEngineError.isEmpty {
                    TZInlineFeedbackBanner(message: applyEngineError, isWarning: true)
                }

                if draftMode == .custom {
                    HStack(spacing: 12) {
                        modelDropdownColumn(
                            label: L10n.t("engines.picker.asr"),
                            menu: AnyView(
                                Picker("", selection: $draftASR) {
                                    ForEach(appState.orderedASRProviders) { opt in
                                        Text(asrPickerLabel(opt)).tag(opt)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            )
                        )

                        modelDropdownColumn(
                            label: L10n.t("engines.picker.llm"),
                            menu: AnyView(
                                Picker("", selection: $draftLLM) {
                                    ForEach(appState.orderedLLMProviders) { opt in
                                        Text(llmPickerLabel(opt)).tag(opt)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            )
                        )
                    }
                    .onChange(of: draftASR) { _, newASR in
                        applyEngineError = ""
                        if !appState.isOfficialCloudTrialActive && newASR != appState.llmConfig.asrProvider {
                            activateCustomEngine()
                        }
                    }
                    .onChange(of: draftLLM) { _, newLLM in
                        applyEngineError = ""
                        if !appState.isOfficialCloudTrialActive && newLLM != appState.llmConfig.selectedProvider {
                            activateCustomEngine()
                        }
                    }
                } else {
                    officialCompactPanel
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
        gradient: [Color],
        onActivate: @escaping () -> Void
    ) -> some View {
        let isSelected = (draftMode == mode)
        let isDarkUI = (scheme == .dark)

        return HStack(spacing: 11) {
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
                    Text(L10n.t("engines.status.active"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(TZTheme.emerald)
                }
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4)
                .background(TZTheme.emeraldSoft)
                .clipShape(Capsule())
            } else {
                Button {
                    onActivate()
                } label: {
                    Text(L10n.t("engines.action.activate"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(TZTheme.accentSoft.opacity(isDarkUI ? 0.85 : 0.72))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(TZTheme.accent.opacity(0.32), lineWidth: 0.9)
                        )
                }
                .buttonStyle(.plain)
                .disabled(isApplyingEngineChange)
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
        .onTapGesture {
            applyEngineError = ""
            withAnimation(.easeOut(duration: 0.14)) {
                draftMode = mode
            }
        }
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

    // MARK: - Block 1b: 官方自研单轨面板（未注册两步邮箱注册 / 已登录 4 态额度 + 兑换码 + 申请直达）

    private var officialCompactPanel: some View {
        let isDark = (scheme == .dark)
        let isNearLimit = appState.cloudUser?.effectiveTrial.isNearLimit == true

        return VStack(alignment: .leading, spacing: 11) {
            if let user = appState.cloudUser {
                let trial = user.effectiveTrial
                let isExhausted = !trial.isUsable && trial.isEnded
                let isNeverApplied = !trial.isUsable && !trial.isEnded
                let statusDotColor: Color = {
                    if isNeverApplied { return TZTheme.accent }
                    if isNearLimit { return TZTheme.crimson }
                    if isExhausted { return TZTheme.inkMuted }
                    return TZTheme.emerald
                }()

                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6.5, height: 6.5)

                        Text(user.displayAccountName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .lineLimit(1)

                        if isNeverApplied {
                            Text(L10n.t("engines.vip.notActivated"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(TZTheme.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(TZTheme.accentSoft)
                                .clipShape(Capsule())
                        } else if isNearLimit {
                            Text(L10n.f("engines.vip.nearLimitBadge", trial.usedPercent))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(TZTheme.crimson)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(TZTheme.crimson.opacity(isDark ? 0.22 : 0.12))
                                .clipShape(Capsule())
                        } else if trial.isUsable {
                            let badgeText: String = {
                                if let days = trial.daysRemaining, days > 0 {
                                    return L10n.f("sidebar.vip.daysLeft", days)
                                }
                                return L10n.t("engines.vip.permanentBadge")
                            }()
                            Text(badgeText)
                                .font(TZFont.mono(10, weight: .semibold))
                                .foregroundStyle(TZTheme.emerald)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(TZTheme.emeraldSoft)
                                .clipShape(Capsule())
                        } else {
                            Text(trial.isExpired ? L10n.t("engines.vip.expired") : L10n.t("engines.vip.exhaustedBadge"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(TZTheme.amber)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(TZTheme.amberSoft)
                                .clipShape(Capsule())
                        }

                        Spacer()

                        if !isNeverApplied {
                            Text(
                                isExhausted
                                    ? "100%"
                                    : L10n.f("engines.vip.usedPercent", trial.usedPercent)
                            )
                            .font(TZFont.metric(14))
                            .foregroundStyle(
                                (isNearLimit || isExhausted || trial.usedPercent >= 90)
                                    ? TZTheme.crimson
                                    : (trial.isUsable ? TZTheme.emerald : TZTheme.inkMuted)
                            )
                        }

                        Button {
                            Task { await appState.refreshCloudAccount() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(TZTheme.inkSecondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L10n.t("common.refresh"))

                        if user.isGuestAccount {
                            Button(L10n.t("engines.vip.bindEmailBtn")) {
                                activeSheet = .officialVIP
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                        } else {
                            Button(L10n.t("engines.vip.logout")) {
                                appState.logoutCloudAccount()
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                        }
                    }

                    if !isNeverApplied {
                        ProgressView(value: Self.quotaUsageProgress(usedPercent: trial.usedPercent, isExhausted: isExhausted))
                            .tint((isNearLimit || isExhausted || trial.usedPercent >= 90) ? TZTheme.crimson : (trial.isUsable ? TZTheme.accent : TZTheme.inkMuted))

                        HStack(spacing: 14) {
                            if trial.isMonthlyUnlimited {
                                Label(
                                    L10n.f("engines.vip.monthlyAsrUsed", trial.asrUsedMinutes),
                                    systemImage: "mic.fill"
                                )
                                Label(
                                    L10n.f("engines.vip.monthlyLlmUsed", trial.llmUsedCount),
                                    systemImage: "sparkles"
                                )
                            } else {
                                Label(
                                    L10n.f("engines.vip.asrQuota", trial.asrUsedMinutes, trial.asrQuotaMinutes),
                                    systemImage: "mic.fill"
                                )
                                Label(
                                    L10n.f("engines.vip.llmQuota", trial.llmUsedCount, trial.llmQuotaCount),
                                    systemImage: "sparkles"
                                )
                            }
                            Spacer()
                        }
                        .font(TZFont.mono(10.5))
                        .foregroundStyle(isNearLimit ? TZTheme.crimson : TZTheme.inkMuted)
                    }
                }

                if let notice = appState.vipApplicationNotice {
                    HStack(spacing: 8) {
                        Image(systemName: notice.isApproved ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(notice.isApproved ? TZTheme.emerald : TZTheme.crimson)
                        Text(notice.message)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button {
                            appState.dismissVipApplicationNotice()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(TZTheme.inkMuted)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(notice.isApproved ? TZTheme.emeraldSoft : TZTheme.crimson.opacity(isDark ? 0.20 : 0.09))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                (notice.isApproved ? TZTheme.emerald : TZTheme.crimson).opacity(0.32),
                                lineWidth: 0.9
                            )
                    )
                }

                // Direct Account-Bound Quota Application State Machine (Zero Redeem-Code Friction)
                let latestApp = appState.latestVipApplication
                if user.isGuestAccount {
                    HStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.exclamationmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(TZTheme.amber)
                            .frame(width: 30, height: 30)
                            .background(TZTheme.amberSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.t("engines.vip.registerRequiredTitle"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(TZTheme.inkPrimary)
                            Text(L10n.t("engines.vip.registerRequiredDesc"))
                                .font(.system(size: 11))
                                .foregroundStyle(TZTheme.inkSecondary)
                        }

                        Spacer(minLength: 8)

                        Button(L10n.t("engines.vip.goRegisterBtn")) {
                            activeSheet = .officialVIP
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(TZTheme.amberSoft.opacity(isDark ? 0.5 : 0.85))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TZTheme.amber.opacity(0.32), lineWidth: 0.9)
                    )
                } else if let latestApp, latestApp.isPending {
                    HStack(spacing: 12) {
                        Image(systemName: "clock.badge.checkmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(TZTheme.accent)
                            .frame(width: 30, height: 30)
                            .background(TZTheme.accentSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.t("engines.vip.pendingTitle"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(TZTheme.inkPrimary)
                            Text(L10n.t("engines.vip.pendingDesc"))
                                .font(.system(size: 11))
                                .foregroundStyle(TZTheme.inkSecondary)
                        }

                        Spacer(minLength: 8)

                        Button {
                            Task { await appState.refreshCloudAccount() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(L10n.t("engines.vip.checkStatusBtn"))
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(TZTheme.accentSoft.opacity(isDark ? 0.35 : 0.55))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TZTheme.accent.opacity(0.28), lineWidth: 0.9)
                    )
                } else if let latestApp, latestApp.isRejected, (isNeverApplied || isNearLimit || isExhausted) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(TZTheme.crimson)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("engines.vip.rejectedTitle"))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(TZTheme.inkPrimary)
                                let reasonText = (latestApp.reviewNote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                Text(
                                    reasonText.isEmpty
                                        ? L10n.t("engines.vip.rejectedFallbackDesc")
                                        : L10n.f("engines.vip.rejectedReasonLine", reasonText)
                                )
                                .font(.system(size: 11.5))
                                .foregroundStyle(TZTheme.crimson)
                                .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 8)

                            Button {
                                openApplyVipCodeSheet()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(L10n.t("engines.vip.reapplyAfterRejectBtn"))
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                            }
                            .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(TZTheme.crimson.opacity(isDark ? 0.16 : 0.075))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TZTheme.crimson.opacity(0.32), lineWidth: 0.9)
                    )
                } else if isNeverApplied {
                    HStack(spacing: 12) {
                        Image(systemName: "gift.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(TZTheme.accent)
                            .frame(width: 30, height: 30)
                            .background(TZTheme.accentSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.t("engines.vip.noCodeTitle"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(TZTheme.inkPrimary)
                            Text(L10n.t("engines.vip.noCodeSubtitle"))
                                .font(.system(size: 11))
                                .foregroundStyle(TZTheme.inkSecondary)
                        }

                        Spacer(minLength: 8)

                        Button {
                            openApplyVipCodeSheet()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "gift.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(L10n.t("engines.vip.applyQuotaBtn"))
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        LinearGradient(
                            colors: isDark
                                ? [TZTheme.accent.opacity(0.18), Color(red: 0.08, green: 0.45, blue: 0.42).opacity(0.16)]
                                : [TZTheme.accentSoft.opacity(0.65), Color(red: 0.91, green: 0.98, blue: 0.96)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TZTheme.accent.opacity(0.28), lineWidth: 0.9)
                    )
                } else if isNearLimit {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(TZTheme.crimson)

                        HStack(spacing: 7) {
                            Text(L10n.t("engines.vip.nearLimitTag"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(TZTheme.crimson)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(TZTheme.crimson.opacity(isDark ? 0.24 : 0.13))
                                .clipShape(Capsule())

                            Text(L10n.t("engines.vip.nearLimitDesc"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(TZTheme.inkPrimary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Button {
                            openApplyVipCodeSheet()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "gift.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(L10n.t("engines.vip.reapplyQuotaBtn"))
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                LinearGradient(
                                    colors: [Color(red: 0.94, green: 0.28, blue: 0.34), Color(red: 0.83, green: 0.17, blue: 0.24)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .clipShape(Capsule())
                            .shadow(color: TZTheme.crimson.opacity(0.30), radius: 5, y: 2)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        LinearGradient(
                            colors: isDark
                                ? [TZTheme.crimson.opacity(0.18), TZTheme.accent.opacity(0.14)]
                                : [TZTheme.crimson.opacity(0.10), TZTheme.accent.opacity(0.06)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TZTheme.crimson.opacity(0.38), lineWidth: 1)
                    )
                } else if isExhausted {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(TZTheme.amber)

                        HStack(spacing: 7) {
                            Text(L10n.t("engines.vip.exhaustedBadge"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(TZTheme.amber)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(TZTheme.amberSoft)
                                .clipShape(Capsule())

                            Text(L10n.t("engines.vip.exhaustedDesc"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(TZTheme.inkPrimary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Button {
                            openApplyVipCodeSheet()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "gift.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                Text(L10n.t("engines.vip.reapplyQuotaBtn"))
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        LinearGradient(
                            colors: isDark
                                ? [TZTheme.amber.opacity(0.15), TZTheme.accent.opacity(0.15)]
                                : [TZTheme.amber.opacity(0.085), TZTheme.accent.opacity(0.075)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TZTheme.amber.opacity(0.30), lineWidth: 0.9)
                    )
                }
            } else {
                // Single-track Standard 2-Step Inline Email Registration (No Guest Contradiction, No Redundant Perk Bar)
                VStack(alignment: .leading, spacing: 11) {
                    if !appState.cloudCodeSent {
                        HStack(spacing: 11) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [Color(red: 0.44, green: 0.36, blue: 1.0), Color(red: 0.06, green: 0.72, blue: 0.64)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                Image(systemName: "gift.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 34, height: 34)

                            VStack(alignment: .leading, spacing: 2.5) {
                                Text(L10n.t("engines.vip.registerTitle"))
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(TZTheme.inkPrimary)
                                Text(L10n.t("engines.vip.registerSubtitle"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(TZTheme.inkSecondary)
                            }
                            Spacer()
                        }

                        HStack(spacing: 9) {
                            TextField(L10n.t("engines.vip.emailPlaceholder"), text: $appState.cloudEmailInput)
                                .tzRecessedInput(compact: true)
                                .frame(width: 300)
                                .onSubmit { triggerSendCode() }

                            Button(appState.isCloudAuthBusy ? L10n.t("engines.vip.sending") : L10n.t("engines.vip.registerLoginBtn")) {
                                triggerSendCode()
                            }
                            .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                            .disabled(appState.isCloudAuthBusy)

                            Spacer()
                        }
                    } else {
                        HStack(spacing: 11) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(
                                        LinearGradient(
                                            colors: [Color(red: 0.44, green: 0.36, blue: 1.0), Color(red: 0.06, green: 0.72, blue: 0.64)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                Image(systemName: "envelope.fill")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 34, height: 34)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.f("engines.vip.codeSentTo", appState.cloudEmailInput))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(TZTheme.inkPrimary)
                                Text(L10n.t("engines.vip.codeSentSubtitle"))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(TZTheme.inkSecondary)
                            }

                            Spacer()

                            Button(L10n.t("onboarding.register.changeEmail")) {
                                cooldownTimer?.invalidate()
                                cooldownTimer = nil
                                resendCooldown = 0
                                appState.cloudCodeSent = false
                                appState.cloudCodeInput = ""
                                appState.cloudAuthMessage = ""
                            }
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkMuted)
                            .buttonStyle(.plain)

                            Button(resendCooldown > 0 ? L10n.f("engines.vip.resendCooldown", resendCooldown) : L10n.t("engines.vip.resendShort")) {
                                triggerSendCode()
                            }
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(resendCooldown > 0 ? TZTheme.inkMuted : TZTheme.accent)
                            .buttonStyle(.plain)
                            .disabled(resendCooldown > 0 || appState.isCloudAuthBusy)
                        }

                        HStack(spacing: 9) {
                            TextField(L10n.t("engines.vip.codePlaceholder"), text: $appState.cloudCodeInput)
                                .tzRecessedInput(compact: true)
                                .font(TZFont.mono(13, weight: .bold))
                                .frame(width: 170)
                                .onSubmit { triggerVerifyCode() }

                            Button(appState.isCloudAuthBusy ? L10n.t("engines.vip.activating") : L10n.t("engines.vip.completeRegisterBtn")) {
                                triggerVerifyCode()
                            }
                            .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                            .disabled(appState.isCloudAuthBusy)

                            Spacer()
                        }
                    }

                    if !appState.cloudAuthMessage.isEmpty {
                        TZInlineFeedbackBanner(message: appState.cloudAuthMessage, isWarning: appState.cloudAuthMessage.hasPrefix("❌"))
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(TZTheme.recessedWell.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isNearLimit ? TZTheme.crimson.opacity(0.32) : Color.clear, lineWidth: 1)
        )
    }

    // MARK: - Block 1c: 自研大模型核心优势

    private var officialBenefitsBannerSection: some View {
        TZGroupedSection(title: L10n.f("engines.vip.benefitsTitle", L10n.t("brand.shortName"))) {
            Text(L10n.t("engines.vip.benefitsSubtitle"))
                .font(.system(size: 11))
                .foregroundStyle(TZTheme.inkMuted)
        } content: {
            LazyVGrid(columns: gridColumns, spacing: 10) {
                officialAdvantageTile(
                    icon: "waveform.badge.checkmark",
                    tint: TZTheme.accent,
                    metric: L10n.t("engines.vip.adv1.metric"),
                    title: L10n.t("engines.vip.adv1.title"),
                    desc: L10n.t("engines.vip.adv1.desc")
                )
                officialAdvantageTile(
                    icon: "wand.and.stars",
                    tint: Color(red: 0.08, green: 0.72, blue: 0.45),
                    metric: L10n.t("engines.vip.adv2.metric"),
                    title: L10n.t("engines.vip.adv2.title"),
                    desc: L10n.t("engines.vip.adv2.desc")
                )
                officialAdvantageTile(
                    icon: "bolt.fill",
                    tint: Color(red: 0.94, green: 0.56, blue: 0.08),
                    metric: L10n.t("engines.vip.adv3.metric"),
                    title: L10n.t("engines.vip.adv3.title"),
                    desc: L10n.t("engines.vip.adv3.desc")
                )
                officialAdvantageTile(
                    icon: "lock.open.fill",
                    tint: Color(red: 0.14, green: 0.56, blue: 0.96),
                    metric: L10n.t("engines.vip.adv4.metric"),
                    title: L10n.t("engines.vip.adv4.title"),
                    desc: L10n.t("engines.vip.adv4.desc")
                )
            }
            .padding(14)
        }
    }

    private func officialAdvantageTile(
        icon: String,
        tint: Color,
        metric: String,
        title: String,
        desc: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tint.opacity(0.14))
                        .frame(width: 24, height: 24)
                    Image(systemName: icon)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(tint)
                }

                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(metric)
                    .font(TZFont.mono(10.5, weight: .bold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(tint.opacity(0.12))
                    .clipShape(Capsule())
            }

            Text(desc)
                .font(.system(size: 11.5))
                .foregroundStyle(TZTheme.inkSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TZTheme.recessedWell.opacity(0.55))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 0.8)
        )
    }

    // MARK: - Block 2: 语音识别服务商 (2-Column Minimalist Cards — Custom Engine Only)

    private var asrProvidersSection: some View {
        let vipActive = appState.isOfficialCloudTrialActive
        let recommendedASR = ASRProviderOption.recommended(for: appState.resolvedAppLanguage)

        return VStack(alignment: .leading, spacing: 9) {
            Text(L10n.t("engines.section.asrProviders"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(TZTheme.inkPrimary)

            LazyVGrid(columns: gridColumns, spacing: 10) {
                ForEach(appState.orderedASRProviders) { provider in
                    asrProviderCard(provider, vipActive: vipActive, isRecommended: provider == recommendedASR)
                }
            }
        }
    }

    @ViewBuilder
    private func asrProviderCard(_ provider: ASRProviderOption, vipActive: Bool, isRecommended: Bool) -> some View {
        switch provider {
        case .volcSeedASR:
            let volcActive = !vipActive && appState.llmConfig.asrProvider == .volcSeedASR
            let volcConfigured = isASRConfigured(.volcSeedASR)
            let volcStatus = volcActive
                ? L10n.t("engines.status.active")
                : (volcConfigured ? L10n.t("engines.status.configured") : L10n.t("engines.status.clickToSetup"))
            providerCard(
                title: L10n.t("asr.volcSeedASR.cardTitle"),
                badge: isRecommended ? L10n.t("engines.badge.recommended") : nil,
                badgeAccent: isRecommended,
                statusText: volcStatus,
                isReady: volcConfigured,
                isActive: volcActive,
                icon: "waveform",
                gradient: [Color(red: 0.44, green: 0.36, blue: 1.0), Color(red: 0.28, green: 0.46, blue: 0.98)]
            ) {
                activeSheet = .volcASR
            }
        case .openAIWhisper:
            let openaiActive = !vipActive && appState.llmConfig.asrProvider == .openAIWhisper
            let openaiConfigured = isASRConfigured(.openAIWhisper)
            let openaiName = appState.isGroqASRSelected ? "Groq Whisper" : "OpenAI Whisper"
            let openaiStatus = openaiActive
                ? "\(L10n.t("engines.status.active")) · \(openaiName)"
                : (openaiConfigured ? "\(L10n.t("engines.status.configured")) · \(openaiName)" : L10n.t("engines.status.clickToSetup"))
            providerCard(
                title: "OpenAI / Groq",
                badge: isRecommended ? L10n.t("engines.badge.recommended") : nil,
                badgeAccent: isRecommended,
                statusText: openaiStatus,
                isReady: openaiConfigured,
                isActive: openaiActive,
                icon: "cloud.fill",
                gradient: [Color(red: 0.06, green: 0.65, blue: 0.92), Color(red: 0.12, green: 0.44, blue: 0.94)]
            ) {
                activeSheet = .openAIASR
            }
        case .localSenseVoice:
            let localActive = !vipActive && appState.llmConfig.asrProvider == .localSenseVoice
            let localStatus: String = {
                if appState.isDownloadingOfflineModel {
                    return L10n.f("engines.local.downloading", Int(appState.offlineDownloadProgress * 100))
                }
                if localActive { return L10n.t("engines.local.activeSize") }
                return appState.senseVoiceLoaded ? L10n.t("engines.local.readySize") : L10n.t("engines.local.downloadFree")
            }()
            providerCard(
                title: "SenseVoice Small",
                badge: L10n.t("engines.badge.local"),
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

    // MARK: - Block 3: 文字整理服务商 (2-Column Minimalist Cards)

    private var llmProvidersSection: some View {
        let vipActive = appState.isOfficialCloudTrialActive
        let recommendedLLM = LLMProviderOption.recommended(for: appState.resolvedAppLanguage)

        return VStack(alignment: .leading, spacing: 9) {
            Text(L10n.t("engines.section.llmProviders"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(TZTheme.inkPrimary)

            LazyVGrid(columns: gridColumns, spacing: 10) {
                ForEach(appState.orderedLLMProviders) { provider in
                    let isActive = !vipActive && appState.llmConfig.selectedProvider == provider
                    let configured = isLLMConfigured(provider)
                    let model = modelName(for: provider)
                    let statusText: String = isActive
                        ? "\(L10n.t("engines.status.active")) · \(model)"
                        : (configured ? "\(L10n.t("engines.status.configured")) · \(model)" : L10n.t("engines.status.clickToSetup"))
                    let isRecommended = (provider == recommendedLLM)
                    let badge: String? = isRecommended
                        ? L10n.t("engines.badge.recommended")
                        : (provider == .custom ? L10n.t("engines.badge.localCompat") : nil)

                    providerCard(
                        title: provider.shortName,
                        badge: badge,
                        badgeAccent: isRecommended,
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

    // MARK: - Provider Modal Sheets

    @ViewBuilder
    private func sheetBody(for sheet: EngineConfigSheet) -> some View {
        let hideTopDoneButton: Bool = {
            if case .applyVipCode = sheet { return applySubmitted }
            return false
        }()

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(sheetTitle(sheet))
                    .font(TZFont.title(18))
                    .foregroundStyle(TZTheme.inkPrimary)

                Spacer()

                if !hideTopDoneButton {
                    Button(L10n.t("common.done")) {
                        activeSheet = nil
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                }
            }

            switch sheet {
            case .officialVIP:
                officialVIPSheetContent
            case .applyVipCode:
                applyVipCodeSheetContent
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

    private var isReapplyingVipCode: Bool {
        guard let trial = appState.cloudUser?.effectiveTrial else { return false }
        return trial.isEnded || trial.isNearLimit
    }

    private func sheetTitle(_ sheet: EngineConfigSheet) -> String {
        switch sheet {
        case .officialVIP: return L10n.t("engines.vip.cardTitle")
        case .applyVipCode:
            return isReapplyingVipCode ? L10n.t("engines.vip.reapplyQuotaBtn") : L10n.t("engines.vip.applyQuotaBtn")
        case .volcASR: return L10n.t("asr.volcSeedASR.cardTitle")
        case .openAIASR: return L10n.t("engines.sheet.openAIASRTitle")
        case .localASR: return L10n.t("engines.sheet.localASRTitle")
        case .llm(let p): return p.title
        }
    }

    private func openApplyVipCodeSheet() {
        guard appState.isRegisteredCloudUser else {
            appState.cloudAuthMessage = L10n.t("engines.vip.errRegisterBeforeApply")
            activeSheet = .officialVIP
            return
        }
        applyFeedback = ""
        applyFeedbackIsError = false
        applySubmitted = false
        applySubmittedContact = ""
        if applyOccupation.isEmpty {
            applyOccupation = UserDefaults.standard.string(forKey: "tz_onboarding_work_role") ?? ""
        }
        activeSheet = .applyVipCode
    }

    @ViewBuilder
    private var applyVipCodeSheetContent: some View {
        if applySubmitted {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(TZTheme.emeraldSoft)
                        .frame(width: 58, height: 58)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(TZTheme.emerald)
                }

                VStack(spacing: 6) {
                    Text(L10n.t("engines.vip.applySuccessTitle"))
                        .font(TZFont.title(17))
                        .foregroundStyle(TZTheme.inkPrimary)

                    Text(L10n.t("engines.vip.applySuccessDesc"))
                        .font(.system(size: 13))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !applySubmittedContact.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(TZTheme.emerald)
                        Text(applySubmittedContact)
                            .font(TZFont.mono(11.5, weight: .medium))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(TZTheme.recessedWell.opacity(0.75))
                    .clipShape(Capsule())
                }

                Button(L10n.t("common.done")) {
                    activeSheet = nil
                }
                .buttonStyle(TZAccentButtonStyle(compact: false, capsule: true))
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
            .tzElevatedCard(cornerRadius: 12)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                let trial = appState.cloudUser?.effectiveTrial
                let isNearLimit = trial?.isNearLimit == true
                let isExhausted = trial?.isEnded == true
                Text(
                    isNearLimit
                        ? L10n.t("engines.vip.applyNearLimitHint")
                        : (isExhausted
                            ? L10n.t("engines.vip.applyExhaustedHint")
                            : L10n.t("engines.vip.applyDefaultHint"))
                )
                    .font(.system(size: 12))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let accountEmail = appState.cloudUser?.email, appState.isRegisteredCloudUser {
                    HStack(spacing: 6) {
                        Image(systemName: "person.crop.circle.badge.checkmark")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(TZTheme.accent)
                        Text(L10n.f("engines.vip.applyTargetAccount", accountEmail))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(TZTheme.accentSoft.opacity(0.55))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("engines.vip.field.useCase"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    TextField(L10n.t("engines.vip.field.useCasePlaceholder"), text: $applyUseCase)
                        .tzRecessedInput(compact: true)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("engines.vip.field.occupation"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    TextField(L10n.t("engines.vip.field.occupationPlaceholder"), text: $applyOccupation)
                        .tzRecessedInput(compact: true)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("engines.vip.field.reason"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    TextField(L10n.t("engines.vip.field.reasonPlaceholder"), text: $applyReason, axis: .vertical)
                        .lineLimit(3...5)
                        .tzRecessedInput(compact: true)
                }

                if !applyFeedback.isEmpty {
                    TZInlineFeedbackBanner(message: applyFeedback, isWarning: applyFeedbackIsError)
                }

                HStack {
                    Spacer()
                    Button(isSubmittingApplication ? L10n.t("engines.vip.submitting") : L10n.t("engines.vip.submitApply")) {
                        isSubmittingApplication = true
                        applyFeedback = ""
                        Task {
                            let res = await appState.submitVipCodeApplication(
                                useCase: applyUseCase,
                                occupation: applyOccupation,
                                reason: applyReason
                            )
                            await MainActor.run {
                                isSubmittingApplication = false
                                applyFeedbackIsError = !res.ok
                                if res.ok {
                                    let recipient = Self.resolvedVipApplicationRecipient(
                                        contact: "",
                                        accountEmail: appState.cloudUser?.email,
                                        isGuestAccount: appState.cloudUser?.isGuestAccount ?? true
                                    )
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        applySubmittedContact = recipient
                                        applySubmitted = true
                                        applyFeedback = ""
                                        applyUseCase = ""
                                        applyOccupation = ""
                                        applyReason = ""
                                    }
                                } else {
                                    applyFeedback = res.message
                                }
                            }
                        }
                    }
                    .buttonStyle(TZAccentButtonStyle(compact: false, capsule: true))
                    .disabled(isSubmittingApplication)
                }
                .padding(.top, 4)
            }
            .padding(14)
            .tzElevatedCard(cornerRadius: 12)
        }
    }

    @ViewBuilder
    private var officialVIPSheetContent: some View {
        if let user = appState.cloudUser, !user.isGuestAccount {
            let trial = user.effectiveTrial
            let isDark = (scheme == .dark)
            VStack(alignment: .leading, spacing: 13) {
                // Shandianshuo-style warm highlight service banner
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.90, green: 0.56, blue: 0.08))
                        Text(L10n.t("engines.vip.serviceTitle"))
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        Spacer()
                        if trial.isUsable {
                            let badgeText: String = {
                                if let days = trial.daysRemaining, days > 0 {
                                    return L10n.f("sidebar.vip.daysLeft", days)
                                }
                                return L10n.t("engines.vip.permanentBadge")
                            }()
                            Text(badgeText)
                                .font(TZFont.mono(10.5, weight: .semibold))
                                .foregroundStyle(TZTheme.emerald)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(TZTheme.emeraldSoft)
                                .clipShape(Capsule())
                        }
                    }
                    Text(trial.isUsable ? L10n.f("engines.vip.serviceActiveDesc", user.email) : L10n.t("engines.vip.serviceExhaustedDesc"))
                        .font(.system(size: 12))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(isDark ? Color(red: 0.24, green: 0.19, blue: 0.08).opacity(0.45) : Color(red: 1.0, green: 0.985, blue: 0.91))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color(red: 0.96, green: 0.78, blue: 0.28).opacity(isDark ? 0.35 : 0.65), lineWidth: 1)
                )

                // Built-in Official Models List (Matching Shandianshuo Modal)
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("engines.vip.builtInModels"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TZTheme.inkSecondary)

                    officialModelRow(
                        icon: "waveform",
                        title: L10n.f("engines.vip.asrEngineTitle", L10n.t("brand.shortName")),
                        badge: L10n.t("engines.vip.recommended"),
                        status: trial.isUsable ? L10n.t("engines.vip.statusReady") : L10n.t("engines.vip.statusNeedTopup"),
                        ready: trial.isUsable
                    )
                    officialModelRow(
                        icon: "sparkles",
                        title: L10n.f("engines.vip.llmEngineTitle", L10n.t("brand.shortName")),
                        badge: nil,
                        status: trial.isUsable ? L10n.t("engines.vip.statusReady") : L10n.t("engines.vip.statusNeedTopup"),
                        ready: trial.isUsable
                    )
                }

                if trial.isUsable {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(L10n.t("engines.vip.quotaRemainingLabel"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(TZTheme.inkSecondary)
                            Spacer()
                            Text("\(trial.remainingPercent)%")
                                .font(TZFont.metric(17))
                                .foregroundStyle(trial.isLow ? TZTheme.amber : TZTheme.emerald)
                        }
                        ProgressView(value: Double(trial.remainingPercent) / 100.0)
                            .tint(trial.isLow ? TZTheme.amber : TZTheme.accent)
                        HStack(spacing: 16) {
                            if trial.isMonthlyUnlimited {
                                Label(
                                    L10n.f("engines.vip.monthlyAsrUsed", trial.asrUsedMinutes),
                                    systemImage: "mic.fill"
                                )
                                Label(
                                    L10n.f("engines.vip.monthlyLlmUsed", trial.llmUsedCount),
                                    systemImage: "sparkles"
                                )
                            } else {
                                Label(
                                    L10n.f("engines.vip.asrQuota", trial.asrUsedMinutes, trial.asrQuotaMinutes),
                                    systemImage: "mic.fill"
                                )
                                Label(
                                    L10n.f("engines.vip.llmQuota", trial.llmUsedCount, trial.llmQuotaCount),
                                    systemImage: "sparkles"
                                )
                            }
                        }
                        .font(TZFont.mono(11))
                        .foregroundStyle(TZTheme.inkMuted)
                    }
                    .padding(12)
                    .background(TZTheme.recessedWell.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                HStack(spacing: 8) {
                    Button(L10n.t("common.refresh")) {
                        Task { await appState.refreshCloudAccount() }
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))

                    Spacer()

                    if trial.isUsable && !appState.llmConfig.useOfficialCloudTrial {
                        Button(L10n.t("engines.action.enableNow")) {
                            appState.setUseOfficialCloudTrial(true)
                            draftMode = .official
                            activeSheet = nil
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    }
                }

                if justClaimedTrial {
                    TZInlineFeedbackBanner(message: L10n.t("engines.vip.justClaimed"))
                }
            }
            .padding(14)
            .tzElevatedCard(cornerRadius: 12)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(appState.cloudUser?.isGuestAccount == true ? L10n.t("engines.vip.bindEmailBtn") : L10n.t("engines.vip.guestBanner"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)

                if appState.cloudUser?.isGuestAccount == true {
                    Text(L10n.t("engines.vip.bindEmailHint"))
                        .font(.system(size: 12))
                        .foregroundStyle(TZTheme.inkSecondary)
                }

                if !appState.cloudCodeSent {
                    HStack(spacing: 8) {
                        TextField(L10n.t("engines.vip.emailPlaceholder"), text: $appState.cloudEmailInput)
                            .tzRecessedInput()
                            .onSubmit { triggerSendCode() }
                        Button(appState.isCloudAuthBusy ? L10n.t("engines.vip.sending") : L10n.t("onboarding.register.sendCode")) {
                            triggerSendCode()
                        }
                        .buttonStyle(TZPrimaryButtonStyle(compact: false, capsule: false))
                        .disabled(appState.isCloudAuthBusy)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text(L10n.f("engines.vip.codeSentTo", appState.cloudEmailInput))
                                .font(.system(size: 12))
                                .foregroundStyle(TZTheme.inkSecondary)
                            Spacer()
                            Button(L10n.t("onboarding.register.changeEmail")) {
                                appState.cloudCodeSent = false
                                appState.cloudCodeInput = ""
                            }
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkMuted)
                            .buttonStyle(.plain)

                            Button(resendCooldown > 0 ? "\(resendCooldown)s" : L10n.t("engines.vip.resendShort")) {
                                triggerSendCode()
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(resendCooldown > 0 ? TZTheme.inkMuted : TZTheme.accent)
                            .buttonStyle(.plain)
                            .disabled(resendCooldown > 0 || appState.isCloudAuthBusy)
                        }

                        HStack(spacing: 8) {
                            TextField(L10n.t("onboarding.register.codePlaceholder"), text: $appState.cloudCodeInput)
                                .tzRecessedInput()
                                .font(TZFont.mono(14, weight: .bold))
                                .frame(maxWidth: 200)
                                .onSubmit { triggerVerifyCode() }
                            Button(appState.isCloudAuthBusy ? L10n.t("engines.vip.activating") : L10n.t("engines.vip.verifyClaim")) {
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

    private func officialModelRow(icon: String, title: String, badge: String?, status: String, ready: Bool) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(TZTheme.accentSoft)
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TZTheme.accent)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TZTheme.inkPrimary)
            if let badge {
                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(red: 0.85, green: 0.45, blue: 0.08))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color(red: 1.0, green: 0.94, blue: 0.86))
                    .clipShape(Capsule())
            }
            Spacer()
            Text(status)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ready ? TZTheme.emerald : TZTheme.inkMuted)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(ready ? TZTheme.emeraldSoft : TZTheme.recessedWell)
                .clipShape(Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(TZTheme.recessedWell.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.8))
    }

    private var volcASRSheetContent: some View {
        let isActivating = (appState.activatingASRProvider == .volcSeedASR)
        let isActive = !appState.isOfficialCloudTrialActive && (appState.llmConfig.asrProvider == .volcSeedASR)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.t("asr.volcSeedASR.title"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Spacer()
                Button {
                    NSWorkspace.shared.open(CloudAuthClient.doubaoGuideURL)
                } label: {
                    HStack(spacing: 3) {
                        Text(L10n.t("engines.recommend.guide"))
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
                SecureField(L10n.t("engines.volc.keyPlaceholder"), text: $appState.volcSpeechKeyInput)
                    .tzRecessedInput(compact: true)
                    .onSubmit { appState.saveVolcSpeechAPIKey() }
            }

            HStack(spacing: 8) {
                Button(L10n.t("common.save")) { appState.saveVolcSpeechAPIKey() }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                Button(appState.isProbingSeedASR ? L10n.t("engines.action.probing") : L10n.t("engines.action.probe")) {
                    Task { await appState.runSeedASRProbe() }
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                .disabled(appState.isProbingSeedASR || appState.activatingASRProvider != nil)

                Spacer()

                if !isActive {
                    Button(isActivating ? L10n.t("engines.action.verifying") : L10n.t("engines.action.verifyEnable")) {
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
                Text(L10n.t("engines.field.preset"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                presetChip(L10n.t("engines.openai.presetLive"), active: !appState.isGroqASRSelected && appState.llmConfig.openAIASRModel == OpenAITranscriptionClient.defaultLiveModel) {
                    appState.applyOpenAIASRPreset(baseURL: "https://api.openai.com/v1", model: OpenAITranscriptionClient.defaultLiveModel)
                }
                presetChip(L10n.t("engines.openai.presetHD"), active: !appState.isGroqASRSelected && appState.llmConfig.openAIASRModel == OpenAITranscriptionClient.defaultFileModel) {
                    appState.applyOpenAIASRPreset(baseURL: "https://api.openai.com/v1", model: OpenAITranscriptionClient.defaultFileModel)
                }
                presetChip("Groq Turbo", active: appState.isGroqASRSelected) {
                    appState.applyOpenAIASRPreset(baseURL: "https://api.groq.com/openai/v1", model: "whisper-large-v3-turbo")
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Text(L10n.t("engines.field.endpoint"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                TextField("https://api.openai.com/v1", text: $appState.llmConfig.openAIASRBaseURL)
                    .tzRecessedInput(compact: true)
                TextField(L10n.t("engines.field.modelID"), text: $appState.llmConfig.openAIASRModel)
                    .tzRecessedInput(compact: true)
                    .frame(width: 170)
            }

            HStack(spacing: 8) {
                Text("API Key")
                    .font(TZFont.mono(11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                SecureField(
                    appState.isOpenAIASRReusingLLMKey ? L10n.t("engines.openai.reusingKey") : L10n.t("engines.openai.keyPlaceholder"),
                    text: $appState.openAIASRKeyInput
                )
                .tzRecessedInput(compact: true)
                .onSubmit { appState.saveOpenAIASRConfig() }
            }

            HStack(spacing: 8) {
                Button(L10n.t("common.save")) { appState.saveOpenAIASRConfig() }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                Button(appState.isProbingOpenAIASR ? L10n.t("engines.action.probing") : L10n.t("engines.action.probe")) {
                    Task { await appState.runOpenAIASRProbe() }
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                .disabled(appState.isProbingOpenAIASR || appState.activatingASRProvider != nil)

                Spacer()

                if !isActive {
                    Button(isActivating ? L10n.t("engines.action.verifying") : L10n.t("engines.action.verifyEnable")) {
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
                    Button(L10n.t("common.cancel")) { appState.cancelOfflineModelDownload() }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, destructive: true))
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text(appState.senseVoiceFullFP32 ? L10n.t("engines.local.readyTitle") : L10n.t("engines.local.downloadTitle"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("engines.local.privacyDesc"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                }

                HStack(spacing: 8) {
                    if !appState.senseVoiceFullFP32 {
                        Button(L10n.t("engines.local.downloadBtn")) { appState.startOfflineModelDownload() }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                    }
                    Spacer()
                    if !isActive {
                        Button(isActivating ? L10n.t("engines.apply.switching") : L10n.t("engines.action.enableNow")) {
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
                            Text(L10n.t("engines.recommend.guide"))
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
                    Text(L10n.t("engines.field.endpoint"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .frame(width: 56, alignment: .leading)
                    TextField("https://api.siliconflow.cn/v1", text: $draftLLMBaseURL)
                        .tzRecessedInput(compact: true)
                    TextField(L10n.t("engines.field.modelID"), text: $draftLLMModel)
                        .tzRecessedInput(compact: true)
                        .frame(width: 170)
                }
            } else {
                HStack(spacing: 8) {
                    Text(L10n.t("engines.field.model"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .frame(width: 56, alignment: .leading)
                    TextField(L10n.t("engines.field.modelID"), text: $draftLLMModel)
                        .tzRecessedInput(compact: true)
                }
            }

            HStack(spacing: 8) {
                Text("API Key")
                    .font(TZFont.mono(11.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .frame(width: 56, alignment: .leading)
                SecureField(
                    provider == .custom ? L10n.t("engines.llm.customKeyPlaceholder") : L10n.f("engines.llm.keyPlaceholder", provider.shortName),
                    text: $draftLLMKey
                )
                .tzRecessedInput(compact: true)
                .onSubmit { saveCurrentLLMDraft(for: provider) }
            }

            HStack(spacing: 8) {
                Button(L10n.t("common.save")) { saveCurrentLLMDraft(for: provider) }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))

                Button(appState.isBenchmarkingLLM ? L10n.t("engines.action.probing") : L10n.t("engines.action.probe")) {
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
                    Button(isActivating ? L10n.t("engines.action.verifying") : L10n.t("engines.action.verifyEnable")) {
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

    private func activateOfficialEngine() {
        applyEngineError = ""
        withAnimation(.easeOut(duration: 0.14)) {
            draftMode = .official
        }
        if let user = appState.cloudUser, user.effectiveTrial.isUsable {
            appState.setUseOfficialCloudTrial(true)
        } else {
            applyEngineError = appState.cloudUser == nil
                ? L10n.t("engines.vip.errLoginFirst")
                : L10n.t("engines.vip.errNoQuota")
        }
    }

    private func activateCustomEngine() {
        applyEngineError = ""
        withAnimation(.easeOut(duration: 0.14)) {
            draftMode = .custom
        }

        let targetASR = draftASR
        let targetLLM = draftLLM

        if !isASRConfigured(targetASR) {
            applyEngineError = L10n.f("engines.error.setupASRFirst", asrShortTitle(targetASR))
            activeSheet = asrSheet(for: targetASR)
            return
        }

        if appState.llmConfig.formattingStyle != .verbatimLocal && !isLLMConfigured(targetLLM) {
            applyEngineError = L10n.f("engines.error.setupLLMFirst", targetLLM.shortName)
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
                        applyEngineError = appState.asrActivationErrors[targetASR] ?? L10n.t("engines.error.asrVerifyFailed")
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
                        applyEngineError = appState.llmActivationErrors[targetLLM] ?? L10n.t("engines.error.llmVerifyFailed")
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
        case .volcSeedASR: return L10n.t("asr.volcSeedASR.cardTitle")
        case .openAIWhisper: return "OpenAI / Groq"
        case .localSenseVoice: return L10n.t("engines.sheet.localASRTitle")
        }
    }

    private func asrPickerLabel(_ provider: ASRProviderOption) -> String {
        let base = asrShortTitle(provider)
        return isASRConfigured(provider) ? base : L10n.f("engines.picker.unconfigured", base)
    }

    private func llmPickerLabel(_ provider: LLMProviderOption) -> String {
        let base = "\(provider.shortName) · \(modelName(for: provider))"
        return isLLMConfigured(provider) ? base : L10n.f("engines.picker.unconfigured", provider.shortName)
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
            if appState.cloudCodeSent && !appState.cloudAuthMessage.hasPrefix("❌") {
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
