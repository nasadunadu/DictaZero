import Foundation

/// Immutable Golden Invariants for TypeZero's isolated DictationCore vault.
/// Changing any constant here MUST be backed by real telemetry & passing `SelfTestSuite` invariants
/// so future UI/template/Pet work can NEVER regress clipping, streaming smoothness, stop latency, or accuracy.
public enum DictationCoreContract {
    /// CoreAudio AUHAL hardware buffer slice (~10.6ms @ 48kHz instead of macOS default 42–85ms).
    public static let auhalDesiredBufferFrames: UInt32 = 512

    /// Zero-impact warm Built-In microphone keep-alive (`Output IO = 0`, never touches speakers or Bluetooth A2DP):
    /// - Short standby (`4s`) when instant warm standby is disabled (turns macOS orange mic dot off promptly).
    /// - Instant warm standby (`180s` = 3 min rolling timer reset after each dictation; auto-releases on sleep/screen-lock/Bluetooth)
    ///   bypasses Apple Silicon Built-In mic hardware DSP's ~250ms cold-start blackout so syllable #1 is NEVER clipped.
    public static let hotStandbyKeepAliveSeconds: TimeInterval = 4.0
    public static let instantWarmStandbyKeepAliveSeconds: TimeInterval = 180.0

    public static func effectiveStandbyKeepAliveSeconds(instantWarmStandbyEnabled: Bool) -> TimeInterval {
        instantWarmStandbyEnabled ? instantWarmStandbyKeepAliveSeconds : hotStandbyKeepAliveSeconds
    }

    /// Hot-standby rolling pre-roll ring buffer, maximum injected pre-roll, and cold-start leading silence cushion.
    public static let preRollRingSeconds: Double = 0.28
    public static let preRollInjectSeconds: Double = 0.26
    public static let coldStartLeadingSilenceSeconds: Double = 0.16

    /// Volcengine Seed-ASR 2.0 (`sauc/bigmodel_async`) framing: 3x 60ms fast-start -> 100ms official steady cadence.
    public static let volcFastStartPacketCount: Int = 3
    public static let volcFastStartPacketBytes: Int = 1920
    public static let volcSteadyPacketBytes: Int = 3200
    public static let volcEnableNonstreamTwoPass: Bool = true

    /// Lossless fast-finalize gate: ONLY shortens wait when Seed-ASR already marked the final clause `definite: true`
    /// (meaning two-pass already completed during the user's pause) AND trailing silence is >= 0.22s.
    public static let volcDefiniteFastFinalizeSilenceSec: Double = 0.22
    public static let volcDefiniteFastFinalizeTimeoutMs: UInt64 = 200
    public static let volcFullTwoPassTimeoutMs: UInt64 = 1050

    /// Post-final safe early-settlement gate: after `flags=0x2` is dispatched (`isFinishing`) and at least 1 post-final
    /// server frame arrived (`postFinalRx >= 1`) with non-empty text, settle once text stays unchanged for 250ms and
    /// silence/definite safety holds. Any text update resets the timer; `postFinalRx == 0` always keeps the full 1050ms budget.
    public static let volcPostFinalSettleWindowMs: UInt64 = 250
    public static let volcPostFinalSettleMinSilenceSec: Double = 0.22

    /// Late-stage speculative hedge suppression thresholds & shared U3 patchable diff whitelist.
    public static let lateHedgeSuppressElapsedMs: Int = 380
    public static let lateHedgeInFlightMinRuntimeMs: Int = 350
    public static let patchableSpecDiffKinds: Set<String> = ["punctTone", "itnEq", "midSub", "tailParticle"]

    /// Adaptive post-stop tail-capture grace window preserving active trailing syllables while trimming dead air.
    public static let tailGracePausedSilenceSec: Double = 0.24
    public static let tailGracePausedNs: UInt64 = 0
    public static let tailGraceBriefSilenceSec: Double = 0.13
    public static let tailGraceBriefNs: UInt64 = 55_000_000
    public static let tailGraceActiveSpeechNs: UInt64 = 110_000_000

    /// Live typewriter fast-catchup threshold: 1..6 chars pop 1-by-1; >=7 char bursts emit 2 chars/7ms so text never lags speech.
    public static let typewriterFastCatchupBacklog: Int = 7

    /// Strict TTL & app-isolation contract for cross-session history context (`dialog_ctx` & LLM `<recent_context>`):
    /// - Only reuse prior utterances from the SAME app within 120s so walking away and returning NEVER bleeds old prose.
    /// - Ultra-short utterances (< 4 core chars, e.g. "确认", "好的", "OK") suppress `<recent_context>` in LLM dictation polish.
    public static let recentContextMaxAgeSeconds: TimeInterval = 120.0
    public static let shortUtteranceRecentContextMinCoreChars: Int = 4

    /// Selects only fresh, same-app history snippets within `maxAgeSeconds` (newest-first, up to `limit`).
    /// Prevents stale cross-session or cross-app context from leaking into Seed-ASR `dialog_ctx` or LLM `<recent_context>`.
    public static func selectFreshHistorySnippets(
        from records: [DictationRecord],
        activeBundleID: String,
        now: Date = Date(),
        maxAgeSeconds: TimeInterval = recentContextMaxAgeSeconds,
        limit: Int = 2
    ) -> [String] {
        guard limit > 0 else { return [] }
        let normalizedActive = activeBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedActive.isEmpty else { return [] }

        var selected: [String] = []
        selected.reserveCapacity(limit)
        for rec in records {
            let age = now.timeIntervalSince(rec.timestamp)
            if age > maxAgeSeconds {
                // `records` is ordered newest-first; once beyond TTL we can stop scanning early.
                break
            }
            guard age >= -5.0 else { continue }
            let recBundle = (rec.targetBundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !recBundle.isEmpty, recBundle == normalizedActive else { continue }
            let clean = rec.polishedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            selected.append(clean)
            if selected.count >= limit {
                break
            }
        }
        return selected
    }

    public static func volcFinalizeTimeoutMs(
        hasNonEmptyDraft: Bool,
        hasDefiniteUtterance: Bool,
        trailingSilenceSec: Double
    ) -> UInt64 {
        if hasNonEmptyDraft && hasDefiniteUtterance && trailingSilenceSec >= volcDefiniteFastFinalizeSilenceSec {
            return volcDefiniteFastFinalizeTimeoutMs
        }
        return volcFullTwoPassTimeoutMs
    }

    public static func canEarlySettlePostFinal(
        isFinishing: Bool,
        hasFailedOver: Bool,
        receivedFrameAfterFinalPacket: Bool,
        hasNonEmptyText: Bool,
        isLastUtteranceDefinite: Bool,
        trailingSilenceSec: Double
    ) -> Bool {
        guard isFinishing, !hasFailedOver, receivedFrameAfterFinalPacket, hasNonEmptyText else {
            return false
        }
        return isLastUtteranceDefinite || trailingSilenceSec >= volcPostFinalSettleMinSilenceSec
    }

    public static func tailCaptureGraceNanoseconds(trailingSilenceSec: Double) -> UInt64 {
        if trailingSilenceSec >= tailGracePausedSilenceSec {
            return tailGracePausedNs
        }
        if trailingSilenceSec >= tailGraceBriefSilenceSec {
            return tailGraceBriefNs
        }
        return tailGraceActiveSpeechNs
    }

    /// Builds the opening pre-roll buffer injected at session start:
    /// - Warm starts (`>= 160ms` captured) pass through up to `260ms` of real pre-roll audio untouched.
    /// - Cold starts (`< 160ms` captured) prepend `-90 dBFS` (`±1 LSB` in Int16) thermal silence up to `160ms`
    ///   in `<0.02ms` RAM (0ms wall-clock wait) so cloud/local streaming VAD always sees a clean silence->speech edge
    ///   instead of clipping the opening consonant as a power-on transient.
    public static func buildColdStartPreRoll(capturedPreRoll: [Float], sampleRate: Int32) -> [Float] {
        let sr = max(16_000, Int(sampleRate))
        let maxInject = max(1600, Int(Double(sr) * preRollInjectSeconds))
        let trimmed: [Float] = capturedPreRoll.count > maxInject
            ? Array(capturedPreRoll.suffix(maxInject))
            : capturedPreRoll
        let minLeading = Int(Double(sr) * coldStartLeadingSilenceSeconds)
        guard trimmed.count < minLeading else {
            return trimmed
        }
        let padCount = minLeading - trimmed.count
        var padded = [Float]()
        padded.reserveCapacity(minLeading)
        for i in 0..<padCount {
            padded.append((i & 1) == 0 ? Float(0.000031) : Float(-0.000031))
        }
        padded.append(contentsOf: trimmed)
        return padded
    }
}

/// Unidirectional, read-only formatting/template contract passed into `DictationCore`.
/// All future writing templates, role presets, and style controls mount strictly through this spec
/// without modifying a single line inside `DictationCore/`.
public struct DictationTemplateSpec: Equatable, Sendable {
    public let formattingStyle: FormattingStyle
    public let customStylePrompt: String
    public let stripTrailingPeriodInChatApps: Bool
    public let enablePanguSpacing: Bool
    public let enableFastBypassForShortPhrases: Bool

    public init(
        formattingStyle: FormattingStyle,
        customStylePrompt: String = "",
        stripTrailingPeriodInChatApps: Bool = true,
        enablePanguSpacing: Bool = true,
        enableFastBypassForShortPhrases: Bool = true
    ) {
        self.formattingStyle = formattingStyle
        self.customStylePrompt = customStylePrompt
        self.stripTrailingPeriodInChatApps = stripTrailingPeriodInChatApps
        self.enablePanguSpacing = enablePanguSpacing
        self.enableFastBypassForShortPhrases = enableFastBypassForShortPhrases
    }

    public init(from config: LLMConfig) {
        self.formattingStyle = config.formattingStyle
        self.customStylePrompt = config.normalizedCustomStylePrompt
        self.stripTrailingPeriodInChatApps = config.stripTrailingPeriodInChatApps
        self.enablePanguSpacing = config.enablePanguSpacing
        self.enableFastBypassForShortPhrases = config.enableFastBypassForShortPhrases
    }
}

/// Precompiled, lock-protected lexicon matcher eliminating per-syllable `NSRegularExpression` compilation on `@MainActor`.
/// Rebuilds compiled rules ONLY when `PersonalLexiconStore.revision` (or ad-hoc array signature) changes.
public final class CompiledLexiconMatcher: @unchecked Sendable {
    public static let shared = CompiledLexiconMatcher()

    private static let commonShortEnglishWords: Set<String> = [
        "in", "on", "at", "to", "of", "for", "by", "or", "and", "the", "is", "it", "be",
        "as", "do", "go", "no", "so", "up", "us", "we", "my", "me", "he", "hi", "ok", "ai", "ui"
    ]

    private struct LiteralRule {
        let alias: String
        let aliasLower: String
        let term: String
    }

    private struct RegexRule {
        let probeLower: String
        let regex: NSRegularExpression
        let term: String
    }

    private struct CacheSignature: Equatable {
        let revision: UInt64
        let count: Int
        let firstID: UUID?
        let lastID: UUID?
        let headTerm: String
        let tailTerm: String
        let totalAliasCount: Int
        let includeAutoLearned: Bool
    }

    private let lock = NSLock()
    private var cachedSignature: CacheSignature?
    private var literalRules: [LiteralRule] = []
    private var regexRules: [RegexRule] = []
    private var _compileCount: Int = 0

    public var compileCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _compileCount
    }

    public init() {}

    public func apply(to raw: String, entries: [LexiconEntry], revision: UInt64 = 0, includeAutoLearned: Bool = true) -> String {
        guard !raw.isEmpty else { return "" }
        var fixed = raw
            .replacingOccurrences(of: "另起一行", with: "\n")
            .replacingOccurrences(of: "新起一段", with: "\n\n")

        guard !entries.isEmpty else { return fixed }

        let (literals, regexes) = compiledRules(for: entries, revision: revision, includeAutoLearned: includeAutoLearned)
        var fixedLower = fixed.lowercased()

        for rule in literals where fixedLower.contains(rule.aliasLower) {
            fixed = fixed.replacingOccurrences(of: rule.alias, with: rule.term, options: .caseInsensitive)
            fixedLower = fixed.lowercased()
        }
        for rule in regexes where fixedLower.contains(rule.probeLower) {
            let range = NSRange(fixed.startIndex..<fixed.endIndex, in: fixed)
            let safeTemplate = NSRegularExpression.escapedTemplate(for: rule.term)
            fixed = rule.regex.stringByReplacingMatches(in: fixed, options: [], range: range, withTemplate: safeTemplate)
            fixedLower = fixed.lowercased()
        }
        return fixed
    }

    private func compiledRules(for entries: [LexiconEntry], revision: UInt64, includeAutoLearned: Bool) -> ([LiteralRule], [RegexRule]) {
        let capped = entries.prefix(200)
        let sig: CacheSignature
        if revision != 0 {
            sig = CacheSignature(
                revision: revision,
                count: capped.count,
                firstID: capped.first?.id,
                lastID: capped.last?.id,
                headTerm: capped.first?.term ?? "",
                tailTerm: capped.last?.term ?? "",
                totalAliasCount: 0,
                includeAutoLearned: includeAutoLearned
            )
        } else {
            let aliasTotal = capped.reduce(0) { $0 + $1.aliases.count }
            sig = CacheSignature(
                revision: 0,
                count: capped.count,
                firstID: capped.first?.id,
                lastID: capped.last?.id,
                headTerm: capped.first?.term ?? "",
                tailTerm: capped.last?.term ?? "",
                totalAliasCount: aliasTotal,
                includeAutoLearned: includeAutoLearned
            )
        }

        lock.lock()
        if cachedSignature == sig {
            let l = literalRules
            let r = regexRules
            lock.unlock()
            return (l, r)
        }
        lock.unlock()

        var builtLiterals: [LiteralRule] = []
        var builtRegexes: [RegexRule] = []
        builtLiterals.reserveCapacity(capped.count * 2)

        for item in capped {
            if PersonalLexiconStore.isPoisonedAutoLearnedEntry(item) { continue }
            if !includeAutoLearned && item.category == .autoLearned { continue }
            let sortedAliases = item.aliases.filter { $0.count >= 2 }.sorted { $0.count > $1.count }
            for alias in sortedAliases {
                let isShortPureASCII = alias.count <= 5 && alias.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == " ") })
                if !isShortPureASCII {
                    builtLiterals.append(LiteralRule(alias: alias, aliasLower: alias.lowercased(), term: item.term))
                } else if !Self.commonShortEnglishWords.contains(alias.lowercased()) {
                    let escaped = NSRegularExpression.escapedPattern(for: alias)
                    if let regex = try? NSRegularExpression(pattern: "(?i)(?<![A-Za-z])\(escaped)(?![A-Za-z])") {
                        builtRegexes.append(RegexRule(probeLower: alias.lowercased(), regex: regex, term: item.term))
                    }
                }
            }
        }

        lock.lock()
        cachedSignature = sig
        literalRules = builtLiterals
        regexRules = builtRegexes
        _compileCount += 1
        lock.unlock()
        return (builtLiterals, builtRegexes)
    }
}

/// Non-destructive Dual-Slot Speculative Polisher:
/// - Slot 1 (`primary`): launched at `t = 0ms` (or refreshed once right after mic tail-grace), NEVER cancelled by late intermediate frames.
/// - Slot 2 (`tailHedge`): launched alongside `primary` ONLY when an intermediate ASR frame introduces real word changes during finalization.
/// When authoritative two-pass `finalTranscript` arrives, whichever slot matches via `PolishEngine.canReuseSpeculativeResult`
/// is returned immediately (often already finished at `0ms` extra wait!), eliminating late-cancel serial regressions.
@MainActor
public final class DualSlotSpeculativePolisher {
    public typealias Outcome = (text: String, latencyMs: Int, totalMs: Int, usedFastPath: Bool)
    public typealias LaunchResult = (task: Task<Outcome, Never>?, draft: String, reason: String)

    public struct PatchCandidate: Sendable {
        public let slotName: String
        public let draft: String
        public let launchMs: Int
        public let task: Task<Outcome, Never>
        public let completedOutcome: Outcome?
        public let elapsedMs: Int
    }

    private struct SlotBox {
        var id: UInt64 = 0
        var task: Task<Outcome, Never>?
        var draft: String = ""
        var launchMs: Int = 0
        var startedAt: DispatchTime?
        var completed: Outcome?
        var observer: Task<Void, Never>?
    }

    private var primary = SlotBox()
    private var hedge = SlotBox()
    private var nextSlotID: UInt64 = 0
    public var primaryTask: Task<Outcome, Never>? { primary.task }
    public var primaryDraft: String { primary.draft }
    public var primaryLaunchMs: Int { primary.launchMs }
    public var tailHedgeTask: Task<Outcome, Never>? { hedge.task }
    public var tailHedgeDraft: String { hedge.draft }
    public var tailHedgeLaunchMs: Int { hedge.launchMs }
    public var skipReason: String = "none"

    public init() {}

    public var hasAnyActiveTask: Bool { primary.task != nil || hedge.task != nil }
    public var latestLaunchedDraft: String { hedge.draft.isEmpty ? primary.draft : hedge.draft }
    public var latestLaunchedMs: Int { hedge.draft.isEmpty ? primary.launchMs : hedge.launchMs }

    private func installSlot(_ kp: ReferenceWritableKeyPath<DualSlotSpeculativePolisher, SlotBox>, _ launched: LaunchResult, launchOffsetMs: Int) {
        self[keyPath: kp].observer?.cancel()
        self[keyPath: kp].task?.cancel()
        nextSlotID &+= 1
        let sid = nextSlotID
        self[keyPath: kp] = SlotBox(id: sid, task: launched.task, draft: launched.draft, launchMs: launchOffsetMs, startedAt: launched.task == nil ? nil : .now())
        if let task = launched.task {
            self[keyPath: kp].observer = Task { @MainActor [weak self] in
                let val = await task.value
                guard !Task.isCancelled, let self, self[keyPath: kp].id == sid else { return }
                self[keyPath: kp].completed = val
            }
        }
    }

    /// Sets or refreshes Slot 1 (`primary`) before `finishStreaming()` begins (`t = 0ms`).
    public func setPrimary(_ launched: LaunchResult, launchOffsetMs: Int = 0) {
        installSlot(\.primary, launched, launchOffsetMs: launchOffsetMs)
        skipReason = launched.reason
    }

    /// Offers an intermediate streaming tail update while `finishStreaming()` is awaiting Seed-ASR two-pass.
    /// NEVER cancels `primaryTask`! Launches or updates `tailHedgeTask` only when real words changed, and suppresses
    /// late-stage full-sentence hedges (`launchOffsetMs >= 380ms`) when an existing slot is safely U3-patchable.
    public func offerIntermediateTail(
        draft: String,
        launchOffsetMs: Int = 0,
        allowLatePatchableSuppression: Bool = true,
        recalledLexiconTerms: Set<String> = [],
        builder: (String) -> LaunchResult
    ) {
        let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !primary.draft.isEmpty && PolishEngine.canReuseSpeculativeResult(speculativeDraft: primary.draft, finalASRTranscript: clean) { return }
        if !hedge.draft.isEmpty && PolishEngine.canReuseSpeculativeResult(speculativeDraft: hedge.draft, finalASRTranscript: clean) { return }

        if allowLatePatchableSuppression,
           PolishEngine.isGuardedPatchReuseEnabled,
           launchOffsetMs >= DictationCoreContract.lateHedgeSuppressElapsedMs,
           canDeferLateHedgeToExistingSlot(
               candidateDraft: clean,
               launchOffsetMs: launchOffsetMs,
               recalledLexiconTerms: recalledLexiconTerms
           ) {
            return
        }

        let launched = builder(clean)
        guard launched.task != nil else {
            if primary.task == nil { skipReason = launched.reason }
            return
        }
        if primary.task == nil {
            installSlot(\.primary, launched, launchOffsetMs: launchOffsetMs)
            skipReason = launched.reason
        } else {
            installSlot(\.hedge, launched, launchOffsetMs: launchOffsetMs)
        }
    }

    private func canDeferLateHedgeToExistingSlot(
        candidateDraft: String,
        launchOffsetMs: Int,
        recalledLexiconTerms: Set<String>
    ) -> Bool {
        for slot in [hedge, primary] {
            guard slot.task != nil, !slot.draft.isEmpty else { continue }
            let slotRuntimeMs = max(0, launchOffsetMs - slot.launchMs)
            let isEligible = (slot.completed != nil) || (slotRuntimeMs >= DictationCoreContract.lateHedgeInFlightMinRuntimeMs)
            guard isEligible else { continue }
            if PolishEngine.canDeferSpeculativeDiffToGuardedPatch(
                specDraft: slot.draft,
                candidateDraft: candidateDraft,
                completedSpecOutput: slot.completed?.text,
                recalledLexiconTerms: recalledLexiconTerms
            ) {
                return true
            }
        }
        return false
    }

    /// Returns candidate slots (hedge first, then primary) with completion snapshot & elapsed ms for U3 patch reuse.
    public func patchCandidates(now: DispatchTime = .now()) -> [PatchCandidate] {
        [(name: "hedge", slot: hedge), (name: "primary", slot: primary)].compactMap { item in
            guard let t = item.slot.task, !item.slot.draft.isEmpty else { return nil }
            let elapsed = item.slot.startedAt.map { Int((now.uptimeNanoseconds - $0.uptimeNanoseconds) / 1_000_000) } ?? 0
            return PatchCandidate(slotName: item.name, draft: item.slot.draft, launchMs: item.slot.launchMs, task: t, completedOutcome: item.slot.completed, elapsedMs: elapsed)
        }
    }

    /// Selects a matching speculative slot for `finalTranscript` and cancels the unused sibling slot.
    public func selectMatchingSlot(for finalTranscript: String) -> (task: Task<Outcome, Never>, matchedDraft: String, slotName: String, launchMs: Int)? {
        if let t = hedge.task, PolishEngine.canReuseSpeculativeResult(speculativeDraft: hedge.draft, finalASRTranscript: finalTranscript) {
            primary.observer?.cancel(); primary.task?.cancel(); primary.task = nil
            return (t, hedge.draft, "hit-hedge", hedge.launchMs)
        }
        if let t = primary.task, PolishEngine.canReuseSpeculativeResult(speculativeDraft: primary.draft, finalASRTranscript: finalTranscript) {
            hedge.observer?.cancel(); hedge.task?.cancel(); hedge.task = nil
            return (t, primary.draft, "hit", primary.launchMs)
        }
        return nil
    }

    public func cancelAll() {
        primary.observer?.cancel(); primary.task?.cancel(); primary = SlotBox()
        hedge.observer?.cancel(); hedge.task?.cancel(); hedge = SlotBox()
    }
}
