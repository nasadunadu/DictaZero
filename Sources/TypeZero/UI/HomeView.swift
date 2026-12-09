import SwiftUI
import AppKit

// MARK: - Home View (Zero Truncation · Liquid-Silk Aurora Hero · Precision DIN KPIs)

struct HomeView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var showSandbox: Bool = false
    @AppStorage("TypeZero.seenWhatsNewVersion") private var seenWhatsNewVersion: String = ""

    private var shouldShowWhatsNewCard: Bool {
        seenWhatsNewVersion != AppUpdater.compiledVersion
    }

    private var isRecordingNow: Bool {
        if case .listening = appState.phase { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            headerBar

            readinessAuroraCard

            if shouldShowWhatsNewCard {
                whatsNewTranslationCard
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            engineLifecycleBanner

            if showSandbox || isRecordingNow || !appState.sandboxText.isEmpty {
                inlineSandboxCard
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            metricsStrip

            recentDictationsCard

            activityRhythmCard
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: showSandbox)
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: isRecordingNow)
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: shouldShowWhatsNewCard)
    }

    // MARK: What's New Card (Scene Enhancement & Local Habit Learning)

    private var whatsNewTranslationCard: some View {
        return HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(TZTheme.accentSoft)
                    .frame(width: 40, height: 40)
                Image(systemName: "brain.head.profile")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(TZTheme.accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(L10n.f("home.whatsNew.personalization.title", AppUpdater.compiledVersion))
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("personalization.badge.localOnly"))
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(TZTheme.emerald)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(TZTheme.emeraldSoft)
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(TZTheme.emerald.opacity(0.30), lineWidth: 0.7))
                }
                Text(L10n.t("home.whatsNew.personalization.body"))
                    .font(.system(size: 11.8))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            HStack(spacing: 7) {
                Button {
                    appState.selectedTab = .personalization
                } label: {
                    Text(L10n.t("home.action.configure"))
                }
                .buttonStyle(TZPrimaryButtonStyle(compact: true, capsule: true))

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        seenWhatsNewVersion = AppUpdater.compiledVersion
                    }
                } label: {
                    Text(L10n.t("home.action.gotIt"))
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(TZTheme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(TZTheme.accent.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: Top Header Bar (Single Unified Try-Speak CTA)

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(L10n.t("sidebar.home"))
                .font(TZFont.title(25))
                .foregroundStyle(TZTheme.inkPrimary)

            Spacer()

            Button {
                if isRecordingNow {
                    Task { await appState.finishDictationSession() }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                        showSandbox = true
                    }
                    appState.beginDictationSession()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isRecordingNow ? "stop.fill" : "mic.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(isRecordingNow ? L10n.t("home.sandbox.stopPolish") : L10n.t("home.sandbox.startTest"))
                }
            }
            .buttonStyle(TZPrimaryButtonStyle(compact: false, capsule: true))
        }
    }

    // MARK: Real 3D Ray-Traced Silk-Glass Aurora Hero Banner (Powered by hero-aurora-light/dark.png!)

    private var readinessAuroraCard: some View {
        let isDark = (scheme == .dark)
        let heroAsset = isDark ? "hero-aurora-dark" : "hero-aurora-light"
        let triggerHint = appState.triggerBehavior == .tapToggle ? L10n.t("home.hero.tap") : L10n.t("home.hero.hold")

        return ZStack(alignment: .leading) {
            // Base calm milky-pearl (Light) / smoked obsidian (Dark) glass layer
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.105, green: 0.112, blue: 0.175), Color(red: 0.115, green: 0.130, blue: 0.215)]
                    : [Color.white.opacity(0.92), Color(red: 0.962, green: 0.968, blue: 1.000).opacity(0.90)],
                startPoint: .leading,
                endPoint: .trailing
            )

            // Restrained, desaturated silk-glass aurora wave masked cleanly to the right 55% (zero neon glare behind text!)
            GeometryReader { geo in
                if let heroImg = TZAssetStore.image(named: heroAsset) {
                    heroImg
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .saturation(isDark ? 0.78 : 0.62)
                        .opacity(isDark ? 0.62 : 0.56)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .clear, location: 0.36),
                                    .init(color: .white.opacity(0.45), location: 0.55),
                                    .init(color: .white, location: 0.78),
                                    .init(color: .white, location: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
            }
            .allowsHitTesting(false)

            // Subtle live pulse bloom when actively listening
            if isRecordingNow {
                RadialGradient(
                    colors: [TZTheme.accent.opacity(0.28), Color.clear],
                    center: UnitPoint(x: 0.78, y: 0.50),
                    startRadius: 10,
                    endRadius: 240
                )
                .allowsHitTesting(false)
            }

            // Layer 2: Real 3D Brushed-Aluminum / Obsidian Keycap + Hairline + Crisp 2-Line Headline
            HStack(spacing: 18) {
                TZKeycapView(
                    label: compactKeycapSymbol,
                    size: .large,
                    highlighted: isRecordingNow
                )

                Rectangle()
                    .fill(isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.09))
                    .frame(width: 1, height: 54)

                VStack(alignment: .leading, spacing: 7) {
                    Text(L10n.f("home.hero.headline", triggerHint, appState.activeTriggerCompactLabel))
                        .font(.system(size: 17, weight: .bold))
                        .lineSpacing(3)
                        .foregroundStyle(TZTheme.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        let heroReady = appState.hasAnyEngineReady && appState.accessibilityGranted && appState.micAuthorized
                        let heroNearLimit = appState.isOfficialCloudTrialActive && (appState.activeCloudTrial?.isNearLimit == true)
                        let heroDotColor: Color = heroNearLimit ? TZTheme.crimson : (heroReady ? TZTheme.emerald : TZTheme.amber)
                        Circle()
                            .fill(heroDotColor)
                            .frame(width: 6.5, height: 6.5)
                            .shadow(color: heroDotColor.opacity(0.75), radius: 3.5)
                        Text(activeEngineSummaryLine)
                            .font(TZFont.mono(11, weight: .medium))
                            .foregroundStyle(TZTheme.inkSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 16)

                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        appState.selectedTab = .engines
                    }
                } label: {
                    Text(L10n.t("home.action.switchEngine"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
        }
        .frame(height: 124)
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        // Crisp 360° crystal bevel rim (Matches v2-01/02!)
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: isRecordingNow
                            ? [TZTheme.accent.opacity(0.85), TZTheme.cyan.opacity(0.65)]
                            : (isDark
                                ? [Color.white.opacity(0.24), Color.white.opacity(0.06), Color.white.opacity(0.14)]
                                : [Color.white, Color.white.opacity(0.45), Color.white.opacity(0.92)]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isRecordingNow ? 1.6 : 1.25
                )
        )
        .shadow(
            color: Color(red: 0.36, green: 0.30, blue: 0.94).opacity(isRecordingNow ? 0.30 : (isDark ? 0.30 : 0.14)),
            radius: 18,
            x: 0,
            y: 7
        )
    }

    // MARK: Contextual Engine Lifecycle Banner (Zero-Noise Activation & Low-Quota Handover)

    @ViewBuilder
    private var engineLifecycleBanner: some View {
        if appState.isOfficialCloudTrialActive,
           let trial = appState.activeCloudTrial,
           trial.isNearLimit {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TZTheme.crimson)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.f("home.banner.nearLimitTitle", trial.usedPercent))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(TZTheme.crimson)
                    Text(L10n.t("home.banner.nearLimitSubtitle"))
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
                Spacer()
                Button {
                    appState.enginePanelTargetMode = .official
                    appState.selectedTab = .engines
                } label: {
                    Text(L10n.t("home.banner.applyNewCode"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(TZTheme.crimson)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(TZTheme.crimson.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(TZTheme.crimson.opacity(0.32), lineWidth: 1))
        } else if !appState.hasAnyEngineReady && !appState.isCloudTrialEnded {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TZTheme.accent)
                    .frame(width: 30, height: 30)
                    .background(TZTheme.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("home.vip.claimTitle"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("home.vip.claimSubtitle"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                }

                Spacer()

                Button(L10n.t("home.vip.claimButton")) {
                    appState.showOnboardingSheet = true
                }
                .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(TZTheme.cardElevated)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(TZTheme.accent.opacity(0.28), lineWidth: 1))
        } else if appState.isCloudTrialLow && !appState.hasPersonalBYOKASRReady && !appState.lowTrialBannerDismissed,
                  let trial = appState.activeCloudTrial {
            let daysPart = trial.daysRemaining.map { L10n.f("home.vip.daysSuffix", $0) } ?? ""
            HStack(spacing: 10) {
                Image(systemName: "clock.badge.exclamationmark.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TZTheme.amber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.f("home.vip.lowTitle", trial.remainingPercent, Int(trial.asrRemainingMinutes.rounded()), daysPart))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("home.vip.lowSubtitle"))
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
                Spacer()
                Button(L10n.t("home.vip.guideButton")) {
                    NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                Button(L10n.t("home.action.configure")) {
                    appState.openCustomEngineSetup()
                }
                .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                Button {
                    appState.lowTrialBannerDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(TZTheme.inkMuted)
                        .padding(4)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(TZTheme.amber.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(TZTheme.amber.opacity(0.30), lineWidth: 1))
        } else if appState.isCloudTrialEnded && !appState.hasAnyEngineReady {
            HStack(spacing: 10) {
                Image(systemName: "key.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(TZTheme.amber)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("home.vip.endedTitle"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("home.vip.endedSubtitle"))
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
                Spacer()
                Button(L10n.t("home.vip.viewGuide")) {
                    NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                Button(L10n.t("home.vip.bindKeyButton")) {
                    appState.openCustomEngineSetup()
                }
                .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(TZTheme.cardElevated)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(TZTheme.amber.opacity(0.32), lineWidth: 1))
        }
    }

    // MARK: Collapsible Lightweight Try-Out Sandbox

    private var inlineSandboxCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isRecordingNow ? TZTheme.accent : TZTheme.emerald)
                    .frame(width: 7, height: 7)
                Text(isRecordingNow ? L10n.t("home.sandbox.listening") : L10n.t("home.sandbox.title"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)

                Spacer()

                if !appState.sandboxText.isEmpty {
                    Button(L10n.t("common.copy")) {
                        ContextInjector.saveToSafetyClipboard(appState.sandboxText)
                        appState.statusBanner = L10n.t("home.sandbox.copied")
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                    Button(L10n.t("common.clear")) {
                        appState.sandboxText = ""
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                }

                if !isRecordingNow {
                    Button {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            showSandbox = false
                            if appState.sandboxText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                appState.sandboxText = ""
                            }
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(TZTheme.inkMuted)
                            .frame(width: 22, height: 22)
                            .background(TZTheme.recessedWell)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }

            TZMultilineTextEditor(
                text: $appState.sandboxText,
                placeholder: L10n.t("home.sandbox.placeholder"),
                fontSize: 13.5,
                lineSpacing: 3,
                textInset: NSSize(width: 7, height: 9),
                role: .homeSandbox
            )
            .frame(height: 92)
            .background(TZTheme.recessedWell)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isRecordingNow ? TZTheme.accent.opacity(0.6) : TZTheme.cardBorder, lineWidth: 1)
            )
        }
        .tzElevatedCard(cornerRadius: 15, padding: 14, activeBorder: isRecordingNow ? TZTheme.accent.opacity(0.55) : nil)
    }

    // MARK: 3-Column DIN Alternate Metric Cards (Sparkline Overlaid Bottom-Right — ZERO Truncation!)

    private var metricsStrip: some View {
        let series = appState.recentDailySeries(days: 7)
        let savedHours = Double(appState.timeSavedMinutes) / 60.0
        let savedVal: String = appState.timeSavedMinutes >= 60
            ? String(format: "%.1f", savedHours)
            : "\(appState.timeSavedMinutes)"
        let savedUnit: String = appState.timeSavedMinutes >= 60 ? L10n.t("unit.hours") : L10n.t("unit.minutes")

        return HStack(spacing: 13) {
            metricCard(
                icon: "waveform",
                tint: TZTheme.accent,
                softTint: TZTheme.accentSoft,
                value: formatNumber(appState.totalCharactersDictated),
                unit: L10n.t("unit.chars"),
                label: L10n.t("home.metric.totalDictated"),
                sparkValues: series
            )
            metricCard(
                icon: "clock.fill",
                tint: TZTheme.emerald,
                softTint: TZTheme.emeraldSoft,
                value: savedVal,
                unit: savedUnit,
                label: L10n.t("home.metric.timeSaved"),
                sparkValues: nil
            )
            metricCard(
                icon: "bolt.fill",
                tint: TZTheme.cyan,
                softTint: TZTheme.cyanSoft,
                value: appState.averageCharactersPerMinute > 0 ? "\(appState.averageCharactersPerMinute)" : "—",
                unit: L10n.t("unit.charsPerMin"),
                label: L10n.t("home.metric.avgSpeed"),
                sparkValues: nil
            )
        }
    }

    private func metricCard(
        icon: String,
        tint: Color,
        softTint: Color,
        value: String,
        unit: String,
        label: String,
        sparkValues: [Double]?
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(softTint)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(tint.opacity(0.24), lineWidth: 0.9)
                    )
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(value)
                        .font(TZFont.metric(24))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(unit)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(label)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkMuted)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomTrailing) {
            if let sparkValues {
                TZSparklineView(values: sparkValues, tint: tint)
                    .allowsHitTesting(false)
            }
        }
        .tzElevatedCard(cornerRadius: 15, padding: 15)
    }

    // MARK: 20-Week Refined Activity Rhythm Card (Softer Cells + Clean Proportions)

    private var activityRhythmCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(L10n.t("home.rhythm.title"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.f("home.rhythm.subtitle", formatNumber(appState.todayCharactersDictated), appState.activeDaysCount))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkMuted)
                }

                Spacer()

                HStack(spacing: 4.5) {
                    Text(L10n.t("home.rhythm.less")).font(.system(size: 10.5)).foregroundStyle(TZTheme.inkMuted)
                    ForEach([0, 120, 450, 1000], id: \.self) { sample in
                        RoundedRectangle(cornerRadius: 3.2, style: .continuous)
                            .fill(TZActivityHeatmapGrid.cellColor(for: sample))
                            .frame(width: 11, height: 11)
                    }
                    Text(L10n.t("home.rhythm.more")).font(.system(size: 10.5)).foregroundStyle(TZTheme.inkMuted)
                }
            }

            TZActivityHeatmapGrid(dailyMap: appState.dailyCountMap())
        }
        .tzElevatedCard(cornerRadius: 16, padding: 18)
    }

    // MARK: Recent Dictations Card (Replaces Redundant Sidebar Shortcut Tiles!)

    private var recentDictationsCard: some View {
        let recent = Array(appState.history.prefix(3))

        return VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center) {
                Text(L10n.t("home.recent.title"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)

                Spacer()

                if !appState.history.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            appState.selectedTab = .history
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(L10n.t("home.recent.viewAll"))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            if recent.isEmpty {
                Text(L10n.t("home.recent.empty"))
                    .font(.system(size: 12))
                    .foregroundStyle(TZTheme.inkMuted)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 7) {
                    ForEach(recent) { item in
                        let displayText = item.polishedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? item.rawTranscript
                            : item.polishedText
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.timestamp, style: .relative)
                                    if !item.targetAppName.isEmpty {
                                        Text("·")
                                        Text(item.targetAppName)
                                    }
                                }
                                .font(.system(size: 10.5))
                                .foregroundStyle(TZTheme.inkMuted)

                                Text(displayText)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(TZTheme.inkPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Button(L10n.t("common.copy")) {
                                ContextInjector.saveToSafetyClipboard(displayText)
                                appState.statusBanner = L10n.t("common.copied")
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(TZTheme.recessedWell.opacity(0.65))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(TZTheme.hairline, lineWidth: 0.8)
                        )
                    }
                }
            }
        }
        .tzElevatedCard(cornerRadius: 16, padding: 16)
    }

    // MARK: Helpers

    private var compactKeycapSymbol: String {
        switch appState.triggerKey {
        case .fnKey: return "Fn"
        case .leftOption, .rightOption: return "⌥"
        case .leftCommand, .rightCommand: return "⌘"
        case .leftControl, .rightControl: return "⌃"
        case .leftShift, .rightShift: return "⇧"
        case .optionSpace: return "⌥␣"
        case .custom: return appState.customHotkey.label
        }
    }

    private var activeEngineSummaryLine: String {
        if appState.isOfficialCloudTrialActive {
            let modeText = appState.llmConfig.formattingStyle == .verbatimLocal ? L10n.t("home.engine.verbatim") : L10n.t("home.engine.smartPolish")
            let officialName = L10n.t("sidebar.badge.superVIP")
            return "\(officialName)  ·  \(modeText)"
        }
        let asr: String = {
            switch appState.llmConfig.asrProvider {
            case .volcSeedASR: return L10n.t("asr.volcSeedASR.pill")
            case .openAIWhisper: return appState.isGroqASRSelected ? "Groq Whisper" : "OpenAI ASR"
            case .localSenseVoice: return appState.senseVoiceFullFP32 ? L10n.t("home.engine.localFP32") : L10n.t("sidebar.badge.offline")
            }
        }()
        let llm: String = {
            if appState.llmConfig.formattingStyle == .verbatimLocal { return L10n.t("home.engine.verbatim") }
            return appState.llmConfig.selectedProvider.shortName
        }()
        return "\(asr)  ·  \(llm)"
    }

    private func formatNumber(_ n: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}

// MARK: - 20-Week Refined Activity Heatmap Grid (Softer Translucent Empty Cells)

struct TZActivityHeatmapGrid: View {
    let dailyMap: [Date: Int]
    private let weeks = 20
    private let daysPerWeek = 7

    var body: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())

        HStack(spacing: 5.5) {
            ForEach(0..<weeks, id: \.self) { w in
                VStack(spacing: 5.5) {
                    ForEach(0..<daysPerWeek, id: \.self) { d in
                        let offset = -((weeks - 1 - w) * 7 + (6 - d))
                        let dayDate = cal.date(byAdding: .day, value: offset, to: today) ?? today
                        let chars = dailyMap[dayDate] ?? 0
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Self.cellColor(for: chars))
                            .frame(maxWidth: .infinity)
                            .frame(height: 15)
                    }
                }
            }
        }
    }

    static func cellColor(for chars: Int) -> Color {
        if chars == 0 { return TZTheme.recessedWell.opacity(0.68) }
        if chars < 200 { return TZTheme.accent.opacity(0.32) }
        if chars < 800 { return TZTheme.accent.opacity(0.64) }
        return TZTheme.accent
    }
}

// MARK: - Reusable Quick Lexicon Fix Sheet (Used by History)

struct QuickLexiconFixSheet: View {
    let record: DictationRecord
    @Binding var term: String
    @Binding var alias: String
    let onSave: (String, String) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.t("lexicon.quickFix.title"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(TZTheme.inkMuted)
                }
                .buttonStyle(.plain)
            }

            Text(record.polishedText)
                .font(.system(size: 12))
                .foregroundStyle(TZTheme.inkSecondary)
                .lineLimit(3)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TZTheme.recessedWell)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("lexicon.quickFix.termLabel"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                TextField(L10n.t("lexicon.quickFix.termPlaceholder"), text: $term)
                    .tzRecessedInput()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("lexicon.quickFix.aliasLabel"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
                TextField(L10n.t("lexicon.quickFix.aliasPlaceholder"), text: $alias)
                    .tzRecessedInput()
            }

            HStack {
                Spacer()
                Button(L10n.t("common.cancel"), action: onCancel)
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                Button(L10n.t("lexicon.quickFix.save")) {
                    let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    onSave(trimmed, alias.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .buttonStyle(TZPrimaryButtonStyle(compact: true, capsule: false))
                .disabled(term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 400)
        .background(TZTheme.canvasBg)
    }
}
