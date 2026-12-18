import AppKit
import Foundation
import Testing
@testable import TypeZeroKit

/// Reusable hermetic test harness for `AppState+DictationCoordinator` (0ms sleep, isolated temp storage, thread-safe counters).
@MainActor
final class CoordinatorHarness: @unchecked Sendable {
    let state: AppState
    let dir: URL
    var micAllowed = true
    var speechAllowed = true
    var accessibilityAllowed = true
    var frontBundle = "com.apple.Notes"
    var frontName = "Notes"
    var editableFocus = true
    nonisolated(unsafe) var contextSnapshot = ActiveScreenContext(
        appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "TestWin",
        selectedText: "", precedingText: "", hasFocusedTextInput: true
    )
    var draftText = ""
    var finalASR = ("", 1.2)
    var polishHandler: ((String, DictationMode) async -> (String, String?, Int, Bool))?
    private(set) var muteCalls = 0
    private(set) var restoreCalls = 0
    private(set) var polishCalls = 0
    private(set) var injected: [String] = []
    private(set) var safetyClips: [String] = []
    private var nextToken: UInt64 = 500

    init(_ tag: String) {
        self.dir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_coord_\(tag)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.state = AppState(forQAPreview: true, isolatedStorageDirectory: dir)
        state.llmConfig.useOfficialCloudTrial = false
        state.llmConfig.enableAutoMuteDuringDictation = true
        state.llmConfig.enableLiveInlineTyping = false
        state.apiKeyInput = "sk-test-local-mock"

        state.testHooks = DictationSessionTestHooks(
            permissionsOverride: { [weak self] in
                guard let self else { return (false, false, false) }
                return (self.micAllowed, self.speechAllowed, self.accessibilityAllowed)
            },
            frontmostAppOverride: { [weak self] in
                guard let self else { return ("", "") }
                return (self.frontBundle, self.frontName)
            },
            captureContextOverride: { [weak self] in
                guard let self else {
                    return ActiveScreenContext(appName: "", bundleID: "", windowTitle: "", selectedText: "", precedingText: "", hasFocusedTextInput: false)
                }
                return self.contextSnapshot
            },
            onDuckerMute: { [weak self] in self?.muteCalls += 1 },
            onDuckerRestore: { [weak self] in self?.restoreCalls += 1 },
            startStreamingOverride: { [weak self] _, _, _ in
                guard let self else { return 0 }
                self.nextToken += 1
                return self.nextToken
            },
            liveStreamingDraftOverride: { [weak self] in self?.draftText ?? "" },
            trailingSilenceOverride: { 0.35 },
            finishStreamingOverride: { [weak self] _, _ in self?.finalASR ?? ("", 0) },
            polishOverride: { [weak self] raw, mode, _, _ in
                guard let self else { return (raw, nil, 0, false) }
                self.polishCalls += 1
                if let h = self.polishHandler { return await h(raw, mode) }
                return (raw, nil, 80, false)
            },
            isEditableFocusOverride: { [weak self] in self?.editableFocus ?? false },
            onInjectTextAtCursor: { [weak self] txt, _ in self?.injected.append(txt) },
            onSaveSafetyClipboard: { [weak self] clip in self?.safetyClips.append(clip) }
        )
    }

    func cleanup() {
        state.idleResetTask?.cancel()
        state.testHooks = nil
        try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
    }
}

extension StatefulSystemRegressionRoot {
@Suite("DictationCoordinator Async State-Machine & Race Regression", .serialized, .tags(.t2, .flow, .error, .boundary))
struct CoordinatorStateMachineTests {
    @Test("Permission guards block external apps cleanly while allowing own-app sandbox without Accessibility")
    @MainActor
    func permissionGuardsAndOwnAppExemption() {
        let h = CoordinatorHarness("perms")
        defer { h.cleanup() }

        h.micAllowed = false; h.accessibilityAllowed = false; h.frontBundle = "com.tinyspeck.slackmacgap"
        h.state.beginDictationSession(mode: .dictate)
        #expect(!h.state.isSessionActive && h.muteCalls == 0)

        h.micAllowed = true
        h.state.beginDictationSession(mode: .dictate)
        #expect(!h.state.isSessionActive && h.muteCalls == 0)

        h.frontBundle = "io.github.typezero.macos"
        h.state.beginDictationSession(mode: .dictate)
        #expect(h.state.isSessionActive && h.muteCalls == 1)
        h.state.cancelDictationSession()
        #expect(!h.state.isSessionActive && h.restoreCalls == 1)
    }

    @Test("Full E2E dictate: Speculative Slot 1 hit, rapid duplicate press ignored, Ducker 1:1 balance & history saved")
    @MainActor
    func fullDictationSpeculativeHitE2E() async {
        let h = CoordinatorHarness("e2e")
        defer { h.cleanup() }

        h.state.lexiconStore.upsert(term: "TypeZero", aliases: ["太普零"], category: .project, weight: 10)
        h.draftText = "嗯今天我们把太普零的回归测试全面跑通"
        h.finalASR = ("嗯今天我们把太普零的回归测试全面跑通。", 2.4)
        h.polishHandler = { _, _ in ("今天我们把 TypeZero 的回归测试全面跑通。", nil, 120, false) }

        h.state.beginDictationSession(mode: .dictate)
        h.state.beginDictationSession(mode: .dictate) // Duplicate press must NOT double-mute
        #expect(h.muteCalls == 1)

        await h.state.finishDictationSession()
        #expect(!h.state.isSessionActive && !h.state.isFinalizingSession)
        #expect(h.muteCalls == 1 && h.restoreCalls == 1 && h.polishCalls == 1)
        #expect(h.injected == ["今天我们把 TypeZero 的回归测试全面跑通。"])
        #expect(h.state.history.first?.polishedText == "今天我们把 TypeZero 的回归测试全面跑通。")
    }

    @Test("Selection rewrite teaches lexicon; unfocused window routes to Safety Clipboard; translation records <source>")
    @MainActor
    func selectionTeachInSafetyVaultAndTranslation() async {
        let h = CoordinatorHarness("modes")
        defer { h.cleanup() }

        // 1. Selection rewrite -> learns "章维" -> "张伟"
        h.contextSnapshot = ActiveScreenContext(appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "", selectedText: "章维", precedingText: "", hasFocusedTextInput: true)
        h.draftText = "张伟"; h.finalASR = ("张伟", 1.0)
        h.state.beginDictationSession(mode: .dictate)
        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(h.state.activeMode == .rewriteSelection)
        await h.state.finishDictationSession()
        #expect(h.state.lexiconStore.recallRelevantTerms(for: "找章维确认", limit: 5).contains { $0.term == "张伟" })

        // 2. Unfocused window -> Safety Clipboard Vault
        h.contextSnapshot = .empty
        h.editableFocus = false
        h.state.beginDictationSession(mode: .dictate)
        try? await Task.sleep(nanoseconds: 10_000_000)
        await h.state.finishDictationSession()
        #expect(h.safetyClips == ["张伟"])

        // 3. Bilingual translation -> correctedSource persisted
        h.editableFocus = true; h.draftText = ""; h.finalASR = ("明天三点看看能不能唱", 1.6)
        h.polishHandler = { _, mode in
            #expect(mode == .translate)
            return ("Let's see if it works at 3 PM tomorrow.", "明天三点看看能不能成。", 190, false)
        }
        h.state.beginDictationSession(mode: .translate)
        await h.state.finishDictationSession()
        #expect(h.injected.last == "Let's see if it works at 3 PM tomorrow.")
        #expect(h.state.history.first?.correctedSource == "明天三点看看能不能成。")
    }

    @Test("Submit-Enter mid-finalization aborts post-polish ghost paste and keeps Ducker balanced")
    @MainActor
    func submitEnterMidPolishPreventsGhostPaste() async {
        let h = CoordinatorHarness("enter_race")
        defer { h.cleanup() }

        h.finalASR = ("润色途中直接敲回车发送", 1.2)
        h.polishHandler = { raw, _ in
            try? await Task.sleep(nanoseconds: 35_000_000)
            return ("\(raw)。", nil, 35, false)
        }
        h.state.beginDictationSession(mode: .dictate)
        let fin = Task { @MainActor in await h.state.finishDictationSession() }
        try? await Task.sleep(nanoseconds: 10_000_000)
        #expect(h.state.isFinalizingSession)
        h.state.handleUserPressedSubmitEnter()
        await fin.value

        #expect(h.injected.isEmpty)
        #expect(h.muteCalls == 1 && h.restoreCalls == 1)
    }
}
}
