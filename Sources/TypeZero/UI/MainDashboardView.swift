import SwiftUI
import AppKit

// MARK: - Root Navigation Shell (Real CGI Silk Frosted Sidebar + Luminous Active Pill + Single-Row Status Capsule)

public struct MainDashboardView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var lexiconStore: PersonalLexiconStore
    @ObservedObject var habitStore: HabitProfileStore
    @ObservedObject var petController: PetCompanionController
    @Environment(\.colorScheme) private var systemScheme
    @State private var isHoveringSidebarUpdate: Bool = false

    public init(appState: AppState) {
        self.appState = appState
        self.lexiconStore = appState.lexiconStore
        self.habitStore = appState.habitStore
        self.petController = appState.petController
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
            // Crisp dual-tone glass seam separating sidebar & main stage
            ZStack(alignment: .trailing) {
                Rectangle()
                    .fill(TZTheme.cardBorder)
                    .frame(width: 1)
                Rectangle()
                    .fill(Color.white.opacity(effectiveScheme == .dark ? 0.05 : 0.65))
                    .frame(width: 1)
                    .offset(x: 1)
            }
            .frame(width: 1)
            .ignoresSafeArea(.all, edges: .top)
            mainContent
        }
        .frame(minWidth: 960, minHeight: 660)
        .background(TZCanvasBackdrop())
        .ignoresSafeArea(.all, edges: .top)
        .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
        .sheet(isPresented: $appState.showOnboardingSheet) {
            OnboardingSheetView(appState: appState)
        }
        .sheet(isPresented: $appState.showTrialExhaustedSheet) {
            TrialExhaustedSheetView(appState: appState)
        }
    }

    // MARK: Full-Height Translucent Silk-Glass Sidebar (Powered by sidebar-silk-light/dark.png!)

    private var sidebar: some View {
        let isDark = (effectiveScheme == .dark)
        let silkAsset = isDark ? "sidebar-silk-dark" : "sidebar-silk-light"

        return VStack(alignment: .leading, spacing: 5) {
            // Crystal-Glass 3D Brand Lockup (Language-Adaptive Name + Logo)
            HStack(spacing: 11) {
                TZBrandEmblemView(size: 40, language: appState.resolvedAppLanguage)
                Text(L10n.t("brand.name"))
                    .font(TZFont.brand(18))
                    .tracking(-0.3)
                    .foregroundStyle(TZTheme.inkPrimary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 6)
            .padding(.top, 44)
            .padding(.bottom, 20)

            // 4 Minimalist Navigation Tabs
            ForEach(SidebarTab.allCases) { tab in
                sidebarNavButton(for: tab, isDark: isDark)
            }

            Spacer()

            // Sleek Single-Row Frosted Glass Status Capsule
            sidebarStatusCapsule
                .padding(.bottom, 14)
        }
        .padding(.horizontal, 12)
        .frame(width: 232)
        .background(
            GeometryReader { geo in
                ZStack {
                    TZVisualEffectView(material: .sidebar, blendingMode: .behindWindow)
                    LinearGradient(
                        colors: [TZTheme.sidebarTop, TZTheme.sidebarBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    if let silkImg = TZAssetStore.image(named: silkAsset) {
                        silkImg
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .saturation(isDark ? 0.80 : 0.68)
                            .blur(radius: 2)
                            .opacity(isDark ? 0.48 : 0.44)
                    }
                }
            }
            .ignoresSafeArea(.all, edges: .top)
        )
    }

    private func sidebarNavButton(for tab: SidebarTab, isDark: Bool) -> some View {
        let isSelected = (appState.selectedTab == tab)

        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                appState.selectedTab = tab
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? tab.activeIcon : tab.icon)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? TZTheme.accent : TZTheme.inkSecondary)
                    .frame(width: 19)

                Text(tab.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? TZTheme.inkPrimary : TZTheme.inkSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if tab == .dictionary && !lexiconStore.entries.isEmpty {
                    Text("\(lexiconStore.entries.count)")
                        .font(TZFont.mono(10.5, weight: .medium))
                        .foregroundStyle(isSelected ? TZTheme.accent : TZTheme.inkMuted)
                } else if tab == .personalization {
                    if appState.llmConfig.personalization.isEnabled {
                        if !habitStore.pendingCandidates.isEmpty {
                            Text("+\(habitStore.pendingCandidates.count)")
                                .font(TZFont.mono(9.5, weight: .bold))
                                .foregroundStyle(TZTheme.accent)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(TZTheme.accentSoft)
                                .clipShape(Capsule())
                        } else if !appState.llmConfig.personalization.enabledDomainPacks.isEmpty {
                            Text("\(appState.llmConfig.personalization.enabledDomainPacks.count)")
                                .font(TZFont.mono(10.5, weight: .medium))
                                .foregroundStyle(isSelected ? TZTheme.accent : TZTheme.inkMuted)
                        }
                    }
                } else if tab == .history && !appState.history.isEmpty {
                    Text("\(appState.history.count)")
                        .font(TZFont.mono(10.5, weight: .medium))
                        .foregroundStyle(isSelected ? TZTheme.accent : TZTheme.inkMuted)
                } else if tab == .style && (!appState.llmConfig.normalizedCustomStylePrompt.isEmpty || (appState.llmConfig.personalization.isEnabled && appState.llmConfig.personalization.activeStyleOverrideCount > 0)) {
                    Text(L10n.t("sidebar.badge.custom"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isSelected ? TZTheme.accent : TZTheme.inkMuted)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(isSelected ? TZTheme.accentSoft : TZTheme.recessedWell.opacity(0.8))
                        .clipShape(Capsule())
                } else if tab == .translation {
                    Text("Beta")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(TZTheme.cyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(TZTheme.cyan.opacity(isSelected ? 0.20 : 0.13))
                        .clipShape(Capsule())
                } else if tab == .engines {
                    sidebarEnginesTabPill(isSelected: isSelected)
                } else if tab == .pet && petController.isEnabled {
                    Text(L10n.t("sidebar.badge.petActive"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isSelected ? TZTheme.emerald : TZTheme.emerald)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(TZTheme.emeraldSoft)
                        .clipShape(Capsule())
                } else if tab == .language {
                    sidebarLanguageTriBadges(isSelected: isSelected)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 9)
            .padding(.vertical, 9.5)
            .background(
                ZStack {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(.ultraThinMaterial)
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(
                                isDark
                                    ? LinearGradient(colors: [Color(red: 0.21, green: 0.22, blue: 0.35).opacity(0.88), Color(red: 0.13, green: 0.14, blue: 0.23).opacity(0.92)], startPoint: .top, endPoint: .bottom)
                                    : LinearGradient(colors: [Color.white.opacity(0.95), Color(red: 0.96, green: 0.965, blue: 1.0).opacity(0.86)], startPoint: .top, endPoint: .bottom)
                            )
                        // Soft purple light spill radiating rightward from the left indicator bar (Matches v2-01!)
                        RadialGradient(
                            colors: [TZTheme.accent.opacity(isDark ? 0.34 : 0.20), Color.clear],
                            center: UnitPoint(x: 0.02, y: 0.5),
                            startRadius: 2,
                            endRadius: 68
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                }
                .shadow(
                    color: isSelected
                        ? (isDark ? Color.black.opacity(0.45) : Color(red: 0.38, green: 0.32, blue: 0.96).opacity(0.16))
                        : .clear,
                    radius: 10,
                    x: 0,
                    y: 3.5
                )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? LinearGradient(
                                colors: isDark
                                    ? [Color.white.opacity(0.24), Color.white.opacity(0.06)]
                                    : [Color.white, Color(red: 0.42, green: 0.36, blue: 0.96).opacity(0.14), Color.white.opacity(0.82)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            : LinearGradient(colors: [.clear, .clear], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1.05
                    )
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    Capsule()
                        .fill(TZTheme.accent)
                        .frame(width: 3.2, height: 18)
                        .shadow(color: TZTheme.accent.opacity(isDark ? 0.85 : 0.55), radius: 5)
                        .padding(.leading, 4.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sidebarStatusCapsule: some View {
        let ready = appState.accessibilityGranted && appState.micAuthorized
        let isDark = (effectiveScheme == .dark)

        return VStack(spacing: 7) {
            sidebarVersionUpdateRow(isDark: isDark)

            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(ready ? TZTheme.emerald : TZTheme.amber)
                        .frame(width: 7.5, height: 7.5)
                        .shadow(color: (ready ? TZTheme.emerald : TZTheme.amber).opacity(0.80), radius: 4.5)
                    Text(ready ? L10n.t("status.ready") : L10n.t("status.needsPermission"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                }

                Spacer(minLength: 2)

                TZKeycapView(label: compactSidebarKeyLabel, size: .small)

                Button {
                    if appState.cloudUser == nil && !appState.hasPersonalBYOKASRReady && !(appState.llmConfig.asrProvider == .localSenseVoice && appState.senseVoiceLoaded) {
                        appState.showOnboardingSheet = true
                    } else {
                        withAnimation(.easeOut(duration: 0.14)) {
                            appState.selectedTab = .engines
                        }
                    }
                } label: {
                    Text(sidebarEngineBadge.text)
                        .font(TZFont.mono(10, weight: .semibold))
                        .foregroundStyle(sidebarEngineBadge.fg)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 3.5)
                        .background(sidebarEngineBadge.bg)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help(sidebarEngineBadge.tooltip)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8.5)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isDark ? Color.white.opacity(0.06) : Color.white.opacity(0.76))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: isDark
                                ? [Color.white.opacity(0.20), Color.white.opacity(0.06)]
                                : [Color.white, Color.white.opacity(0.45), Color.white.opacity(0.88)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.05
                    )
            )
            .shadow(color: Color(red: 0.26, green: 0.24, blue: 0.54).opacity(isDark ? 0.34 : 0.10), radius: 9, x: 0, y: 3.5)

            if !appState.accessibilityGranted {
                Button {
                    appState.requestAllPermissions()
                } label: {
                    Text(L10n.t("sidebar.action.enableAccessibility"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TZAccentButtonStyle(compact: true, capsule: false))
            }
        }
    }

    @ViewBuilder
    private func sidebarVersionUpdateRow(isDark: Bool) -> some View {
        let upd = appState.availableUpdate
        let hasUpdate = (upd != nil)

        Button {
            if hasUpdate {
                Task { await appState.installAvailableUpdate() }
            } else {
                Task { await appState.checkForUpdates(manual: true) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("v\(appState.currentAppVersion)")
                        .font(TZFont.mono(11, weight: .medium))
                        .foregroundStyle(hasUpdate ? TZTheme.inkMuted : TZTheme.inkSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let upd {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 10.5))
                            Text(appState.isInstallingUpdate ? L10n.t("update.installing") : L10n.f("update.upgradeTo", upd.tag))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(TZTheme.accent)
                        .lineLimit(1)
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10, weight: .medium))
                            Text(appState.isCheckingForUpdate ? L10n.t("update.checking") : L10n.t("update.check"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(isHoveringSidebarUpdate ? TZTheme.accent : TZTheme.inkSecondary)
                        .lineLimit(1)
                    }
                }

                if appState.isInstallingUpdate {
                    ProgressView(value: appState.updateDownloadProgress)
                        .tint(TZTheme.accent)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(
                        hasUpdate
                            ? TZTheme.accentSoft.opacity(isDark ? 0.55 : 0.78)
                            : (isDark
                                ? Color.white.opacity(isHoveringSidebarUpdate ? 0.09 : 0.045)
                                : Color.white.opacity(isHoveringSidebarUpdate ? 0.78 : 0.56))
                    )
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        hasUpdate
                            ? TZTheme.accent.opacity(0.35)
                            : TZTheme.cardBorder.opacity(0.85),
                        lineWidth: 0.9
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(hasUpdate ? appState.isInstallingUpdate : (appState.isCheckingForUpdate || appState.isInstallingUpdate))
        .onHover { isHoveringSidebarUpdate = $0 }
        .help(hasUpdate ? L10n.t("update.tooltip.install") : L10n.t("update.tooltip.check"))
    }

    // MARK: Right Main Content Stage

    private var mainContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if appState.shouldShowUpdateBanner, let upd = appState.availableUpdate {
                    updateToastBanner(upd)
                }

                if !appState.statusBanner.isEmpty {
                    statusToastBanner
                }

                switch appState.selectedTab {
                case .home:
                    HomeView(appState: appState)
                case .history:
                    HistoryView(appState: appState)
                case .dictionary:
                    DictionaryView(appState: appState, lexiconStore: lexiconStore)
                case .personalization:
                    PersonalizationView(appState: appState, habitStore: habitStore, lexiconStore: lexiconStore)
                case .style:
                    StyleView(appState: appState)
                case .translation:
                    BilingualTranslationView(appState: appState)
                case .engines:
                    EnginesView(appState: appState)
                case .pet:
                    PetCompanionView(appState: appState, pet: petController)
                case .language:
                    LanguageView(appState: appState)
                case .settings:
                    SettingsView(appState: appState)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 28)
            .padding(.bottom, 32)
        }
    }

    private func updateToastBanner(_ upd: AppVersionManifest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(TZTheme.accent)
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(L10n.f("update.banner.title", upd.tag))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(appState.isInstallingUpdate ? appState.updateStatusText : L10n.t("update.banner.subtitle"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .lineLimit(1)
                }
                Spacer()
                if !appState.isInstallingUpdate {
                    Button(L10n.t("common.later")) { appState.dismissUpdateBanner() }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                    Button(L10n.t("update.banner.action")) { Task { await appState.installAvailableUpdate() } }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                }
            }
            if appState.isInstallingUpdate {
                ProgressView(value: appState.updateDownloadProgress).tint(TZTheme.accent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(TZTheme.accentSoft)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(TZTheme.accent.opacity(0.30), lineWidth: 1))
    }

    private var statusToastBanner: some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(TZTheme.accent)
            Text(appState.statusBanner)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(TZTheme.inkPrimary)
            Spacer()
            Button {
                appState.statusBanner = ""
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(TZTheme.inkMuted)
                    .padding(4)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(TZTheme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(TZTheme.accent.opacity(0.28), lineWidth: 1))
    }

    // MARK: Helpers

    private var effectiveScheme: ColorScheme {
        appState.llmConfig.appearance.colorScheme ?? systemScheme
    }

    private func sidebarLanguageTriBadges(isSelected: Bool) -> some View {
        let activeLang = appState.resolvedAppLanguage
        let badges: [(lang: ResolvedAppLanguage, glyph: String)] = [
            (.en, "E"),
            (.zhHans, "中"),
            (.ja, "あ")
        ]

        return HStack(spacing: 2) {
            ForEach(badges, id: \.lang.id) { item in
                let active = (activeLang == item.lang)
                Text(item.glyph)
                    .font(.system(size: 8.8, weight: active ? .bold : .medium, design: .rounded))
                    .foregroundStyle(active ? Color.white : TZTheme.inkMuted.opacity(0.85))
                    .frame(width: 15.5, height: 14.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(active ? TZTheme.accent : Color.clear)
                    )
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? TZTheme.accentSoft.opacity(0.75) : TZTheme.recessedWell.opacity(0.85))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isSelected ? TZTheme.accent.opacity(0.26) : TZTheme.cardBorder.opacity(0.7), lineWidth: 0.7)
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    private func sidebarEnginesTabPill(isSelected: Bool) -> some View {
        let info: (text: String, fg: Color, bg: Color) = {
            if appState.isOfficialCloudTrialActive {
                return (L10n.t("sidebar.enginePill.cloud"), TZTheme.accent, TZTheme.accentSoft)
            }
            if appState.llmConfig.asrProvider == .localSenseVoice && appState.senseVoiceLoaded {
                return (L10n.t("sidebar.enginePill.offline"), TZTheme.emerald, TZTheme.emeraldSoft)
            }
            if appState.hasPersonalBYOKASRReady {
                return (L10n.t("sidebar.enginePill.byok"), isSelected ? TZTheme.accent : TZTheme.inkSecondary, isSelected ? TZTheme.accentSoft : TZTheme.recessedWell.opacity(0.8))
            }
            return (L10n.t("sidebar.enginePill.setup"), TZTheme.amber, TZTheme.amberSoft)
        }()

        return Text(info.text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(info.fg)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(info.bg)
            .clipShape(Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }

    private var sidebarEngineBadge: (text: String, fg: Color, bg: Color, tooltip: String) {
        if appState.isOfficialCloudTrialActive, let trial = appState.activeCloudTrial {
            let daysNote = trial.daysRemaining.map { L10n.f("sidebar.vip.daysLeft", $0) } ?? L10n.t("sidebar.vip.active")
            let tip = L10n.f("sidebar.vip.tooltip", daysNote)
            if trial.isLow {
                return ("VIP \(trial.remainingPercent)%", TZTheme.amber, TZTheme.amber.opacity(0.14), tip)
            }
            return (L10n.t("sidebar.badge.superVIP"), TZTheme.emerald, TZTheme.emeraldSoft, tip)
        }
        if appState.llmConfig.asrProvider == .localSenseVoice && appState.senseVoiceLoaded {
            return (L10n.t("sidebar.badge.offline"), TZTheme.emerald, TZTheme.emeraldSoft, L10n.t("sidebar.badge.offline.tooltip"))
        }
        if appState.hasPersonalBYOKASRReady {
            return (L10n.t("sidebar.badge.byok"), TZTheme.inkPrimary, TZTheme.recessedWell.opacity(0.85), L10n.t("sidebar.badge.byok.tooltip"))
        }
        if appState.isCloudTrialEnded {
            return (L10n.t("sidebar.badge.bindAPI"), TZTheme.amber, TZTheme.amber.opacity(0.14), L10n.t("sidebar.badge.bindAPI.tooltip"))
        }
        return (L10n.t("sidebar.badge.claimVIP"), TZTheme.accent, TZTheme.accentSoft, L10n.t("sidebar.badge.claimVIP.tooltip"))
    }

    private var compactSidebarKeyLabel: String {
        switch appState.triggerKey {
        case .fnKey: return "Fn"
        case .leftOption: return L10n.t("hotkey.compact.leftOption")
        case .rightOption: return L10n.t("hotkey.compact.rightOption")
        case .leftCommand: return L10n.t("hotkey.compact.leftCommand")
        case .rightCommand: return L10n.t("hotkey.compact.rightCommand")
        case .leftControl: return L10n.t("hotkey.compact.leftControl")
        case .rightControl: return L10n.t("hotkey.compact.rightControl")
        case .leftShift: return L10n.t("hotkey.compact.leftShift")
        case .rightShift: return L10n.t("hotkey.compact.rightShift")
        case .optionSpace: return "⌥␣"
        case .custom: return appState.customHotkey.label
        }
    }
}
