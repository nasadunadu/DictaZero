import Foundation
import AppKit
import ApplicationServices

/// Tracks a post-dictation manual-edit observation window so edits made right before hitting Enter
/// (including inside Electron/Chromium rich inputs like Antigravity, Feishu, Cursor, and Chrome)
/// are reliably captured and learned into `PersonalLexiconStore`.
struct AutoLearnObservationSession {
    let injectedText: String
    let expectedBundleID: String
    let wasInsideSandbox: Bool
    let generationCount: Int
    let startedAt: Date
    var latestEditedSnapshot: String?
    var task: Task<Void, Never>?
}

extension AppState {
    private static let autoLearnManualAXLock = NSLock()
    private static var autoLearnManualAXEnabledPIDs: Set<pid_t> = []

    /// Starts an aggressive yet IME-safe observation loop after dictation finishes:
    /// - Early two-sample stability checks (`0.8s, 0.8s, 0.9s, 1.0s, ...` up to ~15.5s) catch quick fixes in ~1.6s.
    /// - Continuously caches the latest clean edited snapshot so pressing Enter to send immediately flushes learning.
    func scheduleAutoLearnObservation(injectedText: String, expectedBundleID: String, wasInsideSandbox: Bool) {
        activeAutoLearnSession?.task?.cancel()
        activeAutoLearnSession = nil

        let trimmedOrig = injectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedOrig.count >= 3 else { return }

        let generationCount = history.count
        var session = AutoLearnObservationSession(
            injectedText: injectedText,
            expectedBundleID: expectedBundleID,
            wasInsideSandbox: wasInsideSandbox,
            generationCount: generationCount,
            startedAt: Date(),
            latestEditedSnapshot: nil,
            task: nil
        )

        let task = Task { @MainActor [weak self] in
            var snapshots: [String] = []
            // Fast front-loaded cadence (~0.8s..15.5s): learns in ~1.6s once two consecutive reads stabilize,
            // and caches `latestEditedSnapshot` before the user hits Enter to send.
            let delays: [Double] = [0.8, 0.8, 0.9, 1.0, 1.2, 1.5, 1.8, 2.0, 2.5, 3.0]
            for waitSec in delays {
                try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                guard !Task.isCancelled else { return }
                guard let self,
                      !self.isSessionActive,
                      self.history.count == generationCount,
                      self.activeAutoLearnSession?.generationCount == generationCount else {
                    return
                }

                guard let boxVal = self.readCurrentInputForAutoLearn(
                    expectedBundleID: expectedBundleID,
                    wasInsideSandbox: wasInsideSandbox
                ) else {
                    snapshots.removeAll()
                    continue
                }

                let trimmedBox = boxVal.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedBox.isEmpty else {
                    snapshots.removeAll()
                    continue
                }

                if trimmedBox != trimmedOrig {
                    self.activeAutoLearnSession?.latestEditedSnapshot = boxVal
                }
                snapshots.append(boxVal)

                if let stableBox = PersonalLexiconStore.stableEditedSnapshot(injectedText: injectedText, samples: snapshots) {
                    if self.applyAutoLearnCandidate(injectedText: injectedText, editedBoxValue: stableBox) {
                        self.activeAutoLearnSession?.task = nil
                        self.activeAutoLearnSession = nil
                        return
                    }
                }
            }

            if let self, self.activeAutoLearnSession?.generationCount == generationCount {
                self.activeAutoLearnSession = nil
            }
        }

        session.task = task
        activeAutoLearnSession = session
    }

    /// Invoked right when the user presses Enter to send a message:
    /// captures any manual correction made right before sending (even if the user sends within 2 seconds),
    /// falling back to the last observed snapshot if the host app already cleared the box on keyDown.
    func handleAutoLearnBeforeSubmitEnter() {
        guard !isSessionActive, !isFinalizingSession, llmConfig.enableAutoLearn else { return }
        guard let session = activeAutoLearnSession else { return }

        // Expire stale observation windows (>20s)
        if Date().timeIntervalSince(session.startedAt) > 20.0 {
            session.task?.cancel()
            activeAutoLearnSession = nil
            return
        }

        let liveBox = readCurrentInputForAutoLearn(
            expectedBundleID: session.expectedBundleID,
            wasInsideSandbox: session.wasInsideSandbox
        )

        if evaluateAutoLearnOnSubmit(
            injectedText: session.injectedText,
            liveBoxValue: liveBox,
            lastObservedSnapshot: session.latestEditedSnapshot
        ) {
            session.task?.cancel()
            activeAutoLearnSession = nil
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
        let orig = injectedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard orig.count >= 3 else { return false }

        let candidates = [liveBoxValue, lastObservedSnapshot]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 3 && $0 != orig }

        for candidate in candidates {
            if applyAutoLearnCandidate(injectedText: injectedText, editedBoxValue: candidate) {
                return true
            }
        }
        return false
    }

    @discardableResult
    private func applyAutoLearnCandidate(injectedText: String, editedBoxValue: String) -> Bool {
        guard let learned = lexiconStore.learnFromManualEditIfApplicable(
            injectedText: injectedText,
            editedBoxValue: editedBoxValue
        ) else {
            return false
        }
        statusBanner = "✨ 自学习词典已自动记住纠偏：「\(learned.wrong)」➔「\(learned.corrected)」"
        return true
    }

    private func readCurrentInputForAutoLearn(expectedBundleID: String, wasInsideSandbox: Bool) -> String? {
        if wasInsideSandbox {
            return sandboxText
        }
        let currentFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        guard currentFront == expectedBundleID else { return nil }
        return Self.readFocusedInputTextForAutoLearn()
    }

    /// Enhanced AX text reader for AutoLearn that handles native Cocoa inputs AND Chromium/Electron
    /// `contenteditable` / Lexical / ProseMirror rich text boxes (Antigravity, Feishu, Cursor, Chrome)
    /// where `kAXValueAttribute` on the focused container is often empty or omitted.
    static func readFocusedInputTextForAutoLearn() -> String? {
        guard AXIsProcessTrusted(),
              let frontApp = NSWorkspace.shared.frontmostApplication,
              ContextInjector.isAllowedTarget(
                bundleID: frontApp.bundleIdentifier ?? "",
                appName: frontApp.localizedName ?? ""
              ) else {
            return nil
        }

        // Fast path: standard ContextInjector reader
        if let direct = ContextInjector.readCurrentFocusedValue(),
           !direct.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return direct
        }

        let pid = frontApp.processIdentifier
        let appElem = AXUIElementCreateApplication(pid)
        enableManualAccessibilityOnce(appElem: appElem, pid: pid)
        AXUIElementSetMessagingTimeout(appElem, 0.12)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focused = asAXElement(focusedRef) else {
            return nil
        }

        if let text = extractTextFromAXElement(focused), !text.isEmpty {
            return text
        }

        // If focus landed on an inner leaf node (e.g. a single AXStaticText inside a contenteditable paragraph),
        // walk up 1-2 levels to the nearest editable container (AXTextArea / AXGroup) and gather its text.
        var cursor: AXUIElement = focused
        for _ in 0..<2 {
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
                return text
            }
            cursor = parent
        }
        return nil
    }

    private static func enableManualAccessibilityOnce(appElem: AXUIElement, pid: pid_t) {
        autoLearnManualAXLock.lock()
        let already = autoLearnManualAXEnabledPIDs.contains(pid)
        if !already {
            if autoLearnManualAXEnabledPIDs.count > 64 { autoLearnManualAXEnabledPIDs.removeAll() }
            autoLearnManualAXEnabledPIDs.insert(pid)
        }
        autoLearnManualAXLock.unlock()
        if !already {
            _ = AXUIElementSetAttributeValue(appElem, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    private static func asAXElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXUIElement.self)
    }

    private static func axRole(of elem: AXUIElement) -> String {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(elem, kAXRoleAttribute as CFString, &ref) == .success,
              let role = ref as? String else {
            return ""
        }
        return role
    }

    private static func extractTextFromAXElement(_ elem: AXUIElement) -> String? {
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
        collectStaticTextLines(from: elem, depth: 0, maxDepth: 3, visited: &visited, maxNodes: 48, into: &lines)
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private static func collectStaticTextLines(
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
