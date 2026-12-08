import Foundation
import AppKit

/// Personalization orchestration layer on `AppState`:
/// - 3-tier hybrid learning cadence:
///   L1 Real-time (<1ms): ASR-miss/LLM-rescue immediate update & hit/domain tracking
///   L2 Volume-based (5-15ms async): incremental mine every 20 records or >=1,500 chars when idle
///   L3 Startup / 24h periodic (20-40ms async): full history profiling, 30-day decay & auto pack seeding
/// - Aggressive zero-latency background live screen/workspace harvesting
/// - Per-scene style override resolution & search-box compact post-trimming
extension AppState {
    /// Master switch toggle for Scene Enhancement & Habit Learning.
    public func setPersonalizationEnabled(_ enabled: Bool) {
        var updated = llmConfig
        guard updated.personalization.isEnabled != enabled else { return }
        updated.personalization.isEnabled = enabled
        llmConfig = updated

        if enabled {
            startDailyHabitAnalysisTimer()
            if updated.personalization.enableHabitLearning && habitStore.shouldTriggerFullAnalysis() && !history.isEmpty && !isSessionActive {
                Task { @MainActor [weak self] in
                    await self?.runHabitAnalysis(isFullAnalysis: true, showBanner: false)
                }
            }
        } else {
            habitIncrementalTask?.cancel()
            habitIncrementalTask = nil
            habitDailyTimer?.invalidate()
            habitDailyTimer = nil
            liveContextHarvester.clearAllCaches()
        }
    }

    /// Resolves the effective custom style prompt for a given `ActiveScreenContext`:
    /// Scene override (Coding / Product / Chat) -> Global `customStylePrompt` fallback.
    public func resolvedEffectiveStylePrompt(for context: ActiveScreenContext) -> String {
        guard llmConfig.personalization.isEnabled else {
            return llmConfig.normalizedCustomStylePrompt
        }
        let domain = context.sceneDomain
        let override = llmConfig.personalization.styleOverride(for: domain)
        if !override.isEmpty {
            return override
        }
        return llmConfig.normalizedCustomStylePrompt
    }

    /// Trims trailing sentence punctuation when dictating into single-line search boxes / address bars.
    public static func applySearchBoxCompactTrimIfNeeded(
        _ text: String,
        context: ActiveScreenContext,
        config: LLMConfig,
        mode: DictationMode
    ) -> String {
        guard mode == .dictate,
              config.personalization.isEnabled,
              config.personalization.enableSearchBoxCompactMode,
              context.inputKind == .searchOrSingleLine else {
            return text
        }
        var out = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only trim single-line short search queries so accidental multi-line drafts aren't mangled
        guard !out.contains("\n"), out.count <= 80 else { return text }
        let trailingPunct: Set<Character> = ["。", ".", "！", "!", "，", ","]
        while let last = out.last, trailingPunct.contains(last) {
            out.removeLast()
        }
        return out.isEmpty ? text : out
    }

    /// Schedules startup L3 profiling (3s after launch, if never run or >24h stale) and daily refresh.
    func bootstrapPersonalizationOnLaunch() {
        guard llmConfig.personalization.isEnabled,
              llmConfig.personalization.enableHabitLearning else { return }
        if habitStore.shouldTriggerFullAnalysis() && !history.isEmpty {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self,
                      self.llmConfig.personalization.isEnabled,
                      self.llmConfig.personalization.enableHabitLearning,
                      !self.isSessionActive else { return }
                await self.runHabitAnalysis(isFullAnalysis: true, showBanner: false)
            }
        }
        startDailyHabitAnalysisTimer()
    }

    private func startDailyHabitAnalysisTimer() {
        habitDailyTimer?.invalidate()
        habitDailyTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.llmConfig.personalization.isEnabled,
                      self.llmConfig.personalization.enableHabitLearning,
                      !self.isSessionActive,
                      !self.history.isEmpty,
                      self.habitStore.shouldTriggerFullAnalysis() else {
                    return
                }
                await self.runHabitAnalysis(isFullAnalysis: true, showBanner: false)
            }
        }
    }

    /// Handles foreground app switch: triggers debounced background live identifier harvesting
    /// when `enableLiveScreenContext` is enabled and the app is not privacy-excluded.
    func handlePersonalizationAppDidSwitch(to runningApp: NSRunningApplication?) {
        guard llmConfig.personalization.isEnabled,
              llmConfig.personalization.enableLiveScreenContext,
              let app = runningApp,
              !isSessionActive else {
            return
        }
        let bundleID = app.bundleIdentifier ?? ""
        let appName = app.localizedName ?? ""
        guard bundleID != Bundle.main.bundleIdentifier else { return }
        let excluded = llmConfig.personalization.privacyExcludedBundleIDs
        liveContextHarvester.scheduleBackgroundHarvest(
            pid: app.processIdentifier,
            bundleID: bundleID,
            appName: appName,
            userExcluded: excluded
        ) { [weak self] harvestedApp, terms in
            Task { @MainActor [weak self] in
                self?.habitStore.updateLiveHarvestPreview(appName: harvestedApp, terms: terms)
            }
        }
    }

    /// L1 + L2 hook fired right after a dictation finishes and is appended to `history`.
    func handleCompletedDictationForPersonalization(
        record: DictationRecord,
        activeDomain: SceneDomain
    ) {
        guard llmConfig.personalization.isEnabled,
              llmConfig.personalization.enableHabitLearning else { return }

        // L1 Real-time (<1ms): capture high-confidence ASR-miss/LLM-rescue pairs immediately!
        if record.mode == .dictate && !record.rawTranscript.isEmpty && record.rawTranscript != record.polishedText {
            let rescuedPairs = PersonalHabitProfiler.extractRescuedPairs(
                raw: record.rawTranscript,
                polished: record.polishedText
            )
            for pair in rescuedPairs {
                // Immediately enrich existing entries (updating `missRescueCount` + alias);
                // new terms wait for L2/L3 multi-occurrence confirmation unless already known.
                _ = lexiconStore.recordRescuedPair(
                    wrong: pair.wrong,
                    corrected: pair.corrected,
                    domain: activeDomain,
                    promoteImmediately: false
                )
            }
        }

        // L2 Volume-based trigger: every 20 records or >= 1,500 chars -> debounced idle incremental mine
        habitStore.noteNewCompletedDictation(characterCount: record.characterCount)
        if habitStore.shouldTriggerIncrementalMine {
            scheduleIncrementalHabitMine()
        }
    }

    private func scheduleIncrementalHabitMine() {
        habitIncrementalTask?.cancel()
        habitIncrementalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, let self, !self.isSessionActive else { return }
            await self.runHabitAnalysis(isFullAnalysis: false, showBanner: false)
        }
    }

    /// Executes background on-device habit profiling & dual-tier term mining (never blocks main thread).
    public func runHabitAnalysis(isFullAnalysis: Bool = true, showBanner: Bool = true) async {
        guard !habitStore.isAnalyzing else { return }
        let recordsSnapshot = history
        guard !recordsSnapshot.isEmpty else {
            if showBanner {
                statusBanner = L10n.t("personalization.analysis.emptyHistory")
            }
            return
        }

        habitStore.beginAnalysisUI()
        let entriesSnapshot = lexiconStore.entries
        let dismissedSnapshot = habitStore.dismissedTerms

        let output = await Task.detached(priority: .utility) {
            PersonalHabitProfiler.analyze(
                records: recordsSnapshot,
                existingEntries: entriesSnapshot,
                dismissedTerms: dismissedSnapshot
            )
        }.value

        let result = habitStore.applyMiningOutput(
            output,
            into: lexiconStore,
            isFullAnalysis: isFullAnalysis
        )

        // First-time automatic seeding of strongly matching domain packs (user can toggle freely anytime)
        if !llmConfig.personalization.hasAutoSeededPacks && !output.profile.recommendedPacks.isEmpty {
            var updated = llmConfig
            updated.personalization.enabledDomainPacks = output.profile.recommendedPacks
            updated.personalization.hasAutoSeededPacks = true
            llmConfig = updated
        }

        if showBanner {
            statusBanner = L10n.f(
                "personalization.analysis.bannerDone",
                output.profile.analyzedRecordCount,
                result.promoted,
                result.pending
            )
        }
    }

    public func toggleDomainPack(_ pack: DomainPackID) {
        var updated = llmConfig
        updated.personalization.toggleDomainPack(pack)
        llmConfig = updated
    }

    public func addPrivacyExcludedApp(_ identifier: String) {
        let clean = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var updated = llmConfig
        if !updated.personalization.privacyExcludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            updated.personalization.privacyExcludedBundleIDs.append(clean)
            llmConfig = updated
            liveContextHarvester.clearAllCaches()
        }
    }

    public func removePrivacyExcludedApp(_ identifier: String) {
        var updated = llmConfig
        updated.personalization.privacyExcludedBundleIDs.removeAll { $0.caseInsensitiveCompare(identifier) == .orderedSame }
        llmConfig = updated
    }

    public func acceptDiscoveredCandidate(_ candidate: DiscoveredTermCandidate) {
        habitStore.acceptCandidate(candidate, into: lexiconStore)
        statusBanner = L10n.f("personalization.candidate.acceptedBanner", candidate.term)
    }

    public func acceptAllDiscoveredCandidates() {
        let added = habitStore.acceptAllCandidates(into: lexiconStore)
        if added > 0 {
            statusBanner = L10n.f("personalization.candidate.acceptedAllBanner", added)
        }
    }

    public func dismissDiscoveredCandidate(_ candidate: DiscoveredTermCandidate) {
        habitStore.dismissCandidate(candidate)
    }

    public func distillPastedCorpus(_ rawCorpus: String) async {
        let key = KeychainHelper.loadAPIKey(for: llmConfig.selectedProvider)
        do {
            let extracted = try await polishEngine.distillTermsFromRawCorpus(
                corpusText: rawCorpus,
                config: llmConfig,
                apiKey: key
            )
            let count = lexiconStore.bulkUpsert(extracted)
            statusBanner = "智能蒸馏完成：新增 \(count) 个专属词条（总词库 \(lexiconStore.entries.count) 词）"
        } catch {
            statusBanner = "蒸馏失败：\(error.localizedDescription)"
        }
    }
}
