import Foundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox

public enum AppToneProfile: String {
    case instantMessaging = "即时聊天"
    case emailAndFormalDoc = "邮件与正式文档"
    case aiPromptAndNotes = "AI提问与笔记"
    case shellTerminal = "命令行终端"
}

public struct ActiveScreenContext {
    public let appName: String
    public let bundleID: String
    public let windowTitle: String
    public let selectedText: String
    public let precedingText: String
    public let hasFocusedTextInput: Bool
    public let inputKind: InputFieldKind
    public let siteHint: String
    public let targetPID: pid_t

    public init(
        appName: String,
        bundleID: String,
        windowTitle: String,
        selectedText: String,
        precedingText: String,
        hasFocusedTextInput: Bool,
        inputKind: InputFieldKind = .unknown,
        siteHint: String = "",
        targetPID: pid_t = 0
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.selectedText = selectedText
        self.precedingText = precedingText
        self.hasFocusedTextInput = hasFocusedTextInput
        self.inputKind = inputKind
        self.siteHint = siteHint
        self.targetPID = targetPID
    }

    public var sceneDomain: SceneDomain {
        SceneContextClassifier.classifyDomain(
            bundleID: bundleID,
            appName: appName,
            windowTitle: windowTitle,
            siteHint: siteHint
        )
    }

    public var isStrictShellTerminal: Bool {
        let lower = bundleID.lowercased() + " " + appName.lowercased()
        return ["apple.terminal", "iterm", "warp", "ghostty", "alacritty", "kitty"]
            .contains { lower.contains($0) }
    }

    public var isCodeOrTerminal: Bool {
        let lower = bundleID.lowercased() + " " + appName.lowercased()
        return ["terminal", "iterm", "warp", "ghostty", "xcode", "cursor", "vscode", "code", "zed", "antigravity"]
            .contains { lower.contains($0) }
    }

    public var isInstantMessaging: Bool {
        let lower = bundleID.lowercased() + " " + appName.lowercased()
        return ["telegram", "slack", "discord", "lark", "feishu", "messages", "whatsapp", "dingtalk", "wechat", "xinwechat", "微信", "qq"]
            .contains { lower.contains($0) }
    }

    /// Rich-text IM editors (notably WeChat / QQ on macOS) re-layout on every single `Backspace` CGEvent
    /// and often hide full text from `kAXValueAttribute`. Preferring atomic post-polish replacement avoids
    /// visible "mass backspace rewind" anxiety where users think their spoken content was deleted.
    public var prefersAtomicPolishReplacement: Bool {
        let lower = bundleID.lowercased() + " " + appName.lowercased()
        return ["wechat", "xinwechat", "微信", "com.tencent.qq"]
            .contains { lower.contains($0) }
    }

    public var isEmailOrFormalDoc: Bool {
        let lower = bundleID.lowercased() + " " + appName.lowercased() + " " + windowTitle.lowercased()
        return ["apple.mail", "outlook", "spark", "mimestream", "gmail", "word", "pages", "docs.google"]
            .contains { lower.contains($0) }
    }

    /// P1: App-Aware Tone Matrix routing
    public var toneProfile: AppToneProfile {
        if isStrictShellTerminal { return .shellTerminal }
        if isInstantMessaging { return .instantMessaging }
        if isEmailOrFormalDoc { return .emailAndFormalDoc }
        return .aiPromptAndNotes
    }

    /// Enriched `<scene>` label for Pass-2 LLM disambiguation so IDE / AI coding apps (Antigravity, Cursor, Xcode, VS Code)
    /// provide explicit software-engineering context (e.g. "县城" -> "线程") without altering `AppToneProfile` cases.
    public var polishSceneTag: String {
        if inputKind == .searchOrSingleLine {
            return "单行搜索框"
        }
        if isCodeOrTerminal && !isStrictShellTerminal {
            let cleanApp = appName.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleanApp.isEmpty ? "代码开发与AI编程工具" : "代码开发与AI编程工具（\(cleanApp)）"
        }
        if sceneDomain == .coding && !isStrictShellTerminal {
            return "代码开发与AI编程工具"
        }
        if sceneDomain == .product && toneProfile == .aiPromptAndNotes {
            return "产品与文档创作"
        }
        if toneProfile == .aiPromptAndNotes {
            return "笔记与通用文本"
        }
        return toneProfile.rawValue
    }

    public static let empty = ActiveScreenContext(
        appName: "",
        bundleID: "",
        windowTitle: "",
        selectedText: "",
        precedingText: "",
        hasFocusedTextInput: true
    )
}

/// Doubao-grade Adaptive Cruise Typewriter + Prefix-Preserving Zero-Flicker SSE Morph Session:
/// - Runs character emission on a dedicated `.userInteractive` real-time serial queue (100% isolated from `@MainActor` UI!).
/// - Uses Phase-Locked Adaptive Cruise Pacing (`11ms–42ms` dynamic interval based on live queue depth) so characters glide out continuously with ZERO burst-and-freeze stutter!
/// - Preserves matching leading characters during SSE LLM polish so unchanged prefixes NEVER flicker or re-type!
public final class LiveInputSession: @unchecked Sendable {
    private static let pacerQueue = DispatchQueue(label: "io.github.typezero.typewriter.pacer", qos: .userInteractive)

    private var context: ActiveScreenContext
    /// Characters actually emitted to the OS input box so far
    private var emittedText: String = ""
    /// Characters confirmed by Local Agreement, waiting in the smooth adaptive cruise queue
    private var targetConfirmedText: String = ""
    /// Latest raw hypothesis accepted from the cloud ASR stream (tracked separately so DDC filler deletion never stalls forward output!)
    private var lastAcceptedCloudRaw: String = ""
    private var previousHypothesis: String = ""
    private var pacerTimer: DispatchSourceTimer?
    private var isPacerStopped: Bool = false
    private var abortedByUserSubmit: Bool = false
    private var lastEmitUptimeNs: UInt64 = 0
    private let stateLock = NSLock()

    // Prefix-preserving SSE streaming state
    private var draftBeforeSSE: String = ""
    private var sseAccumulated: String = ""
    private var sseHasDiverged: Bool = false
    private var sseAbortedByFocusSwitch: Bool = false
    /// Buffers up to 5 chars immediately following a '\n' so we can detect & skip Markdown editor auto-inserted `2. ` / `- ` markers!
    private var postNewlineGuardBuffer: String? = nil

    // Numeric-only diagnostic summary of the finalization branch (no user text stored).
    private var _lastFinalizeBranch: String = "none"
    private var _lastFinalizeEmittedChars: Int = 0
    private var _lastFinalizeBoxLen: Int = -1

    public var lastFinalizeSummary: (branch: String, emittedChars: Int, boxLen: Int) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (_lastFinalizeBranch, _lastFinalizeEmittedChars, _lastFinalizeBoxLen)
    }

    private func recordFinalizeSummary(branch: String, emittedChars: Int, boxLen: Int) {
        stateLock.lock()
        _lastFinalizeBranch = branch
        _lastFinalizeEmittedChars = emittedChars
        _lastFinalizeBoxLen = boxLen
        stateLock.unlock()
    }

    private static let unstableTrailingPunctuation = CharacterSet(charactersIn: "。，、！？；：.,!?;:… ")

    public init(context: ActiveScreenContext) {
        self.context = context
        startSmoothTypewriterPacer()
    }

    public func updateContext(_ newContext: ActiveScreenContext) {
        stateLock.lock()
        self.context = newContext
        stateLock.unlock()
    }

    deinit {
        stopPacer()
    }

    public var currentText: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return emittedText
    }

    /// Drafts longer than this threshold skip live SSE backspace-morphing and instead stay steady on screen
    /// until LLM polishing completes, then swap atomically in one shot (eliminating "mass delete" visual anxiety).
    public static let maxDraftCharsForLiveSSE = 24

    public static func shouldUseLiveSSEStream(draft: String, context: ActiveScreenContext) -> Bool {
        if context.prefersAtomicPolishReplacement {
            return false
        }
        if draft.count > maxDraftCharsForLiveSSE {
            return false
        }
        return true
    }

    public func abortBecauseUserSubmitted() {
        stopPacer(drainQueue: false)
        stateLock.lock()
        abortedByUserSubmit = true
        stateLock.unlock()
    }

    public func haltPacerForAtomicFinalize() {
        stopPacer(drainQueue: false)
    }

    public struct BackspaceReplacePlan: Equatable {
        public let backspaceCount: Int
        public let settleUs: useconds_t
        public let restoreDelaySeconds: TimeInterval
        public let slowRichEditor: Bool
    }

    /// Computes deterministic backspace, settle, and clipboard-restore timings when AX range selection is unavailable,
    /// avoiding `Shift+Left` modifier swallowing in Electron/Chromium hosts.
    public static func computeBackspaceReplacePlan(
        replaceCount: Int,
        isRichSlowEditor: Bool
    ) -> BackspaceReplacePlan {
        let clampedReplace = max(0, replaceCount)
        let perCharUs = isRichSlowEditor ? 3_500 : 1_200
        let minSettleUs = isRichSlowEditor ? 50_000 : 40_000
        let maxSettleUs = isRichSlowEditor ? 650_000 : 200_000
        let settleUs = useconds_t(min(maxSettleUs, max(minSettleUs, clampedReplace * perCharUs)))
        let restoreSec = isRichSlowEditor
            ? min(2.80, max(1.60, Double(clampedReplace) * 0.008 + 1.10))
            : min(2.20, max(1.05, Double(clampedReplace) * 0.003 + 0.85))
        return BackspaceReplacePlan(
            backspaceCount: clampedReplace,
            settleUs: settleUs,
            restoreDelaySeconds: restoreSec,
            slowRichEditor: isRichSlowEditor
        )
    }

    func seedEmittedTextForTesting(_ text: String) {
        stopPacer(drainQueue: true)
        stateLock.lock()
        emittedText = text
        targetConfirmedText = text
        stateLock.unlock()
    }

    /// Detects when an AX-readable input box (e.g. Antigravity, Cursor, Chrome, Slack) is explicitly empty (`""`)
    /// after we already typed 4+ chars live into it — proving the user already sent/cleared the draft!
    public static func isBoxClearedAfterLiveEmit(
        currentBoxText: String?,
        alreadyEmitted: String,
        isRichSlowEditor: Bool
    ) -> Bool {
        guard !isRichSlowEditor, alreadyEmitted.count >= 4 else { return false }
        guard let box = currentBoxText else { return false }
        return box.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// When `Cmd+A` + `Cmd+C` times out (`copyTimeout`, pasteboard unchanged for >220ms) after we already emitted
    /// 4+ chars live into the box, the box is empty (user already hit Enter/Send or unfocused). NEVER blind-paste again!
    public static func shouldAbortOnAtomicProbeFailure(probeReason: String, alreadyEmitted: String) -> Bool {
        return probeReason == "copyTimeout" && alreadyEmitted.count >= 4
    }

    public static func computeAtomicReplacementDiff(emitted: String, finalText: String) -> (commonPrefixCount: Int, replaceCount: Int, replacementSuffix: String) {
        let eChars = Array(emitted)
        let fChars = Array(finalText)
        var common = 0
        let lim = min(eChars.count, fChars.count)
        while common < lim && eChars[common] == fChars[common] {
            common += 1
        }
        let replaceCount = eChars.count - common
        let replacementSuffix = common < fChars.count ? String(fChars[common...]) : ""
        return (common, replaceCount, replacementSuffix)
    }

    /// Safely computes the full-box replacement string after a `Cmd+A` + `Cmd+C` probe in rich editors (e.g. WeChat Qt)
    /// that hide `kAXValueAttribute`. Preserves any user-typed text before or after the dictated draft.
    public static func buildMergedBoxReplacement(boxText: String, alreadyEmitted: String, finalText: String) -> String? {
        let normalizedBox = boxText.replacingOccurrences(of: "\r\n", with: "\n")
        let normalizedEmitted = alreadyEmitted.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalizedBox.isEmpty, !normalizedEmitted.isEmpty else { return nil }

        let trimmedBox = normalizedBox.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmitted = normalizedEmitted.trimmingCharacters(in: .whitespacesAndNewlines)

        // Case 1: The compose box contains ONLY this dictation draft (95%+ of daily chat messages).
        if trimmedBox == trimmedEmitted {
            return finalText
        }
        let boxCore = alphanumericOnly(trimmedBox)
        let emittedCore = alphanumericOnly(trimmedEmitted)
        if !boxCore.isEmpty && boxCore == emittedCore {
            return finalText
        }

        // Case 2: User had existing typed text before (or around) this dictation draft — replace only the last match!
        if let range = normalizedBox.range(of: normalizedEmitted, options: .backwards) {
            return normalizedBox.replacingCharacters(in: range, with: finalText)
        }
        let strippedEmitted = stripTrailingPunctuation(trimmedEmitted)
        if strippedEmitted.count >= 4,
           let range = normalizedBox.range(of: strippedEmitted, options: .backwards) {
            var replaceEnd = range.upperBound
            while replaceEnd < normalizedBox.endIndex {
                let ch = normalizedBox[replaceEnd]
                if ch.unicodeScalars.allSatisfy({ unstableTrailingPunctuation.contains($0) }) {
                    replaceEnd = normalizedBox.index(after: replaceEnd)
                } else {
                    break
                }
            }
            return normalizedBox.replacingCharacters(in: range.lowerBound..<replaceEnd, with: finalText)
        }

        return nil
    }

    private static func coreBigramOverlapRatio(_ aCore: String, _ bCore: String) -> Double {
        let aChars = Array(aCore)
        let bChars = Array(bCore)
        guard aChars.count >= 2, bChars.count >= 2 else {
            return aCore == bCore && !aCore.isEmpty ? 1.0 : 0.0
        }
        var bCounts: [String: Int] = [:]
        for i in 0..<(bChars.count - 1) {
            let bg = String([bChars[i], bChars[i + 1]])
            bCounts[bg, default: 0] += 1
        }
        var matched = 0
        for i in 0..<(aChars.count - 1) {
            let bg = String([aChars[i], aChars[i + 1]])
            if let cnt = bCounts[bg], cnt > 0 {
                matched += 1
                bCounts[bg] = cnt - 1
            }
        }
        let denom = min(aChars.count - 1, bChars.count - 1)
        return denom > 0 ? Double(matched) / Double(denom) : 0.0
    }

    public static func isApproximateDraftInBox(boxText: String, alreadyEmitted: String) -> Bool {
        let trimmedBox = boxText.trimmingCharacters(in: .whitespacesAndNewlines)
        let boxCore = alphanumericOnly(trimmedBox).lowercased()
        let emittedCore = alphanumericOnly(alreadyEmitted).lowercased()
        guard emittedCore.count >= 6, boxCore.count >= max(4, emittedCore.count / 2) else { return false }
        let maxExpectedBoxLen = Int(Double(emittedCore.count) * 1.18) + 6
        guard boxCore.count <= maxExpectedBoxLen else { return false }

        // Boundary invariant: reject whole-box Cmd+A whenever `boxText` carries foreign user text at the head or tail
        // (e.g. "备注：今天我们讨论发版计划", "客户甲：...", or "...（待确认）") while still allowing dropped-clause drafts
        // where both the leading and trailing regions of `boxText` come from `alreadyEmitted`.
        let headSlice = String(boxCore.prefix(min(3, boxCore.count)))
        let headAligned = boxCore.prefix(2) == emittedCore.prefix(2)
            || String(emittedCore.prefix(min(8, emittedCore.count))).contains(boxCore.prefix(2))
            || (headSlice.count >= 2 && coreBigramOverlapRatio(headSlice, String(emittedCore.prefix(min(10, emittedCore.count)))) > 0)
        guard headAligned else { return false }

        let tailSlice = String(boxCore.suffix(min(5, boxCore.count)))
        let tailAligned = boxCore.suffix(2) == emittedCore.suffix(2)
            || (tailSlice.count >= 2 && coreBigramOverlapRatio(tailSlice, emittedCore) >= 0.50)
        guard tailAligned else { return false }

        if let firstCoreIdx = trimmedBox.firstIndex(where: { isCoreChar($0) }),
           firstCoreIdx > trimmedBox.startIndex {
            let leadingNonCore = trimmedBox[..<firstCoreIdx]
            if !leadingNonCore.allSatisfy({ $0.isWhitespace }) {
                return false
            }
        }
        if let lastCoreIdx = trimmedBox.lastIndex(where: { isCoreChar($0) }) {
            let tailAfterLastCore = trimmedBox[trimmedBox.index(after: lastCoreIdx)...]
            if !tailAfterLastCore.unicodeScalars.allSatisfy({ unstableTrailingPunctuation.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }) {
                return false
            }
        }
        return coreBigramOverlapRatio(boxCore, emittedCore) >= 0.55
    }

    public static func buildFuzzyTailMergedReplacement(
        boxText: String,
        alreadyEmitted: String,
        finalText: String
    ) -> String? {
        let emittedCore = alphanumericOnly(alreadyEmitted)
        let boxCore = alphanumericOnly(boxText)
        guard emittedCore.count >= 6, boxCore.count >= emittedCore.count else { return nil }
        if boxCore.count == emittedCore.count && boxText.trimmingCharacters(in: .whitespacesAndNewlines).count <= alreadyEmitted.trimmingCharacters(in: .whitespacesAndNewlines).count {
            return nil
        }

        let emittedLower = emittedCore.lowercased()
        let eChars = Array(emittedLower)
        var coreWithIndices: [(char: Character, rawIndex: String.Index)] = []
        var idx = boxText.startIndex
        while idx < boxText.endIndex {
            let ch = boxText[idx]
            if isCoreChar(ch) {
                coreWithIndices.append((Character(String(ch).lowercased()), idx))
            }
            idx = boxText.index(after: idx)
        }
        let boxCoreLower = coreWithIndices.map(\.char)

        let isLongDocumentBox = boxCoreLower.count > eChars.count * 3 + 40
        let anchorSpecs: [(offset: Int, len: Int)] = isLongDocumentBox
            ? [(0, 8), (0, 6), (2, 6)]
            : [(0, 8), (0, 6), (2, 6), (4, 5), (0, 4)]
        for spec in anchorSpecs {
            guard spec.offset + spec.len <= eChars.count else { continue }
            let anchor = Array(eChars[spec.offset..<(spec.offset + spec.len)])
            guard boxCoreLower.count >= anchor.count else { continue }
            let tailWindowCap = spec.len >= 8
                ? max(eChars.count * 6, 240)
                : max(eChars.count * 4, 120)
            let minPos = isLongDocumentBox ? max(0, boxCoreLower.count - tailWindowCap) : 0
            let minOverlap = isLongDocumentBox ? (spec.len >= 8 ? 0.60 : 0.64) : 0.55
            for pos in stride(from: boxCoreLower.count - anchor.count, through: minPos, by: -1) {
                guard Array(boxCoreLower[pos..<(pos + anchor.count)]) == anchor else { continue }
                let draftCoreStart = max(0, pos - spec.offset)
                let remainingCore = boxCoreLower.count - draftCoreStart
                let minSpan = max(4, eChars.count - 3)
                let maxSpan = min(remainingCore, eChars.count + 3)
                guard minSpan <= maxSpan else { continue }

                var bestEndCore: Int?
                var bestScore: Double = -1.0
                for candLen in minSpan...maxSpan {
                    let endCore = draftCoreStart + candLen
                    let spanStr = String(boxCoreLower[draftCoreStart..<endCore])
                    let rawOverlap = coreBigramOverlapRatio(spanStr, emittedLower)
                    let minBg = Double(max(1, min(candLen - 1, eChars.count - 1)))
                    let maxBg = Double(max(1, max(candLen - 1, eChars.count - 1)))
                    let overlap = rawOverlap * (minBg / maxBg)
                    guard overlap >= minOverlap else { continue }
                    var score = overlap - Double(abs(candLen - eChars.count)) * 0.03
                    if boxCoreLower[endCore - 1] == eChars[eChars.count - 1] {
                        score += 0.25
                    }
                    if candLen >= 2 && eChars.count >= 2 && boxCoreLower[endCore - 2] == eChars[eChars.count - 2] {
                        score += 0.15
                    }
                    if score > bestScore {
                        bestScore = score
                        bestEndCore = endCore
                    }
                }

                if let resolvedEndCore = bestEndCore {
                    let startRawIdx = coreWithIndices[draftCoreStart].rawIndex
                    let lastMatchedRawIdx = coreWithIndices[resolvedEndCore - 1].rawIndex
                    var endRawIdx = boxText.index(after: lastMatchedRawIdx)
                    while endRawIdx < boxText.endIndex {
                        let ch = boxText[endRawIdx]
                        if ch != " " && ch.unicodeScalars.allSatisfy({ unstableTrailingPunctuation.contains($0) }) {
                            endRawIdx = boxText.index(after: endRawIdx)
                        } else {
                            break
                        }
                    }
                    let prefix = String(boxText[..<startRawIdx])
                    let suffix = String(boxText[endRawIdx...])
                    if !prefix.isEmpty || !suffix.isEmpty {
                        return prefix + finalText + suffix
                    }
                }
            }
        }
        return nil
    }

    /// P3 Prefix-Preserving SSE Streaming Polish:
    @discardableResult
    public func prepareForSSEPolishStream() -> Bool {
        stateLock.lock()
        let ctx = self.context
        let projectedDraft = targetConfirmedText.count >= emittedText.count ? targetConfirmedText : emittedText
        stateLock.unlock()

        // For >24-char drafts or WeChat/QQ atomic editors, stop pacer immediately (0ms, no 77ms queue drain stall!)
        guard Self.shouldUseLiveSSEStream(draft: projectedDraft, context: ctx) else {
            stopPacer(drainQueue: false)
            return false
        }

        stopPacer(drainQueue: true)
        stateLock.lock()
        if targetConfirmedText.count > emittedText.count && targetConfirmedText.hasPrefix(emittedText) {
            let rem = String(targetConfirmedText.dropFirst(emittedText.count))
            emittedText = targetConfirmedText
            stateLock.unlock()
            ContextInjector.typeCleanUnicode(rem)
            stateLock.lock()
        }
        draftBeforeSSE = emittedText
        sseAccumulated = ""
        sseHasDiverged = false
        sseAbortedByFocusSwitch = false
        postNewlineGuardBuffer = nil
        stateLock.unlock()

        guard ContextInjector.isAllowedTarget(bundleID: ctx.bundleID, appName: ctx.appName),
              ContextInjector.isAXTrustedEffective(),
              ContextInjector.isTargetAppStillFrontmost(for: ctx) else {
            return false
        }
        if ContextInjector.hasExplicitNonEditableFocusNow() || (!ctx.hasFocusedTextInput && !ContextInjector.isLikelyEditableFocusNow()) {
            return false
        }
        return true
    }

    public func consumeSSEChunk(_ delta: String) {
        guard !delta.isEmpty else { return }
        stateLock.lock()
        if abortedByUserSubmit || sseAbortedByFocusSwitch {
            stateLock.unlock()
            return
        }
        let ctx = self.context
        if !ContextInjector.isTargetAppStillFrontmost(for: ctx) {
            sseAbortedByFocusSwitch = true
            postNewlineGuardBuffer = nil
            stateLock.unlock()
            return
        }
        sseAccumulated.append(delta)

        if sseHasDiverged {
            emittedText.append(delta)
            targetConfirmedText = emittedText
            stateLock.unlock()
            emitSSEDeltaGuardingAutoList(delta)
            return
        }

        // Still matching `draftBeforeSSE` prefix? Keep screen rock-steady with ZERO backspaces!
        if draftBeforeSSE.hasPrefix(sseAccumulated) {
            stateLock.unlock()
            return
        }

        // First divergence point reached! Keep common prefix intact, only backspace the changed tail!
        sseHasDiverged = true
        let dChars = Array(draftBeforeSSE)
        let sChars = Array(sseAccumulated)
        var common = 0
        let lim = min(dChars.count, sChars.count)
        while common < lim && dChars[common] == sChars[common] {
            common += 1
        }

        let backspacesNeeded = dChars.count - common
        let newSuffix = common < sChars.count ? String(sChars[common...]) : ""
        emittedText = sseAccumulated
        targetConfirmedText = sseAccumulated
        stateLock.unlock()

        if backspacesNeeded > 0 {
            if common == 0,
               backspacesNeeded > 14,
               let box = ContextInjector.readCurrentFocusedValue(),
               box.trimmingCharacters(in: .whitespacesAndNewlines) == draftBeforeSSE.trimmingCharacters(in: .whitespacesAndNewlines) {
                ContextInjector.sendSelectAllEvent()
                usleep(4_000)
                if newSuffix.isEmpty {
                    ContextInjector.sendCleanBackspaces(count: 1)
                }
            } else {
                ContextInjector.sendCleanBackspaces(count: backspacesNeeded)
                if !newSuffix.isEmpty {
                    usleep(4_000)
                }
            }
        }
        if !newSuffix.isEmpty {
            emitSSEDeltaGuardingAutoList(newSuffix)
        }
    }

    /// Streams SSE text while preventing Markdown-aware editors (Antigravity, Notion, Feishu, Obsidian)
    /// from producing `2. 2. ` or `- - ` when `Shift+Return` auto-inserts the next list marker!
    private func emitSSEDeltaGuardingAutoList(_ text: String) {
        for ch in text {
            if ch == "\n" {
                flushPostNewlineGuardBufferIfAny()
                ContextInjector.sendSoftNewlineShiftReturn()
                stateLock.lock()
                postNewlineGuardBuffer = ""
                stateLock.unlock()
                continue
            }

            stateLock.lock()
            let hasGuard = (postNewlineGuardBuffer != nil)
            if hasGuard {
                postNewlineGuardBuffer?.append(ch)
                let buf = postNewlineGuardBuffer ?? ""
                // Wait up to 5 chars (e.g. "12. X" or "2. 准") to see if a list prefix formed
                let mightStillBeBuildingPrefix = buf.count < 5 && buf.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" || $0 == "*" || $0 == "•" || $0 == " " })
                if mightStillBeBuildingPrefix {
                    stateLock.unlock()
                    continue
                }
                postNewlineGuardBuffer = nil
                stateLock.unlock()
                ContextInjector.typePostNewlineSkippingEditorAutoMarker(buf)
            } else {
                stateLock.unlock()
                ContextInjector.typeCleanUnicode(String(ch))
            }
        }
    }

    private func flushPostNewlineGuardBufferIfAny() {
        stateLock.lock()
        let pending = postNewlineGuardBuffer
        postNewlineGuardBuffer = nil
        stateLock.unlock()
        if let pending, !pending.isEmpty {
            ContextInjector.typePostNewlineSkippingEditorAutoMarker(pending)
        }
    }

    /// Reconciles final post-formatted text AND cleans up any residual duplicated list prefixes (`2. 2. ` -> `2. `).
    /// Returns `false` and diverts to Safety Clipboard if focus switched away from target app mid-stream.
    @discardableResult
    public func finishSSEPolishStream(with finalFormatted: String) -> Bool {
        stateLock.lock()
        if abortedByUserSubmit {
            let emittedCnt = emittedText.count
            stateLock.unlock()
            recordFinalizeSummary(branch: "sseAbortedUserSubmit", emittedChars: emittedCnt, boxLen: -1)
            ContextInjector.appendInjectionTrace("finishSSE branch=abortedUserSubmit final=\(finalFormatted.count)")
            return true
        }
        let ctx = self.context
        let lostFocus = sseAbortedByFocusSwitch || !ContextInjector.isTargetAppStillFrontmost(for: ctx)
        if lostFocus {
            let emittedCnt = emittedText.count
            postNewlineGuardBuffer = nil
            stateLock.unlock()
            ContextInjector.saveToSafetyClipboard(finalFormatted)
            recordFinalizeSummary(branch: "sseFocusSwitchedSafety", emittedChars: emittedCnt, boxLen: -1)
            ContextInjector.appendInjectionTrace("finishSSE app=\(ctx.bundleID) branch=sseFocusSwitchedSafety emitted=\(emittedCnt) final=\(finalFormatted.count)")
            return false
        }
        stateLock.unlock()

        flushPostNewlineGuardBufferIfAny()

        stateLock.lock()
        let currentOnScreen = sseHasDiverged ? emittedText : draftBeforeSSE
        let emittedBeforeFinish = currentOnScreen.count
        emittedText = finalFormatted
        targetConfirmedText = finalFormatted
        stateLock.unlock()
        recordFinalizeSummary(branch: currentOnScreen == finalFormatted ? "sseExact" : "sseDelta", emittedChars: emittedBeforeFinish, boxLen: -1)

        if currentOnScreen != finalFormatted, ContextInjector.isTargetAppStillFrontmost(for: ctx) {
            ContextInjector.applyCleanUnicodeDelta(from: currentOnScreen, to: finalFormatted)
        }

        // Final DOM truth verification for multi-line lists: if an editor asynchronously inserted `2. 2. `, snap it clean!
        if finalFormatted.contains("\n"), ContextInjector.isTargetAppStillFrontmost(for: ctx) {
            usleep(12_000)
            if ContextInjector.isTargetAppStillFrontmost(for: ctx),
               let actualBox = ContextInjector.readCurrentFocusedValue(),
               ContextInjector.containsDuplicatedListMarker(in: actualBox, expected: finalFormatted) {
                let collapsed = ContextInjector.collapseDuplicatedListMarkers(actualBox)
                if collapsed.trimmingCharacters(in: .whitespacesAndNewlines) == finalFormatted.trimmingCharacters(in: .whitespacesAndNewlines) {
                    ContextInjector.sendSelectAllEvent()
                    usleep(6_000)
                    ContextInjector.pasteViaClipboardPreservingSnapshot(finalFormatted)
                }
            }
        }
        return true
    }

    /// Starts a 6ms high-refresh real-time clock on dedicated `pacerQueue` driving the ProMotion Single-Char Pacer.
    private func startSmoothTypewriterPacer() {
        let timer = DispatchSource.makeTimerSource(queue: Self.pacerQueue)
        timer.schedule(deadline: .now() + .milliseconds(4), repeating: .milliseconds(6), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            self?.tickAdaptiveCruiseStep()
        }
        self.pacerTimer = timer
        timer.resume()
    }

    private func stopPacer(drainQueue: Bool = false) {
        stateLock.lock()
        isPacerStopped = true
        let timer = pacerTimer
        pacerTimer = nil
        stateLock.unlock()
        timer?.cancel()
        if drainQueue {
            Self.pacerQueue.sync {}
        }
    }

    private func tickAdaptiveCruiseStep() {
        guard ContextInjector.isAXTrustedEffective() else { return }

        stateLock.lock()
        if isPacerStopped {
            stateLock.unlock()
            return
        }
        let ctx = self.context
        if !ContextInjector.isTargetAppStillFrontmost(for: ctx) {
            isPacerStopped = true
            stateLock.unlock()
            return
        }
        // Doubao iOS-style Live Tail Revision: if Seed-ASR 2.0 revised the last 1–8 chars near the cursor
        // (e.g. "星合" -> "星河", "期末" -> "契合"), snap back those <=8 chars in <1ms on this serial queue!
        if !targetConfirmedText.hasPrefix(emittedText) {
            let eChars = Array(emittedText)
            let tChars = Array(targetConfirmedText)
            var common = 0
            let lim = min(eChars.count, tChars.count)
            while common < lim && eChars[common] == tChars[common] {
                common += 1
            }
            let eraseCount = eChars.count - common
            if eraseCount > 0 && eraseCount <= 8 && !emittedText.suffix(eraseCount).contains("\n") {
                emittedText = String(eChars.prefix(common))
                lastEmitUptimeNs = DispatchTime.now().uptimeNanoseconds
                stateLock.unlock()
                ContextInjector.sendCleanBackspaces(count: eraseCount)
                return
            }
            // ZERO-DEADLOCK FAILSAFE: if divergence somehow exceeded 8 chars (e.g. race with in-flight char
            // or newline boundary), NEVER stall forever! Re-anchor `targetConfirmedText` onto `emittedText`
            // plus any un-emitted continuation suffix so forward streaming immediately resumes.
            let cont = Self.extractNewContinuationSuffix(alreadyConfirmed: emittedText, newStable: targetConfirmedText) ?? ""
            targetConfirmedText = emittedText + cont
            if cont.isEmpty {
                stateLock.unlock()
                return
            }
        }

        let emittedCount = emittedText.count
        let targetCount = targetConfirmedText.count
        guard targetCount > emittedCount else {
            stateLock.unlock()
            return
        }

        let backlog = targetCount - emittedCount
        let nowNs = DispatchTime.now().uptimeNanoseconds

        // Doubao iOS ProMotion Single-Glyph Curve (7ms–15ms per character, 0ms instant first char):
        // Preserves crisp 1-by-1 character popping at normal pace while smoothly catching up fast bursts!
        let requiredIntervalMs: UInt64 = {
            if backlog == 1 { return 15 }
            if backlog == 2 { return 12 }
            if backlog <= 5 { return 9 }
            return 7
        }()

        if lastEmitUptimeNs > 0 && (nowNs - lastEmitUptimeNs) < requiredIntervalMs * 1_000_000 {
            stateLock.unlock()
            return
        }

        // Strict 1-by-1 CJK popping for 1..6 char queue; smooth 2-char catch-up glide for >=7 char bursts!
        let stepCount: Int = {
            if backlog >= DictationCoreContract.typewriterFastCatchupBacklog { return 2 }
            let nextChar = targetConfirmedText[targetConfirmedText.index(targetConfirmedText.startIndex, offsetBy: emittedCount)]
            if nextChar.isASCII && backlog >= 3 { return 2 }
            return 1
        }()

        let startIdx = targetConfirmedText.index(targetConfirmedText.startIndex, offsetBy: emittedCount)
        let endIdx = targetConfirmedText.index(startIdx, offsetBy: min(stepCount, backlog))
        let chunk = String(targetConfirmedText[startIdx..<endIdx])
        emittedText.append(chunk)
        lastEmitUptimeNs = nowNs
        stateLock.unlock()

        ContextInjector.typeCleanUnicode(chunk)
    }

    /// Updates the confirmed target string:
    /// - Cloud `Seed-ASR 2.0` (`isCloudStream == true`): zero `dropLast(1)` lag + live <=6-char tail self-correction + 0ms instant first-char fire!
    /// - Local offline `SenseVoice` (`isCloudStream == false`): uses `computeLocalAgreement` anti-flicker guard.
    @discardableResult
    public func updateLiveText(_ rawHypothesis: String, flushTrailingChar: Bool = false, isCloudStream: Bool = false) -> Bool {
        stateLock.lock()
        let ctx = self.context
        let isStartOfUtterance = targetConfirmedText.isEmpty
        stateLock.unlock()

        guard ContextInjector.isAllowedTarget(bundleID: ctx.bundleID, appName: ctx.appName),
              ContextInjector.isAXTrustedEffective() else {
            return false
        }

        let trimmedHypothesis = Self.stripTrailingPunctuation(rawHypothesis)
        guard !trimmedHypothesis.isEmpty else { return true }

        let stableCandidate: String
        if isCloudStream {
            stableCandidate = trimmedHypothesis
        } else {
            stableCandidate = Self.computeLocalAgreement(
                prev: previousHypothesis,
                curr: trimmedHypothesis,
                fastFirstSyllable: isStartOfUtterance,
                flushTrailingChar: flushTrailingChar
            )
        }
        previousHypothesis = trimmedHypothesis

        var didAdvanceOrRevise = false
        stateLock.lock()
        let reconciled = Self.reconcileLiveTargetAdvance(
            emitted: emittedText,
            targetConfirmed: targetConfirmedText,
            lastCloudRaw: lastAcceptedCloudRaw,
            newStable: stableCandidate,
            isCloudStream: isCloudStream
        )
        targetConfirmedText = reconciled.nextTarget
        lastAcceptedCloudRaw = reconciled.nextCloudRaw
        didAdvanceOrRevise = reconciled.didAdvanceOrRevise
        stateLock.unlock()

        // Fire first character IMMEDIATELY (`0.0ms` wait) on `pacerQueue` instead of waiting for next timer tick!
        if didAdvanceOrRevise {
            Self.pacerQueue.async { [weak self] in
                self?.tickAdaptiveCruiseStep()
            }
        }
        return true
    }

    /// Pure, deadlock-free reconciliation for live inline dictation:
    /// 1. Fast-path exact growth when `newStable` extends `targetConfirmed`.
    /// 2. Live near-cursor self-correction when divergence from `emitted` is `<= 6` chars (with no newline).
    /// 3. Deep revision / DDC filler-deletion recovery: aligns against `lastCloudRaw` so shrinking an earlier
    ///    filler phrase NEVER stalls subsequent spoken words from streaming onto screen immediately!
    public static func reconcileLiveTargetAdvance(
        emitted: String,
        targetConfirmed: String,
        lastCloudRaw: String,
        newStable: String,
        isCloudStream: Bool
    ) -> (nextTarget: String, nextCloudRaw: String, didAdvanceOrRevise: Bool) {
        guard !newStable.isEmpty else {
            return (targetConfirmed, lastCloudRaw, false)
        }
        if !isCloudStream {
            if let continuation = extractNewContinuationSuffix(alreadyConfirmed: targetConfirmed, newStable: newStable),
               !continuation.isEmpty {
                return (targetConfirmed + continuation, lastCloudRaw, true)
            }
            return (targetConfirmed, lastCloudRaw, false)
        }

        // Cloud Stream Fast Path 1: exact prefix growth on screen target
        if newStable.hasPrefix(targetConfirmed) {
            if newStable.count > targetConfirmed.count {
                return (newStable, newStable, true)
            }
            return (targetConfirmed, newStable, false)
        }

        // Cloud Stream Path 2: near-cursor self-correction (<= 6 chars from emitted, no newline in erased tail)
        let eChars = Array(emitted)
        let sChars = Array(newStable)
        var common = 0
        let lim = min(eChars.count, sChars.count)
        while common < lim && eChars[common] == sChars[common] {
            common += 1
        }
        let eraseFromEmitted = eChars.count - common
        if eraseFromEmitted <= 6
            && sChars.count >= common + 1
            && !emitted.suffix(eraseFromEmitted).contains("\n")
            && !newStable.contains("\n") {
            return (newStable, newStable, true)
        }

        // Cloud Stream Path 3: Deep revision (>6 chars back) or DDC filler deletion.
        // Align new spoken words against `lastCloudRaw` (falling back to `targetConfirmed`) so even if DDC
        // deleted 5 filler chars earlier in the sentence, EVERY new word still appends immediately with 0 stall!
        let baseline = lastCloudRaw.isEmpty ? targetConfirmed : lastCloudRaw
        if newStable.hasPrefix(baseline) {
            let delta = String(newStable.dropFirst(baseline.count))
            if !delta.isEmpty {
                return (targetConfirmed + delta, newStable, true)
            }
            return (targetConfirmed, newStable, false)
        }
        if let continuation = extractNewContinuationSuffix(alreadyConfirmed: baseline, newStable: newStable),
           !continuation.isEmpty {
            return (targetConfirmed + continuation, newStable, true)
        }
        // If DDC shrunk or equal-length-rewrote `newStable` compared to `baseline` with no new words yet, advance
        // `lastCloudRaw` immediately so the VERY NEXT syllable spoken extends `newStable` with 0 payback stall!
        if alphanumericOnly(newStable).count <= alphanumericOnly(baseline).count {
            return (targetConfirmed, newStable, false)
        }
        return (targetConfirmed, lastCloudRaw.isEmpty ? newStable : lastCloudRaw, false)
    }

    /// Pass 2 (On stop tap): Stops pacer, flushes any remaining confirmed chars, and applies final text cleanly.
    /// P4 Safety Vault: Returns `false` if no editable text field accepted the input, keeping `finalText` safely in NSPasteboard!
    @discardableResult
    public func finalizeAfterKeyRelease(with finalText: String) -> Bool {
        stopPacer(drainQueue: true)
        stateLock.lock()
        let aborted = abortedByUserSubmit
        let ctx = self.context
        let alreadyEmitted = emittedText
        stateLock.unlock()

        if aborted {
            recordFinalizeSummary(branch: "abortedUserSubmit", emittedChars: alreadyEmitted.count, boxLen: -1)
            ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=abortedUserSubmit emitted=\(alreadyEmitted.count) final=\(finalText.count)")
            return true
        }

        let isRichSlowEditor = ctx.prefersAtomicPolishReplacement
        let prePasteUs: useconds_t = isRichSlowEditor ? 55_000 : 35_000
        let baseRestoreSec: TimeInterval = isRichSlowEditor ? 1.50 : 1.00

        guard ContextInjector.isAllowedTarget(bundleID: ctx.bundleID, appName: ctx.appName),
              ContextInjector.isAXTrustedEffective() else {
            ContextInjector.saveToSafetyClipboard(finalText)
            recordFinalizeSummary(branch: "untrusted", emittedChars: alreadyEmitted.count, boxLen: -1)
            ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=untrusted emitted=\(alreadyEmitted.count) final=\(finalText.count)")
            return false
        }

        // Guard Focus Identity: if the user switched applications during recording or delayed LLM polish,
        // NEVER send Backspace / Cmd+A / Cmd+V into the newly focused application!
        guard ContextInjector.isTargetAppStillFrontmost(for: ctx) else {
            ContextInjector.saveToSafetyClipboard(finalText)
            recordFinalizeSummary(branch: "focusSwitchedSafety", emittedChars: alreadyEmitted.count, boxLen: -1)
            ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=focusSwitchedSafety emitted=\(alreadyEmitted.count) final=\(finalText.count)")
            return false
        }

        // If user never clicked into an input field (or explicitly clicked a non-editable control like a button/toolbar),
        // save directly to Safety Vault clipboard!
        if ContextInjector.hasExplicitNonEditableFocusNow() || (!ContextInjector.isLikelyEditableFocusNow() && !ctx.hasFocusedTextInput) {
            ContextInjector.saveToSafetyClipboard(finalText)
            recordFinalizeSummary(branch: "noFocus", emittedChars: alreadyEmitted.count, boxLen: -1)
            ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=noFocus emitted=\(alreadyEmitted.count) final=\(finalText.count)")
            return false
        }

        if alreadyEmitted.isEmpty {
            PetVoiceBridge.shared.enqueueTypedText(finalText)
            ContextInjector.pasteViaClipboardPreservingSnapshot(
                finalText,
                prePasteDelayUs: prePasteUs,
                restoreDelaySeconds: baseRestoreSec
            )
            recordFinalizeSummary(branch: "emptyEmittedPaste", emittedChars: 0, boxLen: -1)
            ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=emptyEmittedPaste final=\(finalText.count)")
            stateLock.lock()
            emittedText = finalText
            targetConfirmedText = finalText
            stateLock.unlock()
            return true
        }

        let currentBoxText = ContextInjector.readCurrentFocusedValue()
        let boxLen = currentBoxText?.count ?? -1

        // Guard A: On standard AX apps (Antigravity, Cursor, Chrome, Slack, etc.), if we already typed 4+ chars
        // live into the box and the box is now explicitly empty `""`, the user already pressed Enter / clicked Send!
        // NEVER re-paste a ghost duplicate back into the freshly emptied box!
        if Self.isBoxClearedAfterLiveEmit(
            currentBoxText: currentBoxText,
            alreadyEmitted: alreadyEmitted,
            isRichSlowEditor: isRichSlowEditor
        ) {
            recordFinalizeSummary(branch: "abortedBoxEmpty", emittedChars: alreadyEmitted.count, boxLen: boxLen)
            ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=abortedBoxEmpty emitted=\(alreadyEmitted.count) boxLen=\(boxLen) final=\(finalText.count)")
            return true
        }

        // Only treat AX value as proof that emitted text didn't land when AX actually returned a NON-EMPTY string!
        // Qt/Canvas editors (like WeChat 4.0) may return "" or nil even while the live draft is visibly inside the box.
        if let actualValue = currentBoxText,
           !actualValue.isEmpty,
           !actualValue.contains(alreadyEmitted) {
            // Order of precedence MUST preserve user pre-existing prefixes & suffixes FIRST:
            // 1) Exact / trailing-punctuation-tolerant substring merge (`buildMergedBoxReplacement`)
            // 2) Fuzzy span merge preserving both prefix & suffix (`buildFuzzyTailMergedReplacement`, e.g. "备注：今天我们讨论发版计划")
            // 3) Whole-box fuzzy replacement ONLY when boundary invariant proves no external prefix/suffix exists (`isApproximateDraftInBox`)
            // 4) Otherwise, user switched to a different non-empty input field in the same app -> NEVER overwrite or blind-paste!
            if let exactPunctMerged = Self.buildMergedBoxReplacement(
                boxText: actualValue,
                alreadyEmitted: alreadyEmitted,
                finalText: finalText
            ) {
                performSelectAllClipboardReplace(text: exactPunctMerged, isRichSlowEditor: isRichSlowEditor, restoreDelaySeconds: baseRestoreSec)
                recordFinalizeSummary(branch: "axExactPunctMergeCmdA", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=axExactPunctMergeCmdA emitted=\(alreadyEmitted.count) boxLen=\(boxLen) final=\(finalText.count)")
            } else if let fuzzyMerged = Self.buildFuzzyTailMergedReplacement(
                boxText: actualValue,
                alreadyEmitted: alreadyEmitted,
                finalText: finalText
            ) {
                performSelectAllClipboardReplace(text: fuzzyMerged, isRichSlowEditor: isRichSlowEditor, restoreDelaySeconds: baseRestoreSec)
                recordFinalizeSummary(branch: "axFuzzyMergeCmdA", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=axFuzzyMergeCmdA emitted=\(alreadyEmitted.count) boxLen=\(boxLen) final=\(finalText.count)")
            } else if Self.isApproximateDraftInBox(boxText: actualValue, alreadyEmitted: alreadyEmitted) {
                performSelectAllClipboardReplace(text: finalText, isRichSlowEditor: isRichSlowEditor, restoreDelaySeconds: baseRestoreSec)
                recordFinalizeSummary(branch: "axFuzzyCmdA", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=axFuzzyCmdA emitted=\(alreadyEmitted.count) boxLen=\(boxLen) final=\(finalText.count)")
            } else {
                ContextInjector.saveToSafetyClipboard(finalText)
                recordFinalizeSummary(branch: "axBoxMismatchSafetyClipboard", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=axBoxMismatchSafetyClipboard emitted=\(alreadyEmitted.count) boxLen=\(boxLen) final=\(finalText.count)")
                return false
            }
            stateLock.lock()
            emittedText = finalText
            targetConfirmedText = finalText
            stateLock.unlock()
            return true
        }

        if finalText == alreadyEmitted {
            recordFinalizeSummary(branch: "exactMatch", emittedChars: alreadyEmitted.count, boxLen: boxLen)
            ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=exactMatch emitted=\(alreadyEmitted.count) boxLen=\(boxLen)")
            return true
        }

        if finalText.hasPrefix(alreadyEmitted) {
            let tail = String(finalText.dropFirst(alreadyEmitted.count))
            if !tail.contains("\n") {
                ContextInjector.typeCleanUnicode(tail)
                recordFinalizeSummary(branch: "appendTail", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=appendTail emitted=\(alreadyEmitted.count) tail=\(tail.count) boxLen=\(boxLen)")
                stateLock.lock()
                emittedText = finalText
                targetConfirmedText = finalText
                stateLock.unlock()
                return true
            }
        }

        if let box = currentBoxText,
           !box.isEmpty,
           box.trimmingCharacters(in: .whitespacesAndNewlines) == alreadyEmitted.trimmingCharacters(in: .whitespacesAndNewlines) {
            performSelectAllClipboardReplace(text: finalText, isRichSlowEditor: isRichSlowEditor, restoreDelaySeconds: baseRestoreSec)
            recordFinalizeSummary(branch: "cmdA", emittedChars: alreadyEmitted.count, boxLen: boxLen)
            ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=cmdA emitted=\(alreadyEmitted.count) boxLen=\(boxLen) final=\(finalText.count)")
        } else {
            let diff = Self.computeAtomicReplacementDiff(emitted: alreadyEmitted, finalText: finalText)
            if diff.replaceCount == 0 {
                if !diff.replacementSuffix.isEmpty {
                    PetVoiceBridge.shared.enqueueTypedText(diff.replacementSuffix)
                    ContextInjector.pasteViaClipboardPreservingSnapshot(
                        diff.replacementSuffix,
                        prePasteDelayUs: prePasteUs,
                        restoreDelaySeconds: baseRestoreSec
                    )
                }
                recordFinalizeSummary(branch: "diffAppend", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=diffAppend emitted=\(alreadyEmitted.count) boxLen=\(boxLen) suffix=\(diff.replacementSuffix.count)")
            } else if diff.replacementSuffix.isEmpty {
                ContextInjector.sendCleanBackspaces(count: diff.replaceCount, slowRichEditor: isRichSlowEditor)
                recordFinalizeSummary(branch: "diffTrimBackspace", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=diffTrimBackspace emitted=\(alreadyEmitted.count) boxLen=\(boxLen) replace=\(diff.replaceCount)")
            } else if ContextInjector.trySelectTrailingCharactersViaAX(count: diff.replaceCount) {
                ContextInjector.sleepMicrosecondsEffective(20_000)
                ContextInjector.pasteViaClipboardPreservingSnapshot(
                    diff.replacementSuffix,
                    prePasteDelayUs: prePasteUs,
                    restoreDelaySeconds: baseRestoreSec
                )
                recordFinalizeSummary(branch: "axRangeSelect", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=axRangeSelect emitted=\(alreadyEmitted.count) boxLen=\(boxLen) common=\(diff.commonPrefixCount) replace=\(diff.replaceCount) suffix=\(diff.replacementSuffix.count)")
            } else if (isRichSlowEditor && diff.replaceCount >= 6) || diff.replaceCount > 12 {
                // Zero-rewind one-frame replacement for editors that hide kAXValueAttribute (notably WeChat 4.0 Qt):
                // Cmd+A -> Cmd+C verify (preserving any earlier typed text & guarding against rich media) -> Cmd+V!
                let probe = ContextInjector.tryAtomicSelectAllCopyReplace(
                    alreadyEmitted: alreadyEmitted,
                    finalText: finalText,
                    prePasteDelayUs: prePasteUs,
                    restoreDelaySeconds: baseRestoreSec
                )
                if probe.succeeded {
                    recordFinalizeSummary(branch: "cmdACopyPaste_\(probe.reason)", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                    ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=cmdACopyPaste emitted=\(alreadyEmitted.count) boxLen=\(boxLen) final=\(finalText.count) detail=\(probe.reason)")
                } else if Self.shouldAbortOnAtomicProbeFailure(probeReason: probe.reason, alreadyEmitted: alreadyEmitted) {
                    // `Cmd+A` + `Cmd+C` timed out (>220ms) after we already emitted live text -> box is empty (already sent)!
                    // Abort cleanly instead of blind-pasting a ghost duplicate into an empty compose box!
                    recordFinalizeSummary(branch: "abortedCopyTimeoutEmptyBox", emittedChars: alreadyEmitted.count, boxLen: boxLen)
                    ContextInjector.appendInjectionTrace("finalize app=\(ctx.bundleID) branch=abortedCopyTimeoutEmptyBox emitted=\(alreadyEmitted.count) boxLen=\(boxLen) final=\(finalText.count)")
                    return true
                } else {
                    performBackspaceReplace(
                        diff: diff,
                        ctx: ctx,
                        alreadyEmitted: alreadyEmitted,
                        boxLen: boxLen,
                        isRichSlowEditor: isRichSlowEditor,
                        prePasteUs: prePasteUs,
                        fallbackReason: probe.reason
                    )
                }
            } else {
                performBackspaceReplace(
                    diff: diff,
                    ctx: ctx,
                    alreadyEmitted: alreadyEmitted,
                    boxLen: boxLen,
                    isRichSlowEditor: isRichSlowEditor,
                    prePasteUs: prePasteUs,
                    fallbackReason: nil
                )
            }
        }
        stateLock.lock()
        emittedText = finalText
        targetConfirmedText = finalText
        stateLock.unlock()
        return true
    }

    private func performSelectAllClipboardReplace(
        text: String,
        isRichSlowEditor: Bool,
        restoreDelaySeconds: TimeInterval
    ) {
        let prepared = ContextInjector.prepareClipboardPaste(text, restoreDelaySeconds: restoreDelaySeconds)
        ContextInjector.sendSelectAllEvent()
        ContextInjector.sleepMicrosecondsEffective(isRichSlowEditor ? 55_000 : 35_000)
        if let prepared {
            ContextInjector.commitPreparedClipboardPaste(prepared)
        }
    }

    private func performBackspaceReplace(
        diff: (commonPrefixCount: Int, replaceCount: Int, replacementSuffix: String),
        ctx: ActiveScreenContext,
        alreadyEmitted: String,
        boxLen: Int,
        isRichSlowEditor: Bool,
        prePasteUs: useconds_t,
        fallbackReason: String?
    ) {
        let plan = Self.computeBackspaceReplacePlan(
            replaceCount: diff.replaceCount,
            isRichSlowEditor: isRichSlowEditor
        )
        // Electron/Chromium editors frequently swallow `.maskShift` on synthetic `Shift+Left` CGEvents,
        // leaving old draft characters stranded to the right of the cursor after `Cmd+V`.
        // Pre-write NSPasteboard BEFORE backspaces, then wait once `max(settleUs, prePasteUs)` before Cmd+V.
        let prepared = ContextInjector.prepareClipboardPaste(
            diff.replacementSuffix,
            restoreDelaySeconds: plan.restoreDelaySeconds
        )
        ContextInjector.sendCleanBackspaces(count: plan.backspaceCount, slowRichEditor: plan.slowRichEditor)
        ContextInjector.sleepMicrosecondsEffective(max(plan.settleUs, prePasteUs))
        if let prepared {
            ContextInjector.commitPreparedClipboardPaste(prepared)
        }
        let summaryBranch = fallbackReason.map { "backspaceReplaceFallback_\($0)" } ?? "backspaceReplace"
        let traceBranch = fallbackReason.map { "backspaceReplaceFallback(\($0))" } ?? "backspaceReplace"
        recordFinalizeSummary(branch: summaryBranch, emittedChars: alreadyEmitted.count, boxLen: boxLen)
        ContextInjector.appendInjectionTrace(
            "finalize app=\(ctx.bundleID) branch=\(traceBranch) emitted=\(alreadyEmitted.count) boxLen=\(boxLen) common=\(diff.commonPrefixCount) replace=\(diff.replaceCount) suffix=\(diff.replacementSuffix.count) settleMs=\(plan.settleUs / 1000) restoreMs=\(Int(plan.restoreDelaySeconds * 1000))"
        )
    }

    private static func stripTrailingPunctuation(_ s: String) -> String {
        var scalars = s.unicodeScalars
        while let last = scalars.last, unstableTrailingPunctuation.contains(last) {
            scalars.removeLast()
        }
        return String(scalars)
    }

    private static func computeLocalAgreement(
        prev: String,
        curr: String,
        fastFirstSyllable: Bool = false,
        flushTrailingChar: Bool = false
    ) -> String {
        let pChars = Array(prev)
        let cChars = Array(curr)
        guard !cChars.isEmpty else { return "" }

        // On breath micro-pause (>=180ms) or VAD segment seal, immediately release even the final trailing character!
        if flushTrailingChar {
            return curr
        }

        // First-Syllable Fast Icebreaker: on the very first words spoken (~140ms in),
        // emit leading characters immediately without waiting an extra ASR cycle!
        if fastFirstSyllable && cChars.count >= 2 {
            return String(cChars.dropLast(1))
        }

        var common = 0
        let limit = min(pChars.count, cChars.count)
        while common < limit && pChars[common] == cChars[common] {
            common += 1
        }

        // Anti-Clumping Syllable Progression:
        // If user is actively speaking (`cChars.count > pChars.count`) and SenseVoice merely flipped a homophone
        // 1–2 chars back (e.g. "的" -> "得"), do NOT stall and clump 4 chars on the next frame — advance smoothly up to `cChars.count - 1`!
        if cChars.count > pChars.count && cChars.count >= 3 {
            return String(cChars.dropLast(1))
        }

        if common < limit && cChars.count >= 4 && pChars.count >= 3 {
            let pTail = Self.alphanumericOnly(String(pChars.suffix(4))).suffix(2)
            let cBody = Self.alphanumericOnly(String(cChars.dropLast(1)))
            if !pTail.isEmpty && cBody.hasSuffix(pTail) {
                return String(cChars.dropLast(1))
            }
        }
        let safeLen = cChars.count > 2 ? min(common, max(0, cChars.count - 1)) : common
        guard safeLen > 0 else { return "" }
        return String(cChars[0..<safeLen])
    }

    /// Prevents mid-sentence punctuation/homophone revisions in earlier clauses from ever freezing the typewriter stream!
    /// Finds where `alreadyConfirmed` ends inside `newStable` using tail-anchor matching (ignoring punctuation shifts) and returns the newly spoken suffix.
    private static func extractNewContinuationSuffix(alreadyConfirmed: String, newStable: String) -> String? {
        guard !newStable.isEmpty else { return nil }
        if alreadyConfirmed.isEmpty { return newStable }

        // Fast path 1: exact prefix match
        if newStable.hasPrefix(alreadyConfirmed) {
            let diff = String(newStable.dropFirst(alreadyConfirmed.count))
            return diff.isEmpty ? nil : diff
        }

        // Fast path 2: Punctuation-insensitive character alignment!
        // SenseVoice frequently changes an earlier "，" to "。" or inserts/removes a comma two sentences ago as context grows.
        let confirmedCore = Self.alphanumericOnly(alreadyConfirmed)
        let newChars = Array(newStable)

        // Map each character index in `newStable` to how many non-punctuation core characters have been seen up to it
        var coreSeen = 0
        var coreMatchIndex: Int? = nil
        let targetCoreCount = confirmedCore.count
        guard targetCoreCount > 0 else { return nil }

        // First try exact 3-char tail anchor search near the end for supreme accuracy on slight word edits
        let anchorLen = min(3, confirmedCore.count)
        let tailAnchor = String(confirmedCore.suffix(anchorLen))

        var runningCore = ""
        var coreEndToRawIdx: [Int: Int] = [:]
        for (idx, ch) in newChars.enumerated() {
            if Self.isCoreChar(ch) {
                runningCore.append(ch)
                coreSeen += 1
                coreEndToRawIdx[coreSeen] = idx
            }
        }

        // Search for `tailAnchor` near `targetCoreCount` (-12..+8 chars tolerance) FIRST even when `coreSeen <= targetCoreCount`!
        // This eliminates same-frame stalls when Doubao DDC deletes 3–10 earlier filler chars in the SAME frame that
        // the speaker utters new trailing words (making total length equal to or shorter than `alreadyConfirmed`).
        let rChars = Array(runningCore)
        let aChars = Array(tailAnchor)
        let minEnd = max(aChars.count, targetCoreCount - 12)
        let maxEnd = min(rChars.count - 1, targetCoreCount + 8)

        if minEnd <= maxEnd && aChars.count >= 2 {
            for candidateEnd in stride(from: maxEnd, through: minEnd, by: -1) {
                let slice = Array(rChars[(candidateEnd - aChars.count)..<candidateEnd])
                if slice == aChars, let rawIdx = coreEndToRawIdx[candidateEnd] {
                    coreMatchIndex = rawIdx
                    break
                }
            }
        }

        // Fallback: align directly by core spoken syllable count only when `newStable` strictly grew past `targetCoreCount`
        if coreMatchIndex == nil, coreSeen > targetCoreCount, let fallbackRawIdx = coreEndToRawIdx[targetCoreCount] {
            coreMatchIndex = fallbackRawIdx
        }

        guard let cutIdx = coreMatchIndex, cutIdx + 1 < newChars.count else { return nil }
        let suffix = String(newChars[(cutIdx + 1)...])
        return suffix.isEmpty ? nil : suffix
    }

    private static func isCoreChar(_ c: Character) -> Bool {
        for scalar in c.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                return true
            }
        }
        return false
    }

    private static func alphanumericOnly(_ s: String) -> String {
        return String(s.filter { isCoreChar($0) })
    }
}

public enum ContextInjector {
    struct ContextInjectionTestHooks {
        var isAccessibilityTrusted: (() -> Bool)? = nil
        var isTargetAppFrontmost: ((_ context: ActiveScreenContext) -> Bool)? = nil
        var hasExplicitNonEditableFocus: (() -> Bool)? = nil
        var isLikelyEditableFocus: (() -> Bool)? = nil
        var readFocusedValue: (() -> String?)? = nil
        var trySelectTrailingViaAX: ((_ count: Int) -> Bool)? = nil
        var tryAtomicSelectAllCopyReplace: ((_ alreadyEmitted: String, _ finalText: String) -> (succeeded: Bool, reason: String))? = nil
        var onSendCleanBackspaces: ((_ count: Int, _ slowRichEditor: Bool) -> Void)? = nil
        var onSelectLeftCharacters: ((_ count: Int, _ slowRichEditor: Bool) -> Void)? = nil
        var onPrepareClipboardWrite: ((_ text: String) -> Void)? = nil
        var onPasteText: ((_ text: String, _ prePasteDelayUs: useconds_t, _ restoreDelaySeconds: TimeInterval) -> Void)? = nil
        var onSendSelectAll: (() -> Void)? = nil
        var onTypeCleanUnicode: ((_ text: String) -> Void)? = nil
        var onSaveSafetyClipboard: ((_ text: String) -> Void)? = nil
        var sleepMicroseconds: ((_ us: useconds_t) -> Void)? = nil
    }

    nonisolated(unsafe) static var injectionTestHooks: ContextInjectionTestHooks? = nil

    static func isAXTrustedEffective() -> Bool {
        injectionTestHooks?.isAccessibilityTrusted?() ?? AXIsProcessTrusted()
    }

    static func sleepMicrosecondsEffective(_ us: useconds_t) {
        guard us > 0 else { return }
        if let hook = injectionTestHooks?.sleepMicroseconds {
            hook(us)
        } else {
            usleep(us)
        }
    }

    public static func isAccessibilityTrusted(promptIfNeeded: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: promptIfNeeded] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    public static func isAllowedTarget(bundleID: String, appName: String) -> Bool {
        // Historical app-level blocklist hook (opened to universal macOS input in v0.4.2; control-level focus checks run separately).
        return true
    }

    /// Zero-IPC (<0.01ms) check verifying the user has not switched to a different application since dictation started.
    /// Returns `true` for unbound synthetic contexts (`targetPID == 0 && bundleID.isEmpty`) used in unit tests.
    public static func isTargetAppStillFrontmost(
        for context: ActiveScreenContext,
        currentFrontApp: (pid: pid_t, bundleID: String)? = nil
    ) -> Bool {
        if currentFrontApp == nil, let hook = injectionTestHooks?.isTargetAppFrontmost {
            return hook(context)
        }
        if context.targetPID == 0 && context.bundleID.isEmpty {
            return true
        }
        let live: (pid: pid_t, bundleID: String)
        if let currentFrontApp {
            live = currentFrontApp
        } else if let front = NSWorkspace.shared.frontmostApplication {
            live = (front.processIdentifier, front.bundleIdentifier ?? "")
        } else {
            return false
        }
        if context.targetPID > 0 && live.pid > 0 {
            return live.pid == context.targetPID
        }
        if !context.bundleID.isEmpty && !live.bundleID.isEmpty {
            return live.bundleID.caseInsensitiveCompare(context.bundleID) == .orderedSame
        }
        return true
    }

    /// Returns `true` ONLY when macOS Accessibility positively identifies the current focus as Finder or an explicit
    /// non-editable UI control (`AXDesktop`, `AXButton`, `AXImage`, `AXToolbar`), without penalizing Qt/Electron/Canvas windows.
    public static func hasExplicitNonEditableFocusNow() -> Bool {
        if let hook = injectionTestHooks?.hasExplicitNonEditableFocus {
            return hook()
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return false }
        if frontApp.bundleIdentifier == "com.apple.finder" {
            return true
        }
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(frontApp.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.025)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let elem = asAXElement(focusedRef) else {
            return false
        }
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String {
            let nonEditableRoles: Set<String> = ["AXDesktop", "AXButton", "AXImage", "AXToolbar"]
            return nonEditableRoles.contains(role)
        }
        return false
    }

    private static func asAXElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXUIElement.self)
    }

    private static func asAXValue(_ ref: CFTypeRef?) -> AXValue? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXValue.self)
    }

    /// Reads the live string value of the currently focused input box (works across Cocoa & Chromium/Electron)
    public static func readCurrentFocusedValue() -> String? {
        if let hook = injectionTestHooks?.readFocusedValue {
            return hook()
        }
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication,
              isAllowedTarget(bundleID: frontApp.bundleIdentifier ?? "", appName: frontApp.localizedName ?? "") else {
            return nil
        }
        let appElem = AXUIElementCreateApplication(frontApp.processIdentifier)
        AXUIElementSetMessagingTimeout(appElem, 0.035)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let elem = asAXElement(focusedRef) else {
            return nil
        }
        var valRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXValueAttribute as CFString, &valRef) == .success,
           let str = valRef as? String {
            return str
        }
        return nil
    }

    private static let manualAXLock = NSLock()
    private static var manualAXEnabledPIDs: Set<pid_t> = []

    /// Enables Chromium/Electron manual accessibility tree once per process so apps like Feishu,
    /// Cursor, Notion, and Chrome expose accurate text-input & caret AX geometry.
    private static func enableManualAccessibilityIfNeeded(appElem: AXUIElement, pid: pid_t) {
        manualAXLock.lock()
        let alreadyEnabled = manualAXEnabledPIDs.contains(pid)
        if !alreadyEnabled {
            if manualAXEnabledPIDs.count > 64 { manualAXEnabledPIDs.removeAll() }
            manualAXEnabledPIDs.insert(pid)
        }
        manualAXLock.unlock()
        if !alreadyEnabled {
            _ = AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    private static func axElementQuartzRect(_ elem: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(elem, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = asAXValue(posRef),
              let sVal = asAXValue(sizeRef) else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pVal, .cgPoint, &pt),
              AXValueGetValue(sVal, .cgSize, &sz),
              sz.width > 1, sz.height > 1 else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }

    /// Converts a Quartz screen rect (top-left origin) into a Cocoa origin for the floating pill,
    /// placing it directly beneath the anchor rect (or flipping cleanly above if near the Dock/bottom).
    private static func anchorPillCocoaOrigin(forQuartzRect qRect: CGRect, pillSize: CGSize, gap: CGFloat) -> CGPoint? {
        guard let primaryScreen = NSScreen.screens.first else { return nil }
        let primaryHeight = primaryScreen.frame.height
        let cocoaBottomY = primaryHeight - qRect.maxY
        let cocoaTopY = primaryHeight - qRect.minY
        let anchorCenter = CGPoint(x: qRect.midX, y: (cocoaBottomY + cocoaTopY) * 0.5)

        let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) }) ?? NSScreen.main ?? primaryScreen
        let vf = activeScreen.visibleFrame

        let rawX = qRect.midX - pillSize.width * 0.5
        let belowY = cocoaBottomY - pillSize.height - gap
        let aboveY = cocoaTopY + gap
        let preferredY = (belowY >= vf.minY + 12) ? belowY : aboveY

        let clampedX = max(vf.minX + 8, min(vf.maxX - pillSize.width - 8, rawX))
        let clampedY = max(vf.minY + 12, min(vf.maxY - pillSize.height - 12, preferredY))
        return CGPoint(x: clampedX, y: clampedY)
    }

    /// Computes a rock-steady bottom anchor for a focused window when Tier 1 (exact caret) & Tier 2 (input element)
    /// are unavailable (e.g. WeChat 4.0 Qt). Never chases the moving mouse cursor, and never flips to the window's top titlebar!
    /// - Places the pill directly beneath the window when room permits; if the window sits near the Dock/screen bottom,
    ///   clamps cleanly inside the bottom edge near the compose area instead of jumping to the top of the screen.
    public static func anchorWindowBottomCocoaOrigin(
        forWindowQuartzRect winQuartz: CGRect,
        pillSize: CGSize,
        primaryScreenHeight: CGFloat,
        visibleFrame vf: CGRect,
        horizontalRatio: CGFloat = 0.5,
        gap: CGFloat = 10
    ) -> CGPoint {
        let cocoaBottomY = primaryScreenHeight - winQuartz.maxY
        let anchorX = winQuartz.origin.x + winQuartz.width * horizontalRatio
        let rawX = anchorX - pillSize.width * 0.5

        let belowY = cocoaBottomY - pillSize.height - gap
        let preferredY: CGFloat
        if belowY >= vf.minY + 12 {
            preferredY = belowY
        } else {
            // Window bottom is flush with Dock/screen bottom: tuck neatly just above the bottom edge instead of flipping to top!
            preferredY = max(vf.minY + 14, cocoaBottomY + 14)
        }

        let clampedX = max(vf.minX + 8, min(vf.maxX - pillSize.width - 8, rawX))
        let clampedY = max(vf.minY + 12, min(vf.maxY - pillSize.height - 12, preferredY))
        return CGPoint(x: clampedX, y: clampedY)
    }

    /// Queries the active text caret or focused input box coordinates using a 3-tier anchor cascade:
    ///   Tier 1: Exact AX text caret bounds (`kAXBoundsForRange`)
    ///   Tier 2: Focused text-input element frame (`kAXPosition` + `kAXSize`) for Electron/Chromium apps (Feishu, Cursor, Chrome)
    ///   Tier 3: Steady focused-window bottom anchor (aligned under the compose box, never chasing the moving mouse cursor)
    public static func getFocusedCaretCocoaOrigin(pillSize: CGSize) -> CGPoint? {
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication,
              isAllowedTarget(bundleID: frontApp.bundleIdentifier ?? "", appName: frontApp.localizedName ?? "") else {
            return nil
        }

        let pid = frontApp.processIdentifier
        let bundleLower = (frontApp.bundleIdentifier ?? "").lowercased()
        let appNameLower = (frontApp.localizedName ?? "").lowercased()
        let appElem = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElem, 0.080)
        enableManualAccessibilityIfNeeded(appElem: appElem, pid: pid)

        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let elem = asAXElement(focusedRef) {
            AXUIElementSetMessagingTimeout(elem, 0.080)

            // Tier 1: Exact caret bounds
            var rangeRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
               let rangeVal = rangeRef {
                var boundsRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    elem,
                    kAXBoundsForRangeParameterizedAttribute as CFString,
                    rangeVal,
                    &boundsRef
                ) == .success, let bVal = asAXValue(boundsRef) {
                    var quartzRect = CGRect.zero
                    if AXValueGetValue(bVal, .cgRect, &quartzRect),
                       quartzRect.height >= 4, quartzRect.height <= 220,
                       (quartzRect.origin.x != 0 || quartzRect.origin.y != 0),
                       let origin = anchorPillCocoaOrigin(forQuartzRect: quartzRect, pillSize: pillSize, gap: 10) {
                        return origin
                    }
                }
            }

            // Tier 2: Focused input element box (ideal for Electron/Feishu/Chrome/Cursor compose boxes)
            if let elemRect = axElementQuartzRect(elem),
               elemRect.width >= 40, elemRect.height >= 16, elemRect.height <= 560,
               let origin = anchorPillCocoaOrigin(forQuartzRect: elemRect, pillSize: pillSize, gap: 8) {
                return origin
            }
        }

        // Tier 3: Steady focused-window bottom anchor (never drifts with mouse movement!)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
           let winElem = asAXElement(winRef),
           let winQuartz = axElementQuartzRect(winElem),
           let primaryScreen = NSScreen.screens.first {
            let primaryHeight = primaryScreen.frame.height
            let winCocoaCenter = CGPoint(
                x: winQuartz.midX,
                y: primaryHeight - winQuartz.midY
            )
            let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(winCocoaCenter) }) ?? NSScreen.main ?? primaryScreen
            let isWeChatSplitMain = (bundleLower.contains("wechat") || bundleLower.contains("xinwechat") || appNameLower.contains("微信"))
                && winQuartz.width >= 680
            // WeChat main window has left sidebar (~30-35% width) + right chat compose box (~65% width).
            let horizontalRatio: CGFloat = isWeChatSplitMain ? 0.64 : 0.50
            return anchorWindowBottomCocoaOrigin(
                forWindowQuartzRect: winQuartz,
                pillSize: pillSize,
                primaryScreenHeight: primaryHeight,
                visibleFrame: activeScreen.visibleFrame,
                horizontalRatio: horizontalRatio,
                gap: 10
            )
        }

        return nil
    }

    /// Captures frontmost app name, window title, and any highlighted text (for Selected-Text Rewrite mode).
    public static func captureCurrentContext() -> ActiveScreenContext {
        let frontApp = NSWorkspace.shared.frontmostApplication
        let appName = frontApp?.localizedName ?? "Unknown"
        let bundleID = frontApp?.bundleIdentifier ?? ""

        guard isAllowedTarget(bundleID: bundleID, appName: appName),
              AXIsProcessTrusted(),
              let pid = frontApp?.processIdentifier else {
            return ActiveScreenContext(appName: appName, bundleID: bundleID, windowTitle: "", selectedText: "", precedingText: "", hasFocusedTextInput: false)
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.035)

        var windowTitle = ""
        var focusedWindow: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow) == .success,
           let win = asAXElement(focusedWindow) {
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
               let titleStr = titleRef as? String {
                windowTitle = String(titleStr.prefix(100))
            }
        }

        var selectedText = ""
        var precedingText = ""
        var editableFocus = true
        var detectedInputKind: InputFieldKind = .unknown
        let lowerAppMeta = (bundleID + " " + appName).lowercased()
        if ["apple.terminal", "iterm", "warp", "ghostty", "alacritty", "kitty"].contains(where: { lowerAppMeta.contains($0) }) {
            detectedInputKind = .terminal
        }
        if bundleID == "com.apple.finder" {
            editableFocus = false
        }

        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let elem = asAXElement(focusedRef) {
            var selectedRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXSelectedTextAttribute as CFString, &selectedRef) == .success,
               let selStr = selectedRef as? String {
                selectedText = String(selStr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1200))
            }
            var valRef: CFTypeRef?
            if selectedText.isEmpty,
               AXUIElementCopyAttributeValue(elem, kAXValueAttribute as CFString, &valRef) == .success,
               let fullVal = valRef as? String,
               !fullVal.isEmpty {
                precedingText = String(fullVal.suffix(140))
            }
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &roleRef) == .success,
               let role = roleRef as? String {
                // Only treat genuinely non-editable controls/desktop as non-input;
                // Qt / Electron / Canvas apps often report AXWindow/AXApplication even when the compose cursor is active.
                let nonEditableRoles: Set<String> = ["AXDesktop", "AXButton", "AXImage", "AXToolbar"]
                if nonEditableRoles.contains(role) {
                    editableFocus = false
                } else {
                    editableFocus = true
                }
                if detectedInputKind == .unknown {
                    var subrole = ""
                    var subRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(elem, kAXSubroleAttribute as CFString, &subRef) == .success,
                       let sr = subRef as? String {
                        subrole = sr
                    }
                    var placeholderLower = ""
                    var phRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(elem, kAXPlaceholderValueAttribute as CFString, &phRef) == .success,
                       let ph = phRef as? String {
                        placeholderLower = ph.lowercased()
                    }
                    var descLower = ""
                    var dRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(elem, kAXDescriptionAttribute as CFString, &dRef) == .success,
                       let d = dRef as? String {
                        descLower = d.lowercased()
                    }
                    let hint = placeholderLower + " " + descLower
                    if role == "AXSearchField" || subrole == "AXSearchField"
                        || (role == "AXTextField" && (hint.contains("search") || hint.contains("搜索") || hint.contains("find") || hint.contains("address") || hint.contains("网址"))) {
                        detectedInputKind = .searchOrSingleLine
                    } else if role == "AXTextArea" {
                        detectedInputKind = .compose
                    }
                }
            }
        }

        let detectedSiteHint = SceneContextClassifier.extractSiteHint(
            bundleID: bundleID,
            appName: appName,
            windowTitle: windowTitle
        )

        return ActiveScreenContext(
            appName: appName,
            bundleID: bundleID,
            windowTitle: windowTitle,
            selectedText: selectedText,
            precedingText: precedingText,
            hasFocusedTextInput: editableFocus,
            inputKind: detectedInputKind,
            siteHint: detectedSiteHint,
            targetPID: pid
        )
    }

    public static func isLikelyEditableFocusNow() -> Bool {
        if let hook = injectionTestHooks?.isLikelyEditableFocus {
            return hook()
        }
        return captureCurrentContext().hasFocusedTextInput
    }

    public static func saveToSafetyClipboard(_ text: String) {
        guard !text.isEmpty else { return }
        if let hook = injectionTestHooks?.onSaveSafetyClipboard {
            hook(text)
            return
        }
        saveToSafetyClipboard(text, on: .general)
    }

    static func saveToSafetyClipboard(_ text: String, on pasteboard: NSPasteboard) {
        guard !text.isEmpty else { return }
        let pbKey = pasteboard.name.rawValue
        clipboardRestoreLock.lock()
        nextClipboardRestoreGeneration &+= 1
        if let existing = pendingClipboardRestores.removeValue(forKey: pbKey) {
            existing.workItem?.cancel()
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        clipboardRestoreLock.unlock()
    }

    // MARK: - Zero-Modifier Unicode Streaming Delta (Works in Electron/Antigravity/Chrome/Cocoa)

    public static func applyCleanUnicodeDelta(from oldText: String, to newText: String) {
        guard isAXTrustedEffective(), oldText != newText else { return }

        let oldChars = Array(oldText)
        let newChars = Array(newText)

        var commonLen = 0
        let minLen = min(oldChars.count, newChars.count)
        while commonLen < minLen && oldChars[commonLen] == newChars[commonLen] {
            commonLen += 1
        }

        let backspaceCount = oldChars.count - commonLen
        if backspaceCount > 0 {
            sendCleanBackspaces(count: backspaceCount)
        }

        if commonLen < newChars.count {
            let suffix = String(newChars[commonLen...])
            typeCleanUnicode(suffix)
        }
    }

    private static func stampAndPost(_ down: CGEvent, _ up: CGEvent, flags: CGEventFlags) {
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticEventMarker)
        up.setIntegerValueField(.eventSourceUserData, value: HotkeyMonitor.syntheticEventMarker)
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }

    /// Explicitly sets `CGEventFlags(rawValue: 0)` to wipe `.maskSecondaryFn`, `.maskAlternate`, and `.maskCommand`
    /// so held Fn/Option keys NEVER turn Backspace into Forward-Delete or Word-Delete!
    public static func sendCleanBackspaces(count: Int, slowRichEditor: Bool = false) {
        guard count > 0, isAXTrustedEffective() else { return }
        if let hook = injectionTestHooks?.onSendCleanBackspaces {
            hook(count, slowRichEditor)
            return
        }
        PetVoiceBridge.shared.enqueueBackspaces(count)
        let source = CGEventSource(stateID: .privateState)
        let deleteKey = CGKeyCode(kVK_Delete)
        let batchSize = slowRichEditor ? 6 : 10
        let batchPauseUs: useconds_t = slowRichEditor ? 2_500 : 1_500
        for i in 0..<count {
            if let down = CGEvent(keyboardEventSource: source, virtualKey: deleteKey, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: deleteKey, keyDown: false) {
                stampAndPost(down, up, flags: CGEventFlags(rawValue: 0))
            }
            if slowRichEditor && count > 1 && i < count - 1 {
                usleep(600)
            }
            // Prevent macOS CGEventTap ring-buffer overflow & Qt/Electron key-queue drops on multi-char backspaces.
            if i > 0 && i % batchSize == 0 {
                usleep(batchPauseUs)
            }
        }
    }

    /// Instant Cmd+A selection for zero-flicker atomic morph when input box contains only the streamed draft.
    public static func sendSelectAllEvent() {
        guard isAXTrustedEffective() else { return }
        if let hook = injectionTestHooks?.onSendSelectAll {
            hook()
            return
        }
        let source = CGEventSource(stateID: .privateState)
        let aKey = CGKeyCode(kVK_ANSI_A)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: aKey, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: aKey, keyDown: false) {
            stampAndPost(down, up, flags: .maskCommand)
        }
    }

    public static func sendCopyEvent() {
        guard AXIsProcessTrusted() else { return }
        let source = CGEventSource(stateID: .privateState)
        let cKey = CGKeyCode(kVK_ANSI_C)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: false) {
            stampAndPost(down, up, flags: .maskCommand)
        }
    }

    public static func sendRightArrowEvent() {
        guard AXIsProcessTrusted() else { return }
        let source = CGEventSource(stateID: .privateState)
        let rightArrow = CGKeyCode(kVK_RightArrow)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: rightArrow, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: rightArrow, keyDown: false) {
            stampAndPost(down, up, flags: CGEventFlags(rawValue: 0))
        }
    }

    /// Returns `true` if a copied compose box contains embedded images, files, or proprietary non-text attachments
    /// that must NOT be flattened by a plain-text `Cmd+A -> Cmd+V` swap.
    public static func pasteboardContainsNonTextRichObject(typeNames: [String]) -> Bool {
        for raw in typeNames {
            let lower = raw.lowercased()
            if lower.contains("tiff")
                || lower.contains("png")
                || lower.contains("jpeg")
                || lower.contains("jpg")
                || lower.contains("gif")
                || lower.contains("webp")
                || lower.contains("heic")
                || lower.contains("image")
                || lower.contains("file-url")
                || lower.contains("filenames")
                || lower.contains("rtfd")
                || lower.contains("pdf")
                || lower.contains("attachment") {
                return true
            }
        }
        return false
    }

    /// Attempts zero-keystroke, sub-millisecond selection of the trailing `count` characters via macOS Accessibility API.
    /// Reads back `kAXSelectedTextRangeAttribute` to confirm the target editor actually honored the range update.
    public static func trySelectTrailingCharactersViaAX(count: Int) -> Bool {
        guard count > 0, isAXTrustedEffective() else {
            return false
        }
        if let hook = injectionTestHooks?.trySelectTrailingViaAX {
            return hook(count)
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              isAllowedTarget(bundleID: frontApp.bundleIdentifier ?? "", appName: frontApp.localizedName ?? "") else {
            return false
        }
        let appElem = AXUIElementCreateApplication(frontApp.processIdentifier)
        AXUIElementSetMessagingTimeout(appElem, 0.040)
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let elem = asAXElement(focusedRef) else {
            return false
        }
        AXUIElementSetMessagingTimeout(elem, 0.040)

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rVal = asAXValue(rangeRef) else {
            return false
        }
        var currentRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rVal, .cfRange, &currentRange),
              currentRange.length == 0,
              currentRange.location >= count else {
            return false
        }

        var valRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXValueAttribute as CFString, &valRef) == .success,
              let fullText = valRef as? String,
              !fullText.isEmpty else {
            return false
        }
        let nsFull = fullText as NSString
        guard currentRange.location <= nsFull.length else { return false }
        let prefixBeforeCaret = nsFull.substring(to: currentRange.location)
        guard prefixBeforeCaret.count >= count else { return false }
        let tailSlice = String(prefixBeforeCaret.suffix(count))
        let utf16Len = (tailSlice as NSString).length
        guard currentRange.location >= utf16Len else { return false }

        var targetRange = CFRange(location: currentRange.location - utf16Len, length: utf16Len)
        guard let newRangeVal = AXValueCreate(.cfRange, &targetRange) else { return false }
        guard AXUIElementSetAttributeValue(elem, kAXSelectedTextRangeAttribute as CFString, newRangeVal) == .success else {
            return false
        }

        var verifyRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXSelectedTextRangeAttribute as CFString, &verifyRef) == .success,
           let vVal = asAXValue(verifyRef) {
            var verifiedRange = CFRange(location: 0, length: 0)
            if AXValueGetValue(vVal, .cfRange, &verifiedRange),
               verifiedRange.location == targetRange.location,
               verifiedRange.length == targetRange.length {
                return true
            }
        }
        return false
    }

    /// Legacy helper retained only for API stability; `finalizeAfterKeyRelease` now uses deterministic `sendCleanBackspaces`
    /// because Electron/Chromium editors swallow `.maskShift` on synthetic `Shift+Left` CGEvents.
    public static func selectLeftCharacters(count: Int, slowRichEditor: Bool = false) {
        guard count > 0, isAXTrustedEffective() else { return }
        if let hook = injectionTestHooks?.onSelectLeftCharacters {
            hook(count, slowRichEditor)
            return
        }
        let source = CGEventSource(stateID: .privateState)
        let leftArrow = CGKeyCode(kVK_LeftArrow)
        let batchSize = slowRichEditor ? 10 : 14
        let batchPauseUs: useconds_t = slowRichEditor ? 2_200 : 1_200
        for i in 0..<count {
            if let down = CGEvent(keyboardEventSource: source, virtualKey: leftArrow, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: leftArrow, keyDown: false) {
                stampAndPost(down, up, flags: .maskShift)
            }
            // Prevent macOS CGEventTap ring-buffer overflow & dropped selections on long drafts in WeChat/Electron.
            if i > 0 && i % batchSize == 0 {
                usleep(batchPauseUs)
            }
        }
    }

    /// Detects whether `Shift+Return` caused a Markdown-aware editor (Antigravity, Notion, Feishu, Obsidian)
    /// to auto-insert the next list prefix (`2. `, `3. `, `- `), and skips typing the duplicate prefix if already present!
    public static func typePostNewlineSkippingEditorAutoMarker(_ bufferedLineStart: String) {
        guard !bufferedLineStart.isEmpty, AXIsProcessTrusted() else { return }

        if let marker = extractLeadingListMarker(bufferedLineStart) {
            usleep(10_000)
            if let liveBox = readCurrentFocusedValue() {
                let trimmedMarker = marker.trimmingCharacters(in: .whitespaces)
                if liveBox.hasSuffix("\n" + marker) || liveBox.hasSuffix("\n" + trimmedMarker + " ") {
                    let remainder = String(bufferedLineStart.dropFirst(marker.count))
                    if !remainder.isEmpty {
                        typeCleanUnicode(remainder)
                    }
                    return
                }
            }
        }
        typeCleanUnicode(bufferedLineStart)
    }

    public static func extractLeadingListMarker(_ text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"^(\d+\.\s+|[-*•]\s+)"#) else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    public static func containsDuplicatedListMarker(in actualBox: String, expected: String) -> Bool {
        guard actualBox != expected else { return false }
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^[ \t]*(\d+\.|[-*•])\s+\1\s+"#) else { return false }
        let range = NSRange(actualBox.startIndex..<actualBox.endIndex, in: actualBox)
        let expectedRange = NSRange(expected.startIndex..<expected.endIndex, in: expected)
        return regex.firstMatch(in: actualBox, range: range) != nil && regex.firstMatch(in: expected, range: expectedRange) == nil
    }

    public static func collapseDuplicatedListMarkers(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^([ \t]*)(\d+\.|[-*•])\s+\2\s+"#) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1$2 ")
    }

    public static func typeCleanUnicode(_ text: String) {
        guard !text.isEmpty, isAXTrustedEffective() else { return }
        if let hook = injectionTestHooks?.onTypeCleanUnicode {
            hook(text)
            return
        }
        PetVoiceBridge.shared.enqueueTypedText(text)
        let lines = text.components(separatedBy: "\n")
        for (lineIdx, line) in lines.enumerated() {
            if !line.isEmpty {
                if lineIdx > 0 {
                    typePostNewlineSkippingEditorAutoMarker(line)
                } else {
                    typeRawUnicodeLine(line)
                }
            }
            if lineIdx < lines.count - 1 {
                sendSoftNewlineShiftReturn()
            }
        }
    }

    fileprivate static func sendSoftNewlineShiftReturn() {
        guard AXIsProcessTrusted() else { return }
        let source = CGEventSource(stateID: .privateState)
        let returnKey = CGKeyCode(kVK_Return)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: false) {
            stampAndPost(down, up, flags: .maskShift)
        }
    }

    private static func typeRawUnicodeLine(_ text: String) {
        guard !text.isEmpty, AXIsProcessTrusted() else { return }
        let source = CGEventSource(stateID: .privateState)
        let utf16Units = Array(text.utf16)
        let chunkSize = 12

        var idx = 0
        while idx < utf16Units.count {
            let end = min(idx + chunkSize, utf16Units.count)
            var slice = Array(utf16Units[idx..<end])
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                stampAndPost(down, up, flags: CGEventFlags(rawValue: 0))
            }
            idx = end
        }
    }

    public struct PasteboardSnapshot {
        public let items: [[NSPasteboard.PasteboardType: Data]]
        public let wasOriginallyEmpty: Bool
        public let isComplete: Bool

        public init(items: [[NSPasteboard.PasteboardType: Data]], wasOriginallyEmpty: Bool, isComplete: Bool) {
            self.items = items
            self.wasOriginallyEmpty = wasOriginallyEmpty
            self.isComplete = isComplete
        }
    }

    private static func isTiffPasteboardType(_ raw: String) -> Bool {
        raw == NSPasteboard.PasteboardType.tiff.rawValue
            || raw == "public.tiff"
            || raw == "NeXT TIFF v4.0 pasteboard type"
    }

    private static func isLosslessImageOrFilePasteboardType(_ raw: String) -> Bool {
        raw == NSPasteboard.PasteboardType.png.rawValue
            || raw == "public.png"
            || raw == "Apple PNG pasteboard type"
            || raw == NSPasteboard.PasteboardType.fileURL.rawValue
            || raw == "public.file-url"
            || raw == "NSFilenamesPboardType"
    }

    private static func isFilePromisePasteboardType(_ raw: String) -> Bool {
        raw.contains("promised")
            || raw == "NSFilesPromisePboardType"
            || raw == "com.apple.pasteboard.promised-file-url"
            || raw == "com.apple.pasteboard.promised-file-content-type"
    }

    private static func transcodeTIFFToLosslessPNG(_ tiffData: Data) -> Data? {
        guard let rep = NSBitmapImageRep(data: tiffData) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    public static func capturePasteboardSnapshot(
        _ pasteboard: NSPasteboard,
        maxBytes: Int = 8 * 1024 * 1024
    ) -> PasteboardSnapshot {
        let rawItems = pasteboard.pasteboardItems ?? []
        if rawItems.isEmpty {
            return PasteboardSnapshot(items: [], wasOriginallyEmpty: true, isComplete: true)
        }
        var totalSavedBytes = 0
        var savedItems: [[NSPasteboard.PasteboardType: Data]] = []
        var complete = true
        for item in rawItems {
            let types = item.types
            if types.isEmpty { continue }
            // Capture compact/primary representations (file-url, PNG, UTF-8, RTF, HTML) BEFORE uncompressed Retina TIFFs
            // so a multi-megabyte TIFF never starves compact flavors or triggers false incomplete warnings!
            let orderedTypes = types.filter { !isTiffPasteboardType($0.rawValue) }
                + types.filter { isTiffPasteboardType($0.rawValue) }

            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            var hasLosslessImageOrFile = false
            var droppedNonRedundantPayload = false
            var hasUnfulfilledFilePromise = false

            for type in orderedTypes {
                let raw = type.rawValue
                if let data = item.data(forType: type) {
                    if totalSavedBytes + data.count <= maxBytes {
                        dict[type] = data
                        totalSavedBytes += data.count
                        if isLosslessImageOrFilePasteboardType(raw) {
                            hasLosslessImageOrFile = true
                        }
                    } else if isTiffPasteboardType(raw) {
                        if hasLosslessImageOrFile {
                            // Redundant uncompressed TIFF alongside already-captured lossless PNG or file URL.
                            continue
                        } else if let pngData = transcodeTIFFToLosslessPNG(data),
                                  totalSavedBytes + pngData.count <= maxBytes {
                            dict[.png] = pngData
                            totalSavedBytes += pngData.count
                            hasLosslessImageOrFile = true
                        } else {
                            droppedNonRedundantPayload = true
                        }
                    } else {
                        droppedNonRedundantPayload = true
                    }
                } else if isFilePromisePasteboardType(raw) {
                    hasUnfulfilledFilePromise = true
                }
            }

            if dict.isEmpty {
                complete = false
            } else {
                savedItems.append(dict)
                if droppedNonRedundantPayload || (hasUnfulfilledFilePromise && !hasLosslessImageOrFile) {
                    complete = false
                }
            }
        }
        return PasteboardSnapshot(items: savedItems, wasOriginallyEmpty: false, isComplete: complete)
    }

    public static func restorePasteboardSnapshot(_ pasteboard: NSPasteboard, snapshot: PasteboardSnapshot) {
        if snapshot.wasOriginallyEmpty {
            pasteboard.clearContents()
            return
        }
        guard !snapshot.items.isEmpty else { return }
        pasteboard.clearContents()
        let restored: [NSPasteboardItem] = snapshot.items.map { dict in
            let pbItem = NSPasteboardItem()
            for (type, data) in dict {
                pbItem.setData(data, forType: type)
            }
            return pbItem
        }
        pasteboard.writeObjects(restored)
    }

    private struct PendingClipboardRestore {
        var generation: UInt64
        var pasteboardRawName: String
        var originalSnapshot: PasteboardSnapshot
        var lastWrittenChangeCount: Int
        var restoreDelaySeconds: TimeInterval
        var workItem: DispatchWorkItem?
    }

    private static let clipboardRestoreLock = NSLock()
    nonisolated(unsafe) private static var pendingClipboardRestores: [String: PendingClipboardRestore] = [:]
    nonisolated(unsafe) private static var nextClipboardRestoreGeneration: UInt64 = 0
    nonisolated(unsafe) private static var cancelPendingRestoreCount: Int = 0
    nonisolated(unsafe) private static var reschedulePendingRestoreCount: Int = 0

    static var cancelPendingClipboardRestoreCallCountForTesting: Int {
        clipboardRestoreLock.lock()
        defer { clipboardRestoreLock.unlock() }
        return cancelPendingRestoreCount
    }

    static var reschedulePendingClipboardRestoreCallCountForTesting: Int {
        clipboardRestoreLock.lock()
        defer { clipboardRestoreLock.unlock() }
        return reschedulePendingRestoreCount
    }

    static func hasPendingClipboardRestore(on pasteboard: NSPasteboard = .general) -> Bool {
        clipboardRestoreLock.lock()
        defer { clipboardRestoreLock.unlock() }
        return pendingClipboardRestores[pasteboard.name.rawValue]?.workItem != nil
    }

    static func hasPreservedClipboardSnapshot(on pasteboard: NSPasteboard = .general) -> Bool {
        clipboardRestoreLock.lock()
        defer { clipboardRestoreLock.unlock() }
        return pendingClipboardRestores[pasteboard.name.rawValue] != nil
    }

    /// Cancels any scheduled clipboard-restore work item before a new dictation session or a new clipboard paste
    /// overwrites the pasteboard, preventing a prior utterance's timer from firing mid-sentence during rapid speech.
    /// When `clearPreservedSnapshot` is `false` and the pasteboard still holds our prior dictated payload,
    /// the earliest pre-dictation user clipboard snapshot stays preserved until the final utterance settles.
    public static func cancelPendingClipboardRestore(
        on pasteboard: NSPasteboard = .general,
        clearPreservedSnapshot: Bool = false
    ) {
        let key = pasteboard.name.rawValue
        clipboardRestoreLock.lock()
        cancelPendingRestoreCount += 1
        nextClipboardRestoreGeneration &+= 1
        if var entry = pendingClipboardRestores[key] {
            entry.workItem?.cancel()
            entry.workItem = nil
            if clearPreservedSnapshot || pasteboard.changeCount != entry.lastWrittenChangeCount {
                pendingClipboardRestores.removeValue(forKey: key)
            } else {
                entry.generation = nextClipboardRestoreGeneration
                pendingClipboardRestores[key] = entry
            }
        }
        clipboardRestoreLock.unlock()
    }

    /// Reschedules restoration of a preserved pre-dictation clipboard snapshot if a new dictation session
    /// cancelled the prior timer and then ended or cancelled without pasting via the clipboard.
    public static func reschedulePendingClipboardRestoreIfNeeded(
        on pasteboard: NSPasteboard = .general,
        delaySeconds: TimeInterval? = nil,
        enforceMinimumRestoreDelay: Bool = true
    ) {
        let key = pasteboard.name.rawValue
        clipboardRestoreLock.lock()
        reschedulePendingRestoreCount += 1
        guard var entry = pendingClipboardRestores[key], entry.workItem == nil else {
            clipboardRestoreLock.unlock()
            return
        }
        guard pasteboard.changeCount == entry.lastWrittenChangeCount else {
            pendingClipboardRestores.removeValue(forKey: key)
            clipboardRestoreLock.unlock()
            return
        }
        nextClipboardRestoreGeneration &+= 1
        let gen = nextClipboardRestoreGeneration
        entry.generation = gen
        let requestedDelay = delaySeconds ?? entry.restoreDelaySeconds
        let effectiveDelay = enforceMinimumRestoreDelay ? max(0.85, requestedDelay) : max(0.01, requestedDelay)
        entry.restoreDelaySeconds = effectiveDelay
        pendingClipboardRestores[key] = entry
        let scheduled = stagePendingClipboardRestoreLocked(
            pbKey: key,
            generation: gen,
            pasteboard: pasteboard,
            writtenChangeCount: entry.lastWrittenChangeCount,
            delaySeconds: effectiveDelay
        )
        clipboardRestoreLock.unlock()
        if let scheduled {
            DispatchQueue.main.asyncAfter(deadline: .now() + scheduled.delay, execute: scheduled.workItem)
        }
    }

    private static func executePendingClipboardRestore(pasteboardRawName: String, generation: UInt64) {
        clipboardRestoreLock.lock()
        guard let pending = pendingClipboardRestores[pasteboardRawName],
              pending.generation == generation else {
            clipboardRestoreLock.unlock()
            return
        }
        pendingClipboardRestores.removeValue(forKey: pasteboardRawName)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(pasteboardRawName))
        let currentCC = pasteboard.changeCount
        guard currentCC == pending.lastWrittenChangeCount else {
            clipboardRestoreLock.unlock()
            appendInjectionTrace("pasteRestore skipped=changeCountMoved expected=\(pending.lastWrittenChangeCount) actual=\(currentCC)")
            return
        }
        if pending.originalSnapshot.wasOriginallyEmpty || !pending.originalSnapshot.items.isEmpty {
            restorePasteboardSnapshot(pasteboard, snapshot: pending.originalSnapshot)
        }
        let shouldNotifyIncomplete = !pending.originalSnapshot.isComplete
        clipboardRestoreLock.unlock()

        if shouldNotifyIncomplete {
            NotificationCenter.default.post(name: incompleteClipboardRestoreNotification, object: nil)
        }
    }

    private static func stagePendingClipboardRestoreLocked(
        pbKey: String,
        generation: UInt64,
        pasteboard: NSPasteboard,
        writtenChangeCount: Int,
        delaySeconds: TimeInterval
    ) -> (workItem: DispatchWorkItem, delay: TimeInterval)? {
        guard var currentEntry = pendingClipboardRestores[pbKey],
              currentEntry.generation == generation,
              pasteboard.changeCount == writtenChangeCount else {
            return nil
        }
        let workItem = DispatchWorkItem {
            executePendingClipboardRestore(pasteboardRawName: pbKey, generation: generation)
        }
        currentEntry.workItem = workItem
        pendingClipboardRestores[pbKey] = currentEntry
        return (workItem, delaySeconds)
    }

    private static func captureOrPreserveOriginalSnapshotLocked(
        pasteboard: NSPasteboard,
        pbKey: String
    ) -> (snapshot: PasteboardSnapshot, reusedExisting: Bool, previousEntry: PendingClipboardRestore?) {
        let existing = pendingClipboardRestores[pbKey]
        existing?.workItem?.cancel()
        if let existing, pasteboard.changeCount == existing.lastWrittenChangeCount {
            return (existing.originalSnapshot, true, existing)
        }
        pendingClipboardRestores.removeValue(forKey: pbKey)
        return (capturePasteboardSnapshot(pasteboard), false, nil)
    }

    private static func writePasteboardAndStagePendingRestoreLocked(
        _ text: String,
        pasteboard: NSPasteboard,
        pbKey: String,
        savedSnapshot: PasteboardSnapshot,
        restoreDelaySeconds: TimeInterval
    ) -> (generation: UInt64, writtenChangeCount: Int) {
        nextClipboardRestoreGeneration &+= 1
        let writeGen = nextClipboardRestoreGeneration
        pendingClipboardRestores[pbKey]?.workItem?.cancel()
        pasteboard.clearContents()
        if !pasteboard.setString(text, forType: .string) {
            _ = pasteboard.writeObjects([text as NSString])
        }
        let writtenChangeCount = pasteboard.changeCount
        pendingClipboardRestores[pbKey] = PendingClipboardRestore(
            generation: writeGen,
            pasteboardRawName: pbKey,
            originalSnapshot: savedSnapshot,
            lastWrittenChangeCount: writtenChangeCount,
            restoreDelaySeconds: restoreDelaySeconds,
            workItem: nil
        )
        return (writeGen, writtenChangeCount)
    }

    private static func abortAtomicProbeAndRestoreClipboard(
        pasteboard: NSPasteboard,
        pbKey: String,
        savedSnapshot: PasteboardSnapshot
    ) {
        sendRightArrowEvent()
        clipboardRestoreLock.lock()
        nextClipboardRestoreGeneration &+= 1
        pendingClipboardRestores.removeValue(forKey: pbKey)
        restorePasteboardSnapshot(pasteboard, snapshot: savedSnapshot)
        clipboardRestoreLock.unlock()
        usleep(18_000)
    }

    /// Zero-rewind atomic replacement for rich editors (like WeChat 4.0 Qt) that hide `kAXValueAttribute`:
    /// 1. Snapshots user's original clipboard (or preserves earliest snapshot across rapid consecutive utterances).
    /// 2. Sends `Cmd+A` (1 instant key, zero backwards selection animation) + `Cmd+C` and polls `changeCount` up to 220ms.
    /// 3. Verifies no images/files/attachments exist and merges `finalText` safely (preserving any earlier user-typed prefix).
    /// 4. Writes merged text, waits `prePasteDelayUs`, sends `Cmd+V` while the full box is already selected (1-frame swap!).
    /// 5. Restores the original clipboard after `restoreDelaySeconds` only if generation & `changeCount` haven't moved.
    public static func tryAtomicSelectAllCopyReplace(
        alreadyEmitted: String,
        finalText: String,
        prePasteDelayUs: useconds_t = 55_000,
        restoreDelaySeconds: TimeInterval = 1.50
    ) -> (succeeded: Bool, reason: String) {
        guard !finalText.isEmpty, isAXTrustedEffective() else {
            return (false, "untrusted")
        }
        if let hook = injectionTestHooks?.tryAtomicSelectAllCopyReplace {
            return hook(alreadyEmitted, finalText)
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           !isAllowedTarget(bundleID: front.bundleIdentifier ?? "", appName: front.localizedName ?? "") {
            return (false, "blockedApp")
        }

        let pasteboard = NSPasteboard.general
        let pbKey = pasteboard.name.rawValue
        clipboardRestoreLock.lock()
        nextClipboardRestoreGeneration &+= 1
        let prepGen = nextClipboardRestoreGeneration
        let prep = captureOrPreserveOriginalSnapshotLocked(pasteboard: pasteboard, pbKey: pbKey)
        let savedSnapshot = prep.snapshot
        if prep.reusedExisting, var preserved = prep.previousEntry {
            preserved.workItem = nil
            preserved.generation = prepGen
            pendingClipboardRestores[pbKey] = preserved
        }
        clipboardRestoreLock.unlock()

        if !savedSnapshot.isComplete {
            return (false, "largeOrPromiseClipboardGuard")
        }
        let preCopyCC = pasteboard.changeCount

        sendSelectAllEvent()
        usleep(35_000)
        sendCopyEvent()

        // Poll pasteboard changeCount (typically completes in 15–45ms in WeChat Qt, max 220ms).
        var copyCompleted = false
        for _ in 0..<28 {
            usleep(8_000)
            if pasteboard.changeCount != preCopyCC {
                copyCompleted = true
                break
            }
        }

        guard copyCompleted else {
            sendRightArrowEvent()
            usleep(18_000)
            return (false, "copyTimeout")
        }

        let copiedTypes: [String] = (pasteboard.pasteboardItems ?? []).flatMap { $0.types.map(\.rawValue) }
        if pasteboardContainsNonTextRichObject(typeNames: copiedTypes) {
            abortAtomicProbeAndRestoreClipboard(pasteboard: pasteboard, pbKey: pbKey, savedSnapshot: savedSnapshot)
            return (false, "richMediaGuard")
        }

        guard let copiedText = pasteboard.string(forType: .string),
              let merged = LiveInputSession.buildMergedBoxReplacement(
                boxText: copiedText,
                alreadyEmitted: alreadyEmitted,
                finalText: finalText
              ) else {
            abortAtomicProbeAndRestoreClipboard(pasteboard: pasteboard, pbKey: pbKey, savedSnapshot: savedSnapshot)
            return (false, "noMatch")
        }

        let safeRestoreDelay = max(1.35, restoreDelaySeconds)
        clipboardRestoreLock.lock()
        let writeState = writePasteboardAndStagePendingRestoreLocked(
            merged,
            pasteboard: pasteboard,
            pbKey: pbKey,
            savedSnapshot: savedSnapshot,
            restoreDelaySeconds: safeRestoreDelay
        )
        clipboardRestoreLock.unlock()

        if prePasteDelayUs > 0 {
            sleepMicrosecondsEffective(prePasteDelayUs)
        }

        sendPasteCommand()

        clipboardRestoreLock.lock()
        let scheduled = stagePendingClipboardRestoreLocked(
            pbKey: pbKey,
            generation: writeState.generation,
            pasteboard: pasteboard,
            writtenChangeCount: writeState.writtenChangeCount,
            delaySeconds: safeRestoreDelay
        )
        clipboardRestoreLock.unlock()
        if let scheduled {
            DispatchQueue.main.asyncAfter(deadline: .now() + scheduled.delay, execute: scheduled.workItem)
        }

        return (true, merged == finalText ? "exactFull" : "mergedPrefix")
    }

    public static let incompleteClipboardRestoreNotification = Notification.Name(
        "TypeZeroIncompleteClipboardRestoreNotification"
    )

    /// When the user's clipboard holds an oversized (>8 MiB Retina TIFF) or lazy-promised payload,
    /// only short single-line phrases (`<= 48` chars) bypass `NSPasteboard` via instant CGEvent Unicode typing;
    /// longer or multi-line outputs still use atomic `Cmd+V` so Electron/Web editors never drop characters.
    public static func shouldUseDirectUnicodeForIncompleteClipboard(
        _ text: String,
        maxDirectChars: Int = 48
    ) -> Bool {
        guard !text.isEmpty, text.count <= maxDirectChars else { return false }
        return !text.contains("\n") && !text.contains("\r")
    }

    /// Universal 100% reliable clipboard paste with snapshot restoration (works in WeChat Qt, Electron, Web, and native editors).
    /// - Waits `prePasteDelayUs` after setting `NSPasteboard` so macOS `pboard` and Qt `QCocoaClipboard` see the new `changeCount` before `Cmd+V`.
    /// - Uses a cancellable generation-tagged `DispatchWorkItem` and preserves the earliest user clipboard snapshot across rapid consecutive utterances.
    public static func pasteViaClipboardPreservingSnapshot(
        _ text: String,
        prePasteDelayUs: useconds_t = 35_000,
        restoreDelaySeconds: TimeInterval = 1.00
    ) {
        pasteViaClipboardPreservingSnapshot(
            text,
            prePasteDelayUs: prePasteDelayUs,
            restoreDelaySeconds: restoreDelaySeconds,
            pasteboard: .general,
            postSyntheticKeyEvent: true,
            enforceMinimumRestoreDelay: true
        )
    }

    public static func sendPasteCommand() {
        guard isAXTrustedEffective() else { return }
        let source = CGEventSource(stateID: .privateState)
        if let keyDown = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
           let keyUp = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) {
            stampAndPost(keyDown, keyUp, flags: .maskCommand)
        }
    }

    enum PreparedClipboardPaste {
        case testHook(text: String, restoreDelaySeconds: TimeInterval)
        case directUnicode(text: String)
        case pasteboardReady(pbKey: String, pasteboard: NSPasteboard, generation: UInt64, writtenChangeCount: Int, restoreDelaySeconds: TimeInterval)
    }

    static func prepareClipboardPaste(
        _ text: String,
        restoreDelaySeconds: TimeInterval = 1.00,
        pasteboard: NSPasteboard = .general,
        postSyntheticKeyEvent: Bool = true,
        enforceMinimumRestoreDelay: Bool = true
    ) -> PreparedClipboardPaste? {
        guard !text.isEmpty, isAXTrustedEffective() else { return nil }
        injectionTestHooks?.onPrepareClipboardWrite?(text)
        if injectionTestHooks?.onPasteText != nil { return .testHook(text: text, restoreDelaySeconds: restoreDelaySeconds) }
        if postSyntheticKeyEvent, let front = NSWorkspace.shared.frontmostApplication,
           !isAllowedTarget(bundleID: front.bundleIdentifier ?? "", appName: front.localizedName ?? "") { return nil }

        let pbKey = pasteboard.name.rawValue
        clipboardRestoreLock.lock()
        let prep = captureOrPreserveOriginalSnapshotLocked(pasteboard: pasteboard, pbKey: pbKey)
        let savedSnapshot = prep.snapshot
        if !savedSnapshot.isComplete && shouldUseDirectUnicodeForIncompleteClipboard(text) {
            var scheduledResume: (workItem: DispatchWorkItem, delay: TimeInterval)? = nil
            if prep.reusedExisting, var preserved = prep.previousEntry {
                nextClipboardRestoreGeneration &+= 1
                let resumeGen = nextClipboardRestoreGeneration
                preserved.generation = resumeGen
                let resumeDelay = enforceMinimumRestoreDelay ? max(0.85, preserved.restoreDelaySeconds) : max(0.01, preserved.restoreDelaySeconds)
                preserved.restoreDelaySeconds = resumeDelay
                pendingClipboardRestores[pbKey] = preserved
                scheduledResume = stagePendingClipboardRestoreLocked(pbKey: pbKey, generation: resumeGen, pasteboard: pasteboard, writtenChangeCount: preserved.lastWrittenChangeCount, delaySeconds: resumeDelay)
            }
            clipboardRestoreLock.unlock()
            if let scheduledResume { DispatchQueue.main.asyncAfter(deadline: .now() + scheduledResume.delay, execute: scheduledResume.workItem) }
            return .directUnicode(text: text)
        }

        let effectiveRestoreDelay = enforceMinimumRestoreDelay ? max(0.85, restoreDelaySeconds) : max(0.01, restoreDelaySeconds)
        let writeState = writePasteboardAndStagePendingRestoreLocked(text, pasteboard: pasteboard, pbKey: pbKey, savedSnapshot: savedSnapshot, restoreDelaySeconds: effectiveRestoreDelay)
        clipboardRestoreLock.unlock()
        if !savedSnapshot.isComplete {
            appendInjectionTrace("pasteFallback reason=incompleteClipboardLongCmdV chars=\(text.count) partialItems=\(savedSnapshot.items.count)")
        }
        return .pasteboardReady(pbKey: pbKey, pasteboard: pasteboard, generation: writeState.generation, writtenChangeCount: writeState.writtenChangeCount, restoreDelaySeconds: effectiveRestoreDelay)
    }

    static func commitPreparedClipboardPaste(_ prepared: PreparedClipboardPaste, prePasteHookDelayUs: useconds_t = 0, postSyntheticKeyEvent: Bool = true) {
        switch prepared {
        case .testHook(let text, let restoreDelaySeconds):
            injectionTestHooks?.onPasteText?(text, prePasteHookDelayUs, restoreDelaySeconds)
        case .directUnicode(let text):
            appendInjectionTrace("pasteFallback reason=incompleteClipboardDirectShort chars=\(text.count)")
            typeRawUnicodeLine(text)
        case .pasteboardReady(let pbKey, let pasteboard, let generation, let writtenChangeCount, let restoreDelaySeconds):
            if postSyntheticKeyEvent { sendPasteCommand() }
            clipboardRestoreLock.lock()
            let scheduled = stagePendingClipboardRestoreLocked(pbKey: pbKey, generation: generation, pasteboard: pasteboard, writtenChangeCount: writtenChangeCount, delaySeconds: restoreDelaySeconds)
            clipboardRestoreLock.unlock()
            if let scheduled { DispatchQueue.main.asyncAfter(deadline: .now() + scheduled.delay, execute: scheduled.workItem) }
        }
    }

    static func pasteViaClipboardPreservingSnapshot(
        _ text: String, prePasteDelayUs: useconds_t = 35_000, restoreDelaySeconds: TimeInterval = 1.00,
        pasteboard: NSPasteboard, postSyntheticKeyEvent: Bool, enforceMinimumRestoreDelay: Bool
    ) {
        guard let prepared = prepareClipboardPaste(text, restoreDelaySeconds: restoreDelaySeconds, pasteboard: pasteboard, postSyntheticKeyEvent: postSyntheticKeyEvent, enforceMinimumRestoreDelay: enforceMinimumRestoreDelay) else { return }
        if case .pasteboardReady = prepared, prePasteDelayUs > 0 { sleepMicrosecondsEffective(prePasteDelayUs) }
        commitPreparedClipboardPaste(prepared, prePasteHookDelayUs: prePasteDelayUs, postSyntheticKeyEvent: postSyntheticKeyEvent)
    }

    public static func injectTextAtCursor(_ text: String, in context: ActiveScreenContext? = nil) {
        PetVoiceBridge.shared.enqueueTypedText(text)
        let isRichSlow = context?.prefersAtomicPolishReplacement ?? false
        pasteViaClipboardPreservingSnapshot(
            text,
            prePasteDelayUs: isRichSlow ? 55_000 : 35_000,
            restoreDelaySeconds: isRichSlow ? 1.50 : 1.00
        )
    }

    private static let traceLock = NSLock()
    nonisolated(unsafe) private static var customTraceLogURL: URL?
    private static let isAutomatedTestProcess: Bool = {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil || env["XCTestSessionIdentifier"] != nil || env["TZ_ISOLATE_TRACE_LOG"] == "1" {
            return true
        }
        if NSClassFromString("XCTestCase") != nil {
            return true
        }
        return CommandLine.arguments.contains { arg in
            arg.contains("swiftpm-testing-helper") || arg.contains(".xctest") || arg.contains("TypeZeroPackageTests")
        }
    }()

    public static func setTraceLogURLForTesting(_ url: URL?) {
        traceLock.lock()
        customTraceLogURL = url
        traceLock.unlock()
    }

    public static func resolvedTraceLogURL() -> URL? {
        if let override = customTraceLogURL {
            try? FileManager.default.createDirectory(at: override.deletingLastPathComponent(), withIntermediateDirectories: true)
            return override
        }
        if let envPath = ProcessInfo.processInfo.environment["TYPEZERO_TRACE_LOG_PATH"], !envPath.isEmpty {
            let envURL = URL(fileURLWithPath: envPath)
            try? FileManager.default.createDirectory(at: envURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            return envURL
        }
        if isAutomatedTestProcess {
            let testDir = FileManager.default.temporaryDirectory.appendingPathComponent("TypeZero-TestTrace", isDirectory: true)
            try? FileManager.default.createDirectory(at: testDir, withIntermediateDirectories: true)
            return testDir.appendingPathComponent("injection-trace.log")
        }
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("TypeZero", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("injection-trace.log")
    }

    /// Non-sensitive structural trace (lengths, branch names, and pasteboard changeCount only — NEVER logs user text).
    /// Automatically isolated to a temporary directory under `swift test` / `XCTest` so stress tests never pollute user logs.
    public static func appendInjectionTrace(_ line: String) {
        traceLock.lock()
        defer { traceLock.unlock() }
        guard let logURL = resolvedTraceLogURL() else {
            return
        }
        let entry = "\(Int(Date().timeIntervalSince1970)) \(line)\n"
        guard let data = entry.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: logURL.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? UInt64,
           size > 65_536 {
            try? data.write(to: logURL, options: .atomic)
            return
        }
        if let fh = try? FileHandle(forWritingTo: logURL) {
            fh.seekToEndOfFile()
            fh.write(data)
            try? fh.close()
        } else {
            try? data.write(to: logURL, options: .atomic)
        }
    }
}
