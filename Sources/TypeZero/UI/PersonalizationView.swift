import SwiftUI
import AppKit

// MARK: - Scene Enhancement & Habit Learning Workbench ("场景增强/习惯学习")

struct PersonalizationView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var habitStore: HabitProfileStore
    @ObservedObject var lexiconStore: PersonalLexiconStore
    @Environment(\.colorScheme) private var scheme

    @State private var newExclusionInput: String = ""
    @State private var editingStyleDomain: SceneDomain? = nil
    @State private var draftSceneStyle: String = ""

    private var config: PersonalizationConfig {
        appState.llmConfig.personalization
    }

    private var isMasterEnabled: Bool {
        config.isEnabled
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerBar
            masterSwitchCard

            VStack(alignment: .leading, spacing: 16) {
                habitProfileCard
                if !habitStore.pendingCandidates.isEmpty {
                    pendingCandidatesCard
                }
                domainPacksSection
                liveContextAndPrivacySection
                sceneStyleOverridesSection
            }
            .opacity(isMasterEnabled ? 1.0 : 0.42)
            .saturation(isMasterEnabled ? 1.0 : 0.14)
            .allowsHitTesting(isMasterEnabled)
            .disabled(!isMasterEnabled)
            .animation(.easeInOut(duration: 0.22), value: isMasterEnabled)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(L10n.t("sidebar.personalization"))
                        .font(TZFont.title(24))
                        .foregroundStyle(TZTheme.inkPrimary)

                    HStack(spacing: 4) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(L10n.t("personalization.badge.localOnly"))
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(TZTheme.emerald)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(TZTheme.emeraldSoft)
                    .clipShape(Capsule())
                }

                Text(L10n.t("personalization.subtitle"))
                    .font(.system(size: 12))
                    .foregroundStyle(TZTheme.inkSecondary)
            }

            Spacer()

            Button {
                Task {
                    await appState.runHabitAnalysis(isFullAnalysis: true, showBanner: true)
                }
            } label: {
                HStack(spacing: 5) {
                    if habitStore.isAnalyzing {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.72)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(habitStore.isAnalyzing ? L10n.t("personalization.action.analyzing") : L10n.t("personalization.action.analyzeNow"))
                }
            }
            .buttonStyle(TZPrimaryButtonStyle(compact: true, capsule: true))
            .opacity(isMasterEnabled ? 1.0 : 0.42)
            .saturation(isMasterEnabled ? 1.0 : 0.14)
            .disabled(!isMasterEnabled || habitStore.isAnalyzing || appState.history.isEmpty)
            .animation(.easeInOut(duration: 0.22), value: isMasterEnabled)
        }
    }

    // MARK: - Master Toggle Card

    private var masterSwitchCard: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isMasterEnabled ? TZTheme.accent : TZTheme.recessedWell)
                    .frame(width: 40, height: 40)
                Image(systemName: isMasterEnabled ? "sparkles" : "moon.zzz.fill")
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(isMasterEnabled ? Color.white : TZTheme.inkMuted)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(L10n.t("personalization.master.title"))
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)

                    HStack(spacing: 4.5) {
                        Circle()
                            .fill(isMasterEnabled ? TZTheme.emerald : TZTheme.inkMuted.opacity(0.65))
                            .frame(width: 6.5, height: 6.5)
                        Text(isMasterEnabled ? L10n.t("personalization.master.onBadge") : L10n.t("personalization.master.offBadge"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isMasterEnabled ? TZTheme.emerald : TZTheme.inkMuted)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(isMasterEnabled ? TZTheme.emeraldSoft : TZTheme.recessedWell)
                    .clipShape(Capsule())
                }

                Text(isMasterEnabled ? L10n.t("personalization.master.onDesc") : L10n.t("personalization.master.offDesc"))
                    .font(.system(size: 11.8))
                    .foregroundStyle(isMasterEnabled ? TZTheme.inkSecondary : TZTheme.inkMuted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 10)

            Toggle("", isOn: Binding(
                get: { isMasterEnabled },
                set: { newValue in
                    withAnimation(.easeInOut(duration: 0.22)) {
                        if !newValue {
                            editingStyleDomain = nil
                        }
                        appState.setPersonalizationEnabled(newValue)
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.regular)
            .scaleEffect(1.12)
            .tint(TZTheme.accent)
            .padding(.trailing, 4)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(
            isMasterEnabled
                ? TZTheme.accentSoft.opacity(scheme == .dark ? 0.24 : 0.45)
                : TZTheme.cardElevated
        )
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(
                    isMasterEnabled ? TZTheme.accent.opacity(0.45) : TZTheme.cardBorder,
                    lineWidth: isMasterEnabled ? 1.2 : 1
                )
        )
        .animation(.easeInOut(duration: 0.22), value: isMasterEnabled)
    }

    // MARK: - Block 1: Personal Habit Profile

    private var habitProfileCard: some View {
        let profile = habitStore.profile
        let hasProfile = profile.analyzedRecordCount > 0 && !profile.domainStats.isEmpty

        return TZGroupedSection(title: L10n.t("personalization.section.profile")) {
            if hasProfile {
                Text(L10n.f("personalization.profile.analyzedMeta", profile.analyzedRecordCount, profile.analyzedCharacterCount))
                    .font(TZFont.mono(10.5))
                    .foregroundStyle(TZTheme.inkMuted)
            } else {
                Text(L10n.t("personalization.profile.cadenceHint"))
                    .font(.system(size: 11))
                    .foregroundStyle(TZTheme.inkMuted)
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                if hasProfile {
                    // Horizontal stacked share bar
                    GeometryReader { geo in
                        HStack(spacing: 2) {
                            ForEach(profile.domainStats) { stat in
                                let width = max(8, geo.size.width * CGFloat(stat.share))
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(color(for: stat.domain))
                                    .frame(width: width, height: 10)
                            }
                        }
                    }
                    .frame(height: 10)

                    // Domain breakdown pills
                    HStack(spacing: 10) {
                        ForEach(profile.domainStats) { stat in
                            let pct = Int((stat.share * 100.0).rounded())
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(color(for: stat.domain))
                                        .frame(width: 7, height: 7)
                                    Text(stat.domain.shortLabel)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(TZTheme.inkPrimary)
                                    Spacer(minLength: 4)
                                    Text("\(pct)%")
                                        .font(TZFont.mono(11.5, weight: .bold))
                                        .foregroundStyle(color(for: stat.domain))
                                }

                                Text(stat.topApps.isEmpty ? "\(stat.recordCount) 条" : stat.topApps.prefix(2).joined(separator: " · "))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(TZTheme.inkMuted)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8.5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(TZTheme.recessedWell.opacity(0.85))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }

                    // Key learning telemetry strip
                    HStack(spacing: 16) {
                        statMicroBadge(
                            icon: "arrow.up.forward.circle.fill",
                            tint: TZTheme.accent,
                            label: L10n.f("personalization.profile.autoPromoted", minedLexiconCount)
                        )
                        statMicroBadge(
                            icon: "wand.and.stars",
                            tint: TZTheme.emerald,
                            label: L10n.f("personalization.profile.rescuedCount", totalRescuedLexiconCount)
                        )
                        Spacer()
                        Text(L10n.t("personalization.profile.decayNote"))
                            .font(.system(size: 11))
                            .foregroundStyle(TZTheme.inkMuted)
                    }
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(TZTheme.accent)
                            .frame(width: 38, height: 38)
                            .background(TZTheme.accentSoft)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(L10n.t("personalization.profile.emptyTitle"))
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(TZTheme.inkPrimary)
                            Text(L10n.t("personalization.profile.emptySubtitle"))
                                .font(.system(size: 11.8))
                                .foregroundStyle(TZTheme.inkSecondary)
                        }
                        Spacer()
                    }
                }
            }
            .padding(14)
        }
    }

    private var minedLexiconCount: Int {
        lexiconStore.entries.filter { $0.source == .historyMined || $0.source == .autoLearned }.count
    }

    private var totalRescuedLexiconCount: Int {
        lexiconStore.entries.filter { $0.missRescueCount > 0 }.count
    }

    private func statMicroBadge(icon: String, tint: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(TZTheme.inkSecondary)
        }
    }

    // MARK: - Block 2: Pending Discovered Candidates

    private var pendingCandidatesCard: some View {
        TZGroupedSection(title: L10n.f("personalization.section.pending", habitStore.pendingCandidates.count)) {
            HStack(spacing: 8) {
                Button(L10n.t("personalization.action.acceptAll")) {
                    appState.acceptAllDiscoveredCandidates()
                }
                .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))

                Button(L10n.t("personalization.action.dismissAll")) {
                    habitStore.dismissAllCandidates()
                }
                .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
            }
        } content: {
            VStack(spacing: 0) {
                ForEach(Array(habitStore.pendingCandidates.prefix(8).enumerated()), id: \.element.id) { idx, cand in
                    HStack(spacing: 10) {
                        Text(cand.term)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)

                        Text(cand.domain.shortLabel)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(color(for: cand.domain))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(color(for: cand.domain).opacity(0.14))
                            .clipShape(Capsule())

                        if !cand.aliases.isEmpty {
                            Text("← \(cand.aliases.prefix(2).joined(separator: " / "))")
                                .font(.system(size: 11))
                                .foregroundStyle(TZTheme.inkSecondary)
                                .lineLimit(1)
                        }

                        Spacer()

                        Text(L10n.f("personalization.candidate.meta", cand.frequency, max(1, cand.distinctDays)))
                            .font(TZFont.mono(10.5))
                            .foregroundStyle(TZTheme.inkMuted)

                        Button(L10n.t("personalization.action.accept")) {
                            appState.acceptDiscoveredCandidate(cand)
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                        Button {
                            appState.dismissDiscoveredCandidate(cand)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(TZTheme.inkMuted)
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9.5)

                    if idx < min(8, habitStore.pendingCandidates.count) - 1 {
                        TZHairline(leadingInset: 14)
                    }
                }
            }
        }
    }

    // MARK: - Block 3: Curated Domain Packs (2x2 Grid)

    private var domainPacksSection: some View {
        let recommended = Set(habitStore.profile.recommendedPacks)
        let columns = [GridItem(.flexible(), spacing: 11), GridItem(.flexible(), spacing: 11)]

        return TZGroupedSection(title: L10n.t("personalization.section.packs")) {
            Text(L10n.f("personalization.packs.activeCount", config.enabledDomainPacks.count))
                .font(TZFont.mono(10.5))
                .foregroundStyle(TZTheme.inkMuted)
        } content: {
            LazyVGrid(columns: columns, spacing: 11) {
                ForEach(DomainPackID.allCases) { pack in
                    domainPackCard(pack, isRecommended: recommended.contains(pack))
                }
            }
            .padding(13)
        }
    }

    private func domainPackCard(_ pack: DomainPackID, isRecommended: Bool) -> some View {
        let isEnabled = config.isPackEnabled(pack)
        let preview = DomainPackCatalog.samplePreviewTerms(for: pack, limit: 5).joined(separator: " · ")
        let termCount = DomainPackCatalog.terms(for: pack).count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: pack.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isEnabled ? TZTheme.accent : TZTheme.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(isEnabled ? TZTheme.accentSoft : TZTheme.recessedWell)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(pack.localizedTitle)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .lineLimit(1)
                        if isRecommended {
                            Text(L10n.t("personalization.badge.recommended"))
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(TZTheme.accent)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(TZTheme.accentSoft)
                                .clipShape(Capsule())
                        }
                    }
                    Text(L10n.f("personalization.packs.termCount", termCount))
                        .font(TZFont.mono(10))
                        .foregroundStyle(TZTheme.inkMuted)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { isEnabled },
                    set: { _ in appState.toggleDomainPack(pack) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            Text(pack.localizedDescription)
                .font(.system(size: 11.5))
                .foregroundStyle(TZTheme.inkSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Text(preview)
                .font(TZFont.mono(10))
                .foregroundStyle(TZTheme.inkMuted)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isEnabled ? TZTheme.accentSoft.opacity(scheme == .dark ? 0.22 : 0.42) : TZTheme.recessedWell.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isEnabled ? TZTheme.accent.opacity(0.40) : TZTheme.hairline, lineWidth: 1)
        )
    }

    // MARK: - Block 4: Learning Switches, Live Screen Context & Privacy Guard

    private var liveContextAndPrivacySection: some View {
        TZGroupedSection(title: L10n.t("personalization.section.controls")) {
            if !habitStore.lastLiveHarvestTerms.isEmpty {
                Text(L10n.f("personalization.live.lastCaptured", habitStore.lastLiveHarvestSummary, habitStore.lastLiveHarvestTerms.count))
                    .font(TZFont.mono(10))
                    .foregroundStyle(TZTheme.emerald)
            }
        } content: {
            VStack(alignment: .leading, spacing: 0) {
                controlToggleRow(
                    title: L10n.t("personalization.toggle.habitLearning.title"),
                    subtitle: L10n.t("personalization.toggle.habitLearning.desc"),
                    isOn: Binding(
                        get: { appState.llmConfig.personalization.enableHabitLearning },
                        set: { newValue in
                            var updated = appState.llmConfig
                            updated.personalization.enableHabitLearning = newValue
                            appState.llmConfig = updated
                        }
                    )
                )

                TZHairline(leadingInset: 14)

                controlToggleRow(
                    title: L10n.t("personalization.toggle.liveContext.title"),
                    subtitle: L10n.t("personalization.toggle.liveContext.desc"),
                    isOn: Binding(
                        get: { appState.llmConfig.personalization.enableLiveScreenContext },
                        set: { newValue in
                            var updated = appState.llmConfig
                            updated.personalization.enableLiveScreenContext = newValue
                            appState.llmConfig = updated
                            if !newValue {
                                appState.liveContextHarvester.clearAllCaches()
                            }
                        }
                    )
                )

                TZHairline(leadingInset: 14)

                controlToggleRow(
                    title: L10n.t("personalization.toggle.searchCompact.title"),
                    subtitle: L10n.t("personalization.toggle.searchCompact.desc"),
                    isOn: Binding(
                        get: { appState.llmConfig.personalization.enableSearchBoxCompactMode },
                        set: { newValue in
                            var updated = appState.llmConfig
                            updated.personalization.enableSearchBoxCompactMode = newValue
                            appState.llmConfig = updated
                        }
                    )
                )

                TZHairline(leadingInset: 14)

                // Privacy Exclusion List
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.raised.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(TZTheme.amber)
                        Text(L10n.t("personalization.privacy.title"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        Spacer()
                        Text(L10n.t("personalization.privacy.builtInNote"))
                            .font(.system(size: 11))
                            .foregroundStyle(TZTheme.inkMuted)
                    }

                    HStack(spacing: 8) {
                        TextField(L10n.t("personalization.privacy.placeholder"), text: $newExclusionInput)
                            .tzRecessedInput(compact: true)
                            .onSubmit {
                                appState.addPrivacyExcludedApp(newExclusionInput)
                                newExclusionInput = ""
                            }

                        Button(L10n.t("personalization.privacy.addBtn")) {
                            appState.addPrivacyExcludedApp(newExclusionInput)
                            newExclusionInput = ""
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                        .disabled(newExclusionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if !config.privacyExcludedBundleIDs.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(config.privacyExcludedBundleIDs, id: \.self) { item in
                                HStack(spacing: 4) {
                                    Text(item)
                                        .font(TZFont.mono(10.5))
                                        .foregroundStyle(TZTheme.inkPrimary)
                                    Button {
                                        appState.removePrivacyExcludedApp(item)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(TZTheme.inkMuted)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(TZTheme.recessedWell)
                                .clipShape(Capsule())
                            }
                            Spacer()
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private func controlToggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11.5)
    }

    // MARK: - Block 5: Per-Scene Style Overrides

    private var sceneStyleOverridesSection: some View {
        TZGroupedSection(title: L10n.t("personalization.section.sceneStyles")) {
            Button(L10n.t("personalization.action.openStyleTab")) {
                appState.selectedTab = .style
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(TZTheme.accent)
            .buttonStyle(.plain)
        } content: {
            VStack(spacing: 0) {
                ForEach(Array(SceneDomain.styleOverridableDomains.enumerated()), id: \.element.id) { idx, domain in
                    sceneStyleRow(domain)
                    if idx < SceneDomain.styleOverridableDomains.count - 1 {
                        TZHairline(leadingInset: 14)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sceneStyleRow(_ domain: SceneDomain) -> some View {
        let savedOverride = config.styleOverride(for: domain)
        let isEditing = (editingStyleDomain == domain)

        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Image(systemName: domain.icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(color(for: domain))
                    .frame(width: 26, height: 26)
                    .background(color(for: domain).opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(domain.localizedTitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(savedOverride.isEmpty ? L10n.t("personalization.sceneStyle.followGlobal") : savedOverride)
                        .font(.system(size: 11.2))
                        .foregroundStyle(savedOverride.isEmpty ? TZTheme.inkMuted : TZTheme.inkSecondary)
                        .lineLimit(1)
                }

                Spacer()

                if !isEditing {
                    Button(savedOverride.isEmpty ? L10n.t("personalization.sceneStyle.customize") : L10n.t("common.edit")) {
                        draftSceneStyle = savedOverride
                        withAnimation(.easeOut(duration: 0.14)) {
                            editingStyleDomain = domain
                        }
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                }
            }

            if isEditing {
                VStack(alignment: .leading, spacing: 8) {
                    TZMultilineTextEditor(
                        text: $draftSceneStyle,
                        placeholder: domain.recommendedStylePresetPrompt,
                        fontSize: 12.5,
                        lineSpacing: 3,
                        maxLength: LLMConfig.maxCustomStylePromptLength,
                        textInset: NSSize(width: 6, height: 8),
                        role: .standard
                    )
                    .frame(height: 82)
                    .background(TZTheme.recessedWell)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(TZTheme.hairline, lineWidth: 1))

                    HStack(spacing: 8) {
                        Button(L10n.t("personalization.sceneStyle.useRecommended")) {
                            draftSceneStyle = domain.recommendedStylePresetPrompt
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                        if !savedOverride.isEmpty {
                            Button(L10n.t("personalization.sceneStyle.resetGlobal")) {
                                var updated = appState.llmConfig
                                updated.personalization.setStyleOverride("", for: domain)
                                appState.llmConfig = updated
                                editingStyleDomain = nil
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                        }

                        Spacer()

                        Button(L10n.t("common.cancel")) {
                            editingStyleDomain = nil
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                        Button(L10n.t("common.save")) {
                            var updated = appState.llmConfig
                            updated.personalization.setStyleOverride(draftSceneStyle, for: domain)
                            appState.llmConfig = updated
                            editingStyleDomain = nil
                            appState.statusBanner = L10n.f("personalization.sceneStyle.savedBanner", domain.shortLabel)
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func color(for domain: SceneDomain) -> Color {
        switch domain {
        case .coding: return TZTheme.accent
        case .product: return TZTheme.cyan
        case .chat: return TZTheme.emerald
        case .general: return TZTheme.amber
        }
    }
}
