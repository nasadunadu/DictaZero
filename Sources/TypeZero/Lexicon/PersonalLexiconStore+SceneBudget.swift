import Foundation

extension PersonalLexiconStore {
    /// 30-day half-life exponential decay (`ln(2) / 30 ≈ 0.0231049`).
    /// Pinned core entries (`weight >= 9`) never decay below `0.80`; normal entries floor at `0.15`.
    public static func timeDecayMultiplier(
        lastHitAt: Date?,
        createdAt: Date,
        isPinned: Bool,
        now: Date = Date()
    ) -> Double {
        let reference = lastHitAt ?? createdAt
        let deltaDays = max(0.0, now.timeIntervalSince(reference) / 86_400.0)
        let raw = exp(-0.0231049 * deltaDays)
        return isPinned ? max(0.80, raw) : max(0.15, raw)
    }

    /// Computes dynamic priority score combining scene affinity, decayed usage frequency,
    /// ASR-miss rescue urgency, manual pinning, and live context hint hit.
    public static func dynamicEntryScore(
        _ entry: LexiconEntry,
        activeDomain: SceneDomain,
        contextHintLower: String,
        allowCodingBridge: Bool,
        now: Date = Date()
    ) -> Double {
        let isPinned = entry.weight >= 9
        let decay = timeDecayMultiplier(
            lastHitAt: entry.lastHitAt,
            createdAt: entry.createdAt,
            isPinned: isPinned,
            now: now
        )
        let termLower = entry.term.lowercased()
        let contextBoost: Double = (!contextHintLower.isEmpty && contextHintLower.contains(termLower)) ? 110.0 : 0.0
        let baseWeight: Double = Double(entry.weight) * (isPinned ? 11.0 : 8.5)
        let decayedHits: Double = min(Double(entry.hitCount) * 3.0 * decay, 42.0)
        let rescueUrgency: Double = min(Double(entry.missRescueCount) * 7.5 * max(0.45, decay), 52.0)

        let sceneDelta: Double = {
            if entry.domains.isEmpty {
                // Global entry: slight boost if its legacy category aligns with active domain
                if let inferred = SceneContextClassifier.inferredCategoryDomain(for: entry.category) {
                    if inferred == activeDomain { return 26.0 }
                    if activeDomain == .chat && inferred == .coding && !allowCodingBridge && !isPinned {
                        return -38.0
                    }
                }
                return 14.0
            }
            if entry.domains.contains(activeDomain) {
                return 68.0
            }
            if allowCodingBridge && entry.domains.contains(.coding) {
                return 32.0
            }
            if activeDomain == .chat && entry.domains == [.coding] && !isPinned {
                return -120.0
            }
            return -22.0
        }()

        return contextBoost + baseWeight + decayedHits + rescueUrgency + sceneDelta
    }

    /// 4-Tier Quota-Allocated Scene-Aware ASR Hotwords (`<= 65` high-signal terms for Seed-ASR 2.0 200-token window):
    /// - Tier L0 (up to 10): Live screen/workspace/clipboard identifiers
    /// - Tier L1 (up to 28): Active-scene personal high-frequency & high-rescue entries
    /// - Tier L2 (up to 17): Global pinned & cross-scene personal core entries
    /// - Tier L3 (up to 10): Enabled domain pack terms matching active (or bridged) scene
    /// Unused slots in any tier roll over cleanly to preserve full high-signal coverage.
    public static func rankSceneHotwords(
        from entries: [LexiconEntry],
        activeDomain: SceneDomain,
        contextHint: String = "",
        liveTerms: [String] = [],
        enabledPacks: [DomainPackID] = [],
        recentContextTexts: [String] = [],
        limit: Int = 65,
        now: Date = Date()
    ) -> [String] {
        guard limit > 0 else { return [] }
        let allowCodingBridge = (activeDomain == .coding) || SceneContextClassifier.hasRecentCodingTopicBridge(recentContextTexts)
        let hintLower = contextHint.lowercased()

        var result: [String] = []
        result.reserveCapacity(limit)
        var seenLower = Set<String>()

        @discardableResult
        func appendUnique(_ rawWord: String, maxAllowed: Int) -> Bool {
            guard result.count < maxAllowed, result.count < limit else { return false }
            let w = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
            guard w.count >= 2, w.count <= 24 else { return false }
            let lower = w.lowercased()
            guard !seenLower.contains(lower), !isCommonHotwordNoise(lower) else { return false }
            seenLower.insert(lower)
            result.append(w)
            return true
        }

        // --- Tier L0: Live screen / workspace / clipboard identifiers (quota 10) ---
        let l0Cap = min(limit, 10)
        for term in liveTerms {
            if result.count >= l0Cap { break }
            appendUnique(term, maxAllowed: l0Cap)
        }
        if !contextHint.isEmpty && result.count < l0Cap {
            if let regex = try? NSRegularExpression(pattern: #"(?<![A-Za-z])(?:[A-Z]{2,10}|[A-Z][A-Za-z0-9._-]{2,18})(?![A-Za-z])"#) {
                let nsRange = NSRange(contextHint.startIndex..<contextHint.endIndex, in: contextHint)
                for m in regex.matches(in: contextHint, range: nsRange).prefix(12) {
                    if result.count >= l0Cap { break }
                    if let r = Range(m.range, in: contextHint) {
                        appendUnique(String(contextHint[r]), maxAllowed: l0Cap)
                    }
                }
            }
        }

        // Partition clean personal entries into active-scene vs global/fallback
        let cleanEntries = entries.filter { !Self.isPoisonedAutoLearnedEntry($0) }
        var sceneBucket: [(entry: LexiconEntry, score: Double)] = []
        var globalBucket: [(entry: LexiconEntry, score: Double)] = []
        var fallbackBucket: [(entry: LexiconEntry, score: Double)] = []

        for entry in cleanEntries {
            let score = dynamicEntryScore(
                entry,
                activeDomain: activeDomain,
                contextHintLower: hintLower,
                allowCodingBridge: allowCodingBridge,
                now: now
            )
            // Strict cross-scene isolation: keep coding-only entries out of pure casual chat ASR pool
            if activeDomain == .chat && !allowCodingBridge && entry.domains == [.coding] && entry.weight < 10 {
                continue
            }
            let matchesActiveDomain = entry.domains.contains(activeDomain)
                || (entry.domains.isEmpty && SceneContextClassifier.inferredCategoryDomain(for: entry.category) == activeDomain)
                || (allowCodingBridge && entry.domains.contains(.coding))

            if matchesActiveDomain {
                sceneBucket.append((entry, score))
            } else if entry.domains.isEmpty || entry.weight >= 9 {
                globalBucket.append((entry, score))
            } else {
                fallbackBucket.append((entry, score))
            }
        }

        sceneBucket.sort { $0.score > $1.score }
        globalBucket.sort { $0.score > $1.score }
        fallbackBucket.sort { $0.score > $1.score }

        // --- Tier L1: Active-scene personal high-frequency & high-rescue terms (quota 28, absorbs unused L0) ---
        let l1Target = min(limit, result.count + 28 + max(0, l0Cap - result.count))
        for item in sceneBucket {
            if result.count >= l1Target { break }
            appendUnique(item.entry.term, maxAllowed: l1Target)
        }

        // --- Tier L2: Global core & pinned personal terms (quota 17) ---
        let l2Target = min(limit, result.count + 17)
        for item in globalBucket {
            if result.count >= l2Target { break }
            appendUnique(item.entry.term, maxAllowed: l2Target)
        }

        // --- Tier L3: Enabled domain pack terms matching current (or bridged) scene (quota 10+) ---
        var packDomains: Set<SceneDomain> = [activeDomain]
        if allowCodingBridge { packDomains.insert(.coding) }
        let packEntries = DomainPackCatalog.lexiconEntries(for: enabledPacks, matchingDomains: packDomains)
            .sorted { $0.weight > $1.weight }

        let l3Reserve = min(limit, result.count + 10)
        for pe in packEntries {
            if result.count >= l3Reserve { break }
            appendUnique(pe.term, maxAllowed: l3Reserve)
        }

        // Rollover fill up to `limit`: remaining sceneBucket -> globalBucket -> packEntries -> fallbackBucket
        for item in sceneBucket where result.count < limit {
            appendUnique(item.entry.term, maxAllowed: limit)
        }
        for item in globalBucket where result.count < limit {
            appendUnique(item.entry.term, maxAllowed: limit)
        }
        for pe in packEntries where result.count < limit {
            appendUnique(pe.term, maxAllowed: limit)
        }
        for item in fallbackBucket where result.count < limit {
            appendUnique(item.entry.term, maxAllowed: limit)
        }

        return result
    }

    /// Scene-aware Pass-2 LLM recall: combines personal lexicon (scene-filtered & decay-ranked),
    /// matching enabled domain pack entries, and live workspace/screen symbols while staying compact (`<= 26`).
    public func recallRelevantTermsForScene(
        rawTranscript: String,
        activeDomain: SceneDomain,
        activeWindowTitle: String = "",
        enabledPacks: [DomainPackID] = [],
        liveTerms: [String] = [],
        recentContextTexts: [String] = [],
        limit: Int = 26,
        now: Date = Date()
    ) -> [LexiconEntry] {
        guard !rawTranscript.isEmpty else { return [] }
        let allowCodingBridge = (activeDomain == .coding) || SceneContextClassifier.hasRecentCodingTopicBridge(recentContextTexts)

        // 1. Personal recall via existing sub-millisecond UTF-8 + phonetic index
        let personalCandidates = recallRelevantTerms(
            for: rawTranscript,
            activeWindowTitle: activeWindowTitle,
            limit: max(limit, 30)
        )

        var selected: [LexiconEntry] = []
        selected.reserveCapacity(limit)
        var seenLower = Set<String>()

        // Re-order personal recall candidates favoring active scene & excluding pure cross-scene noise in chat
        let rawLower = rawTranscript.lowercased()
        let rankedPersonal = personalCandidates
            .filter { entry in
                if activeDomain == .chat && !allowCodingBridge && entry.domains == [.coding] && entry.weight < 10 {
                    // Only keep if explicitly mentioned or alias matched in rawTranscript
                    let explicitHit = rawLower.contains(entry.term.lowercased())
                        || entry.aliases.contains(where: { !$0.isEmpty && rawLower.contains($0.lowercased()) })
                    return explicitHit
                }
                return true
            }
            .sorted { lhs, rhs in
                let lScore = Self.dynamicEntryScore(lhs, activeDomain: activeDomain, contextHintLower: activeWindowTitle.lowercased(), allowCodingBridge: allowCodingBridge, now: now)
                let rScore = Self.dynamicEntryScore(rhs, activeDomain: activeDomain, contextHintLower: activeWindowTitle.lowercased(), allowCodingBridge: allowCodingBridge, now: now)
                return lScore > rScore
            }

        for entry in rankedPersonal {
            guard selected.count < limit else { break }
            let lower = entry.term.lowercased()
            if seenLower.insert(lower).inserted {
                selected.append(entry)
            }
        }

        // 2. Augment with phonetically/alias-matched entries from enabled domain packs (never flood unrelated pack terms!)
        var packDomains: Set<SceneDomain> = [activeDomain]
        if allowCodingBridge { packDomains.insert(.coding) }
        let packEntries = DomainPackCatalog.lexiconEntries(for: enabledPacks, matchingDomains: packDomains)
        if !packEntries.isEmpty && selected.count < limit {
            let (uttNorm, uttFuzzy) = PhoneticIndexer.normalizeAndFuzzy(rawTranscript)
            for pe in packEntries {
                guard selected.count < limit else { break }
                let lower = pe.term.lowercased()
                guard !seenLower.contains(lower) else { continue }
                let aliasHit = pe.aliases.contains { alias in
                    let al = alias.lowercased()
                    if rawLower.contains(al) { return true }
                    let af = PhoneticIndexer.fuzzySkeleton(al)
                    return af.count >= 3 && uttFuzzy.contains(af)
                }
                let termHit = rawLower.contains(lower)
                    || (pe.phoneticKey.count >= 4 && uttNorm.contains(pe.phoneticKey))
                if aliasHit || termHit {
                    seenLower.insert(lower)
                    selected.append(pe)
                }
            }
        }

        // 3. Inject up to 5 live screen/workspace identifiers when phonetically or contextually relevant
        if !liveTerms.isEmpty && selected.count < limit {
            let (_, uttFuzzy) = PhoneticIndexer.normalizeAndFuzzy(rawTranscript)
            var addedLive = 0
            for live in liveTerms {
                guard selected.count < limit, addedLive < 5 else { break }
                let lower = live.lowercased()
                guard !seenLower.contains(lower), live.count >= 3 else { continue }
                let liveFuzzy = PhoneticIndexer.fuzzySkeleton(live)
                let relevant = rawLower.contains(lower)
                    || (liveFuzzy.count >= 4 && uttFuzzy.contains(String(liveFuzzy.prefix(min(5, liveFuzzy.count)))))
                    || activeDomain == .coding
                if relevant {
                    seenLower.insert(lower)
                    selected.append(LexiconEntry(
                        term: live,
                        aliases: [],
                        category: .project,
                        weight: 7,
                        domains: [activeDomain],
                        source: .domainPack
                    ))
                    addedLive += 1
                }
            }
        }

        return selected
    }

    /// Updates `hitCount`, `lastHitAt`, and gently learns scene affinity when a personal term is actually used.
    public func recordTermHits(_ matched: [LexiconEntry], in domain: SceneDomain, now: Date = Date()) {
        guard !matched.isEmpty else { return }
        let ids = Set(matched.map(\.id))
        var changed = false
        for idx in entries.indices where ids.contains(entries[idx].id) {
            entries[idx].hitCount += 1
            entries[idx].lastHitAt = now
            if entries[idx].domains.isEmpty && domain != .general && entries[idx].hitCount == 3 {
                // Keep manual global entries global; only tag auto-learned / mined entries once on first 3rd hit
                // so entries later promoted back to global across 3+ domains never oscillate back to a single domain.
                if entries[idx].source == .autoLearned || entries[idx].source == .historyMined {
                    entries[idx].domains = [domain]
                }
            } else if !entries[idx].domains.isEmpty && !entries[idx].domains.contains(domain) && domain != .general {
                // Used across multiple domains -> promote to multi-domain (or global once used in 3+ domains)
                entries[idx].domains.append(domain)
                if entries[idx].domains.count >= 3 {
                    entries[idx].domains = []
                }
            }
            changed = true
        }
        if changed { save() }
    }

    /// L1 Real-time ASR-Miss-LLM-Rescue recorder: promotes terms that ASR misheard but LLM rescued.
    @discardableResult
    public func recordRescuedPair(
        wrong: String,
        corrected: String,
        domain: SceneDomain,
        promoteImmediately: Bool = false,
        now: Date = Date()
    ) -> Bool {
        let cleanWrong = wrong.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRight = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanRight.count >= 2, cleanRight.count <= 24,
              cleanWrong != cleanRight else { return false }

        if let idx = entries.firstIndex(where: { $0.term.caseInsensitiveCompare(cleanRight) == .orderedSame }) {
            entries[idx].missRescueCount += 1
            entries[idx].lastHitAt = now
            if !cleanWrong.isEmpty && cleanWrong.count >= 2 && cleanWrong.count <= 12,
               !entries[idx].aliases.contains(where: { $0.caseInsensitiveCompare(cleanWrong) == .orderedSame }) {
                entries[idx].aliases.insert(cleanWrong, at: 0)
            }
            if domain != .general && !entries[idx].domains.isEmpty && !entries[idx].domains.contains(domain) {
                entries[idx].domains.append(domain)
                if entries[idx].domains.count >= 3 { entries[idx].domains = [] }
            }
            save()
            return true
        }

        guard promoteImmediately else { return false }
        let aliases = (cleanWrong.count >= 2 && cleanWrong.count <= 12) ? [cleanWrong] : []
        let category: LexiconCategory = (domain == .coding) ? .project : (domain == .chat ? .person : .autoLearned)
        let domains: [SceneDomain] = (domain == .general) ? [] : [domain]
        let newEntry = LexiconEntry(
            term: cleanRight,
            aliases: aliases,
            category: category,
            weight: 7,
            hitCount: 1,
            createdAt: now,
            domains: domains,
            lastHitAt: now,
            missRescueCount: 1,
            source: .historyMined
        )
        entries.insert(newEntry, at: 0)
        save()
        return true
    }

    /// Upserts a mined or user-confirmed term with full domain, rescue count, and provenance metadata.
    @discardableResult
    public func upsertDiscoveredTerm(
        term: String,
        aliases: [String] = [],
        domain: SceneDomain,
        frequency: Int = 1,
        rescueCount: Int = 0,
        source: LexiconSource = .historyMined,
        now: Date = Date(),
        deferSave: Bool = false
    ) -> Bool {
        let cleanTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanTerm.count >= 2, cleanTerm.count <= 24 else { return false }

        let cleanAliases = Array(Set(
            aliases
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count >= 2 && $0.count <= 12 && $0.caseInsensitiveCompare(cleanTerm) != .orderedSame }
        ))

        if let idx = entries.firstIndex(where: { $0.term.caseInsensitiveCompare(cleanTerm) == .orderedSame }) {
            let mergedAliases = Array(Set(entries[idx].aliases + cleanAliases))
            entries[idx].aliases = mergedAliases
            entries[idx].hitCount = max(entries[idx].hitCount, frequency)
            entries[idx].missRescueCount = max(entries[idx].missRescueCount, rescueCount)
            entries[idx].lastHitAt = max(entries[idx].lastHitAt ?? .distantPast, now)
            if domain != .general && !entries[idx].domains.isEmpty && !entries[idx].domains.contains(domain) {
                entries[idx].domains.append(domain)
                if entries[idx].domains.count >= 3 { entries[idx].domains = [] }
            }
            if !deferSave { save() }
            return false
        }

        let category: LexiconCategory = {
            switch domain {
            case .coding: return .project
            case .product: return .memo
            case .chat: return .person
            case .general: return .autoLearned
            }
        }()
        let entryDomains: [SceneDomain] = (domain == .general) ? [] : [domain]
        let weight = rescueCount >= 2 ? 8 : (frequency >= 6 ? 7 : 6)

        entries.insert(
            LexiconEntry(
                term: cleanTerm,
                aliases: cleanAliases,
                category: category,
                weight: weight,
                hitCount: max(1, frequency),
                createdAt: now,
                domains: entryDomains,
                lastHitAt: now,
                missRescueCount: rescueCount,
                source: source
            ),
            at: 0
        )
        if !deferSave { save() }
        return true
    }

    public func updateEntryDomains(id: UUID, domains: [SceneDomain]) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[idx].domains = domains
        save()
    }

    private static let commonHotwordNoiseWords: Set<String> = [
        "the", "this", "that", "these", "those", "when", "what", "where", "which", "while",
        "with", "from", "into", "over", "after", "before", "under", "about", "there", "their",
        "http", "https", "www", "com", "org", "net", "untitled", "window", "chrome", "safari"
    ]

    private static func isCommonHotwordNoise(_ lower: String) -> Bool {
        commonHotwordNoiseWords.contains(lower)
    }
}
