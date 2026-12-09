import Foundation
import Combine

/// Persisted on-device store for Personal Habit Profile, pending discovered candidates,
/// dismissed terms, and 3-tier hybrid learning cadence state (L1 realtime / L2 volume / L3 daily).
@MainActor
public final class HabitProfileStore: ObservableObject {
    @Published public private(set) var profile: PersonalHabitProfile = .empty
    @Published public private(set) var pendingCandidates: [DiscoveredTermCandidate] = []
    @Published public private(set) var isAnalyzing: Bool = false
    @Published public private(set) var lastAnalysisSummary: String = ""
    @Published public private(set) var lastLiveHarvestSummary: String = ""
    @Published public private(set) var lastLiveHarvestTerms: [String] = []

    public private(set) var dismissedTerms: Set<String> = []
    public private(set) var recordsSinceLastMine: Int = 0
    public private(set) var charsSinceLastMine: Int = 0
    public private(set) var lastFullAnalysisAt: Date? = nil

    public static let incrementalRecordThreshold = 20
    public static let incrementalCharThreshold = 1500
    public static let fullAnalysisIntervalSeconds: TimeInterval = 86_400

    private let storageURL: URL

    private struct PersistedPayload: Codable {
        var profile: PersonalHabitProfile
        var pendingCandidates: [DiscoveredTermCandidate]
        var dismissedTerms: [String]
        var recordsSinceLastMine: Int
        var charsSinceLastMine: Int
        var lastFullAnalysisAt: Date?
    }

    public init(customStorageURL: URL? = nil) {
        if let customStorageURL {
            self.storageURL = customStorageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            let dir = appSupport.appendingPathComponent("TypeZero", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.storageURL = dir.appendingPathComponent("habit_profile.json")
        }
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode(PersistedPayload.self, from: data) else {
            return
        }
        self.profile = decoded.profile
        self.pendingCandidates = decoded.pendingCandidates
        self.dismissedTerms = Set(decoded.dismissedTerms.map { $0.lowercased() })
        self.recordsSinceLastMine = decoded.recordsSinceLastMine
        self.charsSinceLastMine = decoded.charsSinceLastMine
        self.lastFullAnalysisAt = decoded.lastFullAnalysisAt
    }

    public func save() {
        let payload = PersistedPayload(
            profile: profile,
            pendingCandidates: pendingCandidates,
            dismissedTerms: Array(dismissedTerms).sorted(),
            recordsSinceLastMine: recordsSinceLastMine,
            charsSinceLastMine: charsSinceLastMine,
            lastFullAnalysisAt: lastFullAnalysisAt
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }

    public func noteNewCompletedDictation(characterCount: Int) {
        recordsSinceLastMine += 1
        charsSinceLastMine += max(1, characterCount)
    }

    public var shouldTriggerIncrementalMine: Bool {
        recordsSinceLastMine >= Self.incrementalRecordThreshold
            || charsSinceLastMine >= Self.incrementalCharThreshold
    }

    public func shouldTriggerFullAnalysis(now: Date = Date()) -> Bool {
        guard let last = lastFullAnalysisAt else { return true }
        return now.timeIntervalSince(last) >= Self.fullAnalysisIntervalSeconds
    }

    public func updateLiveHarvestPreview(appName: String, terms: [String]) {
        lastLiveHarvestTerms = Array(terms.prefix(12))
        if terms.isEmpty {
            lastLiveHarvestSummary = ""
        } else {
            lastLiveHarvestSummary = appName
        }
    }

    public func beginAnalysisUI() {
        isAnalyzing = true
    }

    public func applyMiningOutput(
        _ output: PersonalHabitProfiler.MiningOutput,
        into lexiconStore: PersonalLexiconStore,
        isFullAnalysis: Bool,
        now: Date = Date()
    ) -> (promoted: Int, pending: Int) {
        var newlyPromoted = 0

        for enrichment in output.existingEnrichments {
            _ = lexiconStore.upsertDiscoveredTerm(
                term: enrichment.term,
                aliases: enrichment.aliases,
                domain: enrichment.domain,
                frequency: enrichment.frequency,
                rescueCount: enrichment.rescueCount,
                source: .historyMined,
                now: now,
                deferSave: true
            )
        }

        for promo in output.autoPromotions {
            if lexiconStore.upsertDiscoveredTerm(
                term: promo.term,
                aliases: promo.aliases,
                domain: promo.domain,
                frequency: promo.frequency,
                rescueCount: promo.rescueCount,
                source: .historyMined,
                now: now,
                deferSave: true
            ) {
                newlyPromoted += 1
            }
        }
        if !output.existingEnrichments.isEmpty || !output.autoPromotions.isEmpty {
            lexiconStore.save()
        }

        let currentLexiconLower = Set(lexiconStore.entries.map { $0.term.lowercased() })
        self.pendingCandidates = output.pendingCandidates.filter { cand in
            let lower = cand.term.lowercased()
            return !currentLexiconLower.contains(lower) && !dismissedTerms.contains(lower)
        }

        var updatedProfile = output.profile
        updatedProfile.autoPromotedCount = max(updatedProfile.autoPromotedCount, newlyPromoted)
        self.profile = updatedProfile
        self.recordsSinceLastMine = 0
        self.charsSinceLastMine = 0
        if isFullAnalysis {
            self.lastFullAnalysisAt = now
        }
        self.isAnalyzing = false
        self.lastAnalysisSummary = L10n.f(
            "personalization.analysis.doneSummary",
            output.profile.analyzedRecordCount,
            newlyPromoted,
            self.pendingCandidates.count
        )
        save()
        return (newlyPromoted, self.pendingCandidates.count)
    }

    public func acceptCandidate(_ candidate: DiscoveredTermCandidate, into lexiconStore: PersonalLexiconStore) {
        _ = lexiconStore.upsertDiscoveredTerm(
            term: candidate.term,
            aliases: candidate.aliases,
            domain: candidate.domain,
            frequency: max(2, candidate.frequency),
            rescueCount: candidate.rescueCount,
            source: .historyMined
        )
        pendingCandidates.removeAll { $0.id == candidate.id || $0.term.caseInsensitiveCompare(candidate.term) == .orderedSame }
        save()
    }

    @discardableResult
    public func acceptAllCandidates(into lexiconStore: PersonalLexiconStore) -> Int {
        let batch = pendingCandidates
        guard !batch.isEmpty else { return 0 }
        var added = 0
        for cand in batch {
            if lexiconStore.upsertDiscoveredTerm(
                term: cand.term,
                aliases: cand.aliases,
                domain: cand.domain,
                frequency: max(2, cand.frequency),
                rescueCount: cand.rescueCount,
                source: .historyMined,
                deferSave: true
            ) {
                added += 1
            }
        }
        lexiconStore.save()
        pendingCandidates.removeAll()
        save()
        return added
    }

    public func dismissCandidate(_ candidate: DiscoveredTermCandidate) {
        dismissedTerms.insert(candidate.term.lowercased())
        pendingCandidates.removeAll { $0.id == candidate.id || $0.term.caseInsensitiveCompare(candidate.term) == .orderedSame }
        save()
    }

    public func dismissAllCandidates() {
        for cand in pendingCandidates {
            dismissedTerms.insert(cand.term.lowercased())
        }
        pendingCandidates.removeAll()
        save()
    }
}
