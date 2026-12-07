import Foundation
import AppKit
import ApplicationServices

/// Tracks a post-dictation manual-edit observation window so user word corrections
/// (whether edited and paused, edited right before Enter / mouse-click Send, edited across multiple words,
/// or edited right before switching to TypeZero's Dictionary view) are captured in sub-second latency
/// and reflected immediately in `PersonalLexiconStore`.
struct AutoLearnObservationSession {
    let injectedText: String
    var baselineBoxText: String?
    var activeReferenceText: String
    let expectedBundleID: String
    let wasInsideSandbox: Bool
    let generationCount: Int
    let startedAt: Date
    var lastActivityAt: Date
    var latestEditedSnapshot: String?
    var learnedPairKeys: Set<String>
    var task: Task<Void, Never>?
    var activityProbeTask: Task<Void, Never>?
    var postClickTask: Task<Void, Never>?
}

private enum AutoLearnAXState {
    static let manualAXLock = NSLock()
    nonisolated(unsafe) static var manualAXEnabledPIDs: Set<pid_t> = []
    static let axQueue = DispatchQueue(label: "io.github.typezero.autolearn.ax", qos: .utility)
}

extension AppState {

    func wireAutoLearnActivityHooks() {
        hotkeyMonitor.onUserKeyActivity = { [weak self] in
            self?.handleAutoLearnUserKeyActivity()
        }
        hotkeyMonitor.onUserMouseDownActivity = { [weak self] in
            self?.handleAutoLearnUserMouseDown()
        }
    }

    private func endAutoLearnSession() {
        activeAutoLearnSession?.task?.cancel()
        activeAutoLearnSession?.activityProbeTask?.cancel()
        activeAutoLearnSession?.postClickTask?.cancel()
        activeAutoLearnSession = nil
        hotkeyMonitor.setAutoLearnActivityTracking(false)
    }

    /// Starts an event-driven + fast adaptive observation loop after dictation finishes:
    /// - Captures `baselineBoxText` right after injection settles (~120ms) for accurate mid-document alignment.
    /// - Polls at 0.35s while active (learns in ~0.4–0.7s once two consecutive snapshots stabilize) and stays alive
    ///   while the user keeps editing (up to 45s total, 18s idle timeout).
    /// - Advances baseline after each learned fix so multiple sequential word fixes in one utterance are all captured.
    /// - Keystroke & mouse-down hooks keep `latestEditedSnapshot` fresh within ~220ms so hitting Enter, clicking Send,
    ///   switching apps to check Dictionary, or starting the next dictation immediately flushes learning with zero drops.
    func scheduleAutoLearnObservation(injectedText: String, expectedBundleID: String, wasInsideSandbox: Bool) {
        endAutoLearnSession()

        let trimmedOrig = injectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedOrig.count >= 2 else { return }

        let now = Date()
        let generationCount = history.count
        var session = AutoLearnObservationSession(
            injectedText: injectedText,
            baselineBoxText: nil,
            activeReferenceText: injectedText,
            expectedBundleID: expectedBundleID,
            wasInsideSandbox: wasInsideSandbox,
            generationCount: generationCount,
            startedAt: now,
            lastActivityAt: now,
            latestEditedSnapshot: nil,
            learnedPairKeys: [],
            task: nil,
            activityProbeTask: nil,
            postClickTask: nil
        )

        hotkeyMonitor.setAutoLearnActivityTracking(true)

        let task = Task { @MainActor [weak self] in
            // 1. Capture post-injection baseline once host app has committed pasted text (~120ms)
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            guard let self,
                  !self.isSessionActive,
                  self.history.count == generationCount,
                  self.activeAutoLearnSession?.generationCount == generationCount else {
                return
            }

            if let initialBox = await self.readCurrentInputAsyncForAutoLearn(
                expectedBundleID: expectedBundleID,
                wasInsideSandbox: wasInsideSandbox
            ) {
                let trimmedInitial = initialBox.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedInitial.isEmpty {
                    self.activeAutoLearnSession?.baselineBoxText = initialBox
                }
            }

            // 2. Fast adaptive polling loop (0.35s active cadence -> ~0.4-0.7s capture after edit stabilizes)
            var snapshots: [String] = []
            while !Task.isCancelled {
                guard let current = self.activeAutoLearnSession,
                      !self.isSessionActive,
                      self.history.count == generationCount,
                      current.generationCount == generationCount else {
                    return
                }

                let elapsed = Date().timeIntervalSince(current.startedAt)
                let idle = Date().timeIntervalSince(current.lastActivityAt)
                if elapsed > 45.0 || idle > 18.0 {
                    break
                }

                let pollIntervalSec: Double = (elapsed < 8.0 || idle < 6.0) ? 0.35 : 0.65
                try? await Task.sleep(nanoseconds: UInt64(pollIntervalSec * 1_000_000_000))
                guard !Task.isCancelled else { return }

                guard let active = self.activeAutoLearnSession,
                      !self.isSessionActive,
                      self.history.count == generationCount,
                      active.generationCount == generationCount else {
                    return
                }

                guard let boxVal = await self.readCurrentInputAsyncForAutoLearn(
                    expectedBundleID: expectedBundleID,
                    wasInsideSandbox: wasInsideSandbox
                ) else {
                    // Focus left expected app or input element became unreadable -> flush cached edit immediately
                    if let cached = self.activeAutoLearnSession?.latestEditedSnapshot {
                        _ = self.applyAutoLearnCandidates(editedBoxValue: cached, advanceBaseline: true)
                    }
                    snapshots.removeAll()
                    continue
                }

                let trimmedBox = boxVal.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedBox.isEmpty {
                    // Input box was cleared (e.g. user clicked Send) -> flush cached pre-send snapshot immediately!
                    if let cached = self.activeAutoLearnSession?.latestEditedSnapshot {
                        let flushed = self.applyAutoLearnCandidates(editedBoxValue: cached, advanceBaseline: true)
                        if flushed {
                            self.endAutoLearnSession()
                            return
                        }
                    }
                    snapshots.removeAll()
                    continue
                }

                let refText = self.activeAutoLearnSession?.baselineBoxText ?? active.activeReferenceText
                let trimmedRef = refText.trimmingCharacters(in: .whitespacesAndNewlines)

                if trimmedBox != trimmedRef {
                    if self.activeAutoLearnSession?.latestEditedSnapshot != boxVal {
                        self.activeAutoLearnSession?.lastActivityAt = Date()
                    }
                    self.activeAutoLearnSession?.latestEditedSnapshot = boxVal
                }

                snapshots.append(boxVal)
                if snapshots.count > 4 {
                    snapshots.removeFirst(snapshots.count - 4)
                }

                if let stableBox = PersonalLexiconStore.stableEditedSnapshot(injectedText: refText, samples: snapshots) {
                    if self.applyAutoLearnCandidates(editedBoxValue: stableBox, advanceBaseline: true) {
                        snapshots.removeAll()
                    }
                }
            }

            // Final graceful flush on window expiry
            if let cached = self.activeAutoLearnSession?.latestEditedSnapshot {
                _ = self.applyAutoLearnCandidates(editedBoxValue: cached, advanceBaseline: false)
            }
            if self.activeAutoLearnSession?.generationCount == generationCount {
                self.endAutoLearnSession()
            }
        }

        session.task = task
        activeAutoLearnSession = session
    }

    /// Triggered by global/local keyDown ONLY while an AutoLearn observation session is active.
    /// Extends idle window and schedules a quick 220ms background AX capture so `latestEditedSnapshot`
    /// is always fresh even if the user hits Enter or clicks Send immediately after fixing a word.
    func handleAutoLearnUserKeyActivity() {
        guard !isSessionActive, llmConfig.enableAutoLearn else { return }
        guard let session = activeAutoLearnSession else { return }

        let generationCount = session.generationCount
        let expectedBundleID = session.expectedBundleID
        let wasInsideSandbox = session.wasInsideSandbox
        activeAutoLearnSession?.lastActivityAt = Date()
        activeAutoLearnSession?.activityProbeTask?.cancel()

        activeAutoLearnSession?.activityProbeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, let self,
                  !self.isSessionActive,
                  self.activeAutoLearnSession?.generationCount == generationCount else {
                return
            }
            guard let boxVal = await self.readCurrentInputAsyncForAutoLearn(
                expectedBundleID: expectedBundleID,
                wasInsideSandbox: wasInsideSandbox
            ) else {
                return
            }
            let trimmedBox = boxVal.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBox.isEmpty, let current = self.activeAutoLearnSession else { return }
            let refText = (current.baselineBoxText ?? current.activeReferenceText).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedBox != refText {
                self.activeAutoLearnSession?.latestEditedSnapshot = boxVal
                self.activeAutoLearnSession?.lastActivityAt = Date()
            }
        }
    }

    /// Triggered on leftMouseDown ONLY while an AutoLearn observation session is active:
    /// captures pre-click input text (in case user is clicking a Send button or switching focus),
    /// then checks 280ms later whether the input cleared so edits aren't lost on mouse-click submit!
    func handleAutoLearnUserMouseDown() {
        guard !isSessionActive, llmConfig.enableAutoLearn else { return }
        guard let session = activeAutoLearnSession else { return }

        let generationCount = session.generationCount
        let expectedBundleID = session.expectedBundleID
        let wasInsideSandbox = session.wasInsideSandbox

        if let preClickBox = readCurrentInputForAutoLearn(
            expectedBundleID: expectedBundleID,
            wasInsideSandbox: wasInsideSandbox
        ) {
            let trimmed = preClickBox.trimmingCharacters(in: .whitespacesAndNewlines)
            let refText = (session.baselineBoxText ?? session.activeReferenceText).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != refText {
                activeAutoLearnSession?.latestEditedSnapshot = preClickBox
                activeAutoLearnSession?.lastActivityAt = Date()
            }
        }

        activeAutoLearnSession?.postClickTask?.cancel()
        activeAutoLearnSession?.postClickTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled, let self,
                  !self.isSessionActive,
                  let current = self.activeAutoLearnSession,
                  current.generationCount == generationCount else {
                return
            }
            let postBox = await self.readCurrentInputAsyncForAutoLearn(
                expectedBundleID: expectedBundleID,
                wasInsideSandbox: wasInsideSandbox
            )
            let postTrimmed = postBox?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if postTrimmed.isEmpty, let cached = current.latestEditedSnapshot {
                if self.applyAutoLearnCandidates(editedBoxValue: cached, advanceBaseline: true) {
                    self.endAutoLearnSession()
                }
            }
        }
    }

    /// Invoked right when the user presses Enter / Cmd+Enter to send a message:
    /// captures any manual correction made right before sending (even within 200ms),
    /// falling back to the last observed snapshot if the host app already cleared the box on keyDown.
    func handleAutoLearnBeforeSubmitEnter() {
        guard !isSessionActive, !isFinalizingSession, llmConfig.enableAutoLearn else { return }
        guard let session = activeAutoLearnSession else { return }

        if Date().timeIntervalSince(session.startedAt) > 50.0 {
            endAutoLearnSession()
            return
        }

        let liveBox = readCurrentInputForAutoLearn(
            expectedBundleID: session.expectedBundleID,
            wasInsideSandbox: session.wasInsideSandbox
        )

        if evaluateAutoLearnOnSubmit(
            injectedText: session.activeReferenceText,
            baselineBoxValue: session.baselineBoxText,
            liveBoxValue: liveBox,
            lastObservedSnapshot: session.latestEditedSnapshot,
            excludingPairs: session.learnedPairKeys
        ) {
            endAutoLearnSession()
        } else if (liveBox?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            endAutoLearnSession()
        }
    }

    /// Immediately flushes any cached correction when the user switches away from the target app
    /// (for instance, switching straight into TypeZero to check the Dictionary view!).
    func handleAutoLearnAppDidSwitch(toBundleID activatedBundle: String) {
        guard llmConfig.enableAutoLearn, let session = activeAutoLearnSession else { return }
        guard !session.wasInsideSandbox else { return }
        guard !activatedBundle.isEmpty, activatedBundle != session.expectedBundleID else { return }

        if let cached = session.latestEditedSnapshot {
            _ = applyAutoLearnCandidates(editedBoxValue: cached, advanceBaseline: false)
        }
        endAutoLearnSession()
    }

    /// Flushes any pending manual correction right before a session boundary (e.g. starting the next dictation,
    /// or opening the Dictionary tab so newly corrected words are immediately visible and active in hotwords!).
    func flushAutoLearnBeforeSessionBoundary(closeSession: Bool) {
        guard llmConfig.enableAutoLearn, let session = activeAutoLearnSession else { return }
        let liveBox = readCurrentInputForAutoLearn(
            expectedBundleID: session.expectedBundleID,
            wasInsideSandbox: session.wasInsideSandbox
        )
        _ = evaluateAutoLearnOnSubmit(
            injectedText: session.activeReferenceText,
            baselineBoxValue: session.baselineBoxText,
            liveBoxValue: liveBox,
            lastObservedSnapshot: session.latestEditedSnapshot,
            excludingPairs: session.learnedPairKeys
        )
        if closeSession {
            endAutoLearnSession()
        } else if let liveBox, !liveBox.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            activeAutoLearnSession?.baselineBoxText = liveBox
            activeAutoLearnSession?.activeReferenceText = liveBox
            activeAutoLearnSession?.latestEditedSnapshot = nil
        }
    }

    /// Pure testable submit-time auto-learn evaluator:
    /// prefers the live input box if still non-empty and changed; otherwise falls back to the cached pre-send snapshot.
    @discardableResult
    public func evaluateAutoLearnOnSubmit(
        injectedText: String,
        liveBoxValue: String?,
        lastObservedSnapshot: String?
    ) -> Bool {
        evaluateAutoLearnOnSubmit(
            injectedText: injectedText,
            baselineBoxValue: nil,
            liveBoxValue: liveBoxValue,
            lastObservedSnapshot: lastObservedSnapshot,
            excludingPairs: []
        )
    }

    @discardableResult
    public func evaluateAutoLearnOnSubmit(
        injectedText: String,
        baselineBoxValue: String?,
        liveBoxValue: String?,
        lastObservedSnapshot: String?,
        excludingPairs: Set<String>
    ) -> Bool {
        let orig = injectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard orig.count >= 2 else { return false }

        let baselineTrimmed = baselineBoxValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [liveBoxValue, lastObservedSnapshot]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && $0 != orig && $0 != baselineTrimmed }

        for candidate in candidates {
            let learned = lexiconStore.learnAllFromManualEdit(
                injectedText: injectedText,
                baselineBoxValue: baselineBoxValue,
                editedBoxValue: candidate,
                excludingPairs: excludingPairs
            )
            if !learned.isEmpty {
                updateAutoLearnStatusBanner(learned)
                return true
            }
        }
        return false
    }

    @discardableResult
    private func applyAutoLearnCandidates(editedBoxValue: String, advanceBaseline: Bool) -> Bool {
        guard let session = activeAutoLearnSession else { return false }
        let learned = lexiconStore.learnAllFromManualEdit(
            injectedText: session.activeReferenceText,
            baselineBoxValue: session.baselineBoxText,
            editedBoxValue: editedBoxValue,
            excludingPairs: session.learnedPairKeys
        )
        guard !learned.isEmpty else { return false }

        for fb in learned {
            let key = "\(fb.wrong.lowercased())\u{1F}\(fb.corrected.lowercased())"
            activeAutoLearnSession?.learnedPairKeys.insert(key)
        }
        if advanceBaseline {
            activeAutoLearnSession?.baselineBoxText = editedBoxValue
            activeAutoLearnSession?.activeReferenceText = editedBoxValue
            activeAutoLearnSession?.latestEditedSnapshot = nil
        }
        updateAutoLearnStatusBanner(learned)
        return true
    }

    private func updateAutoLearnStatusBanner(_ learned: [AutoLearnFeedback]) {
        guard let first = learned.first else { return }
        if learned.count == 1 {
            statusBanner = "✨ 词库已自动收录纠错：「\(first.wrong)」➔「\(first.corrected)」"
        } else {
            let summary = learned.map { "「\($0.wrong)」➔「\($0.corrected)」" }.joined(separator: "、")
            statusBanner = "✨ 词库已自动收录 \(learned.count) 处纠错：\(summary)"
        }
    }

    private func readCurrentInputForAutoLearn(expectedBundleID: String, wasInsideSandbox: Bool) -> String? {
        if wasInsideSandbox {
            return sandboxText
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              (frontApp.bundleIdentifier ?? "") == expectedBundleID,
              ContextInjector.isAllowedTarget(
                bundleID: frontApp.bundleIdentifier ?? "",
                appName: frontApp.localizedName ?? ""
              ) else {
            return nil
        }
        return Self.readFocusedInputTextForAutoLearn(pid: frontApp.processIdentifier)
    }

    private func readCurrentInputAsyncForAutoLearn(expectedBundleID: String, wasInsideSandbox: Bool) async -> String? {
        if wasInsideSandbox {
            return sandboxText
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              (frontApp.bundleIdentifier ?? "") == expectedBundleID,
              ContextInjector.isAllowedTarget(
                bundleID: frontApp.bundleIdentifier ?? "",
                appName: frontApp.localizedName ?? ""
              ) else {
            return nil
        }
        let pid = frontApp.processIdentifier
        return await withCheckedContinuation { continuation in
            AutoLearnAXState.axQueue.async {
                let text = Self.readFocusedInputTextForAutoLearn(pid: pid)
                continuation.resume(returning: text)
            }
        }
    }

    /// Enhanced AX text reader for AutoLearn that handles native Cocoa inputs AND Chromium/Electron
    /// `contenteditable` / Lexical / ProseMirror rich text boxes (Antigravity, Feishu, Cursor, Chrome)
    /// where `kAXValueAttribute` on the focused leaf is often empty or only covers a single text run.
    nonisolated static func readFocusedInputTextForAutoLearn(pid: pid_t) -> String? {
        guard AXIsProcessTrusted() else {
            return nil
        }

        let appElem = AXUIElementCreateApplication(pid)
        enableManualAccessibilityOnce(appElem: appElem, pid: pid)
        AXUIElementSetMessagingTimeout(appElem, 0.09)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = asAXElement(focusedRef) else {
            return nil
        }

        let focusedRole = axRole(of: focused)
        let directText = extractTextFromAXElement(focused)

        // If focus is on an editable input field/area (not a tiny AXStaticText leaf), return directly when non-empty.
        if focusedRole != "AXStaticText", let text = directText, !text.isEmpty {
            return text
        }

        // If focus landed on an inner leaf node (e.g. a single AXStaticText span inside a contenteditable paragraph),
        // walk up 1-3 levels to the nearest editable container (AXParagraph / AXGroup / AXTextArea) and gather full text.
        var cursor: AXUIElement = focused
        var bestText: String? = directText
        for _ in 0..<3 {
            var parentRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(cursor, kAXParentAttribute as CFString, &parentRef) == .success,
                  let parent = asAXElement(parentRef) else {
                break
            }
            let role = axRole(of: parent)
            if role == "AXWindow" || role == "AXApplication" || role == "AXWebArea" || role == "AXScrollArea" {
                break
            }
            if let text = extractTextFromAXElement(parent), !text.isEmpty {
                if let currentBest = bestText {
                    if text.count > currentBest.count && text.count <= 4000 {
                        bestText = text
                    }
                } else {
                    bestText = text
                }
                if role == "AXTextArea" || role == "AXTextField" {
                    break
                }
            }
            cursor = parent
        }
        return bestText
    }

    nonisolated private static func enableManualAccessibilityOnce(appElem: AXUIElement, pid: pid_t) {
        AutoLearnAXState.manualAXLock.lock()
        let already = AutoLearnAXState.manualAXEnabledPIDs.contains(pid)
        if !already {
            if AutoLearnAXState.manualAXEnabledPIDs.count > 64 { AutoLearnAXState.manualAXEnabledPIDs.removeAll() }
            AutoLearnAXState.manualAXEnabledPIDs.insert(pid)
        }
        AutoLearnAXState.manualAXLock.unlock()
        if !already {
            _ = AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    nonisolated private static func asAXElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXUIElement.self)
    }

    nonisolated private static func axRole(of elem: AXUIElement) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &ref) == .success,
              let role = ref as? String else {
            return ""
        }
        return role
    }

    nonisolated private static func extractTextFromAXElement(_ elem: AXUIElement) -> String? {
        // 1. Direct AXValue
        var valRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXValueAttribute as CFString, &valRef) == .success,
           let str = valRef as? String,
           !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return str
        }

        // 2. Parameterized AXStringForRange (reliable on Chromium/Electron AXTextArea & rich editors)
        var countRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXNumberOfCharactersAttribute as CFString, &countRef) == .success,
           let charCount = (countRef as? NSNumber)?.intValue,
           charCount > 0, charCount <= 4000 {
            var cfRange = CFRange(location: 0, length: charCount)
            if let rangeVal = AXValueCreate(.cfRange, &cfRange) {
                var strRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    elem,
                    kAXStringForRangeParameterizedAttribute as CFString,
                    rangeVal,
                    &strRef
                ) == .success,
                   let str = strRef as? String,
                   !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return str
                }
            }
        }

        // 3. Shallow subtree walk for contenteditable boxes whose text lives in child AXStaticText nodes
        var lines: [String] = []
        var visited = 0
        collectStaticTextLines(from: elem, depth: 0, maxDepth: 4, visited: &visited, maxNodes: 96, into: &lines)
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    nonisolated private static func collectStaticTextLines(
        from elem: AXUIElement,
        depth: Int,
        maxDepth: Int,
        visited: inout Int,
        maxNodes: Int,
        into lines: inout [String]
    ) {
        guard depth <= maxDepth, visited < maxNodes else { return }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let rawChildren = childrenRef as? [AnyObject],
              !rawChildren.isEmpty else {
            return
        }

        var inlineParts: [String] = []
        for childObj in rawChildren {
            guard visited < maxNodes else { break }
            visited += 1
            guard let child = asAXElement(childObj) else { continue }
            let role = axRole(of: child)
            if role == "AXStaticText" {
                var vRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(child, kAXValueAttribute as CFString, &vRef) == .success,
                   let s = vRef as? String, !s.isEmpty {
                    inlineParts.append(s)
                }
            } else if role == "AXGroup" || role == "AXParagraph" || role == "AXTextArea" || role == "AXGenericElement" {
                if !inlineParts.isEmpty {
                    lines.append(inlineParts.joined())
                    inlineParts.removeAll()
                }
                collectStaticTextLines(
                    from: child,
                    depth: depth + 1,
                    maxDepth: maxDepth,
                    visited: &visited,
                    maxNodes: maxNodes,
                    into: &lines
                )
            }
        }
        if !inlineParts.isEmpty {
            lines.append(inlineParts.joined())
        }
    }
}
