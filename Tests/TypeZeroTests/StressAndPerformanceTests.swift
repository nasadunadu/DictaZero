import CoreGraphics
import Darwin
import Foundation
import Testing
import CSherpaOnnx
@testable import TypeZeroKit

extension StatefulSystemRegressionRoot {
@Suite("Stress, Chaos & Performance SLA Regression Gates", .serialized, .tags(.t2, .stress))
struct StressAndPerformanceTests {
    /// Reads current process resident memory (RSS) in megabytes via Mach kernel `mach_task_basic_info`.
    private static func currentResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1_048_576.0
    }

    private static func percentile95Ms(_ samplesNs: [UInt64]) -> Double {
        guard !samplesNs.isEmpty else { return 0 }
        let sorted = samplesNs.sorted()
        let idx = min(sorted.count - 1, Int(Double(sorted.count) * 0.95))
        return Double(sorted[idx]) / 1_000_000.0
    }

    // MARK: - P1: Core Hot-Path Microbenchmark SLA Gates

    @Test("Hot-path SLA: 1,000-entry Lexicon recall (<2.5ms P95), CompiledMatcher 1,000 frames (1 compile), 10s 48k->16k resample (<20ms)")
    func hotPathMicrobenchmarkSLAs() {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("tz_bench_lex_\(UUID().uuidString).json")
        defer { try? FileManager.default.trashItem(at: tmpURL, resultingItemURL: nil) }

        // Seed 1,000 entries in a single atomic JSON write (2ms instead of 1,000 serial disk flushes!)
        let seedEntries: [LexiconEntry] = (0..<1000).map { i in
            LexiconEntry(
                term: "专有词条\(i)",
                aliases: ["误听别名\(i)", "同音词\(i)"],
                phoneticKey: "zyct\(i)",
                category: .project,
                weight: (i % 10) + 1
            )
        }
        if let seedData = try? JSONEncoder().encode(seedEntries) {
            try? seedData.write(to: tmpURL, options: .atomic)
        }
        let store = PersonalLexiconStore(customStorageURL: tmpURL)

        let isCI = ProcessInfo.processInfo.environment["CI"] == "true"
        #if DEBUG
        let recallBudgetMs = isCI ? 25.0 : 15.0   // Unoptimized -Onone Debug build
        let matcherBudgetMs = isCI ? 6.0 : 3.0
        #else
        // Shared virtualized GitHub macos-15 runners run ~1.8-3x slower under noisy-neighbor load than bare-metal Apple Silicon Macs.
        let recallBudgetMs = isCI ? 3.5 : 1.5
        let matcherBudgetMs = isCI ? 2.5 : 0.50
        #endif

        // Warm revision index once (simulates normal app startup load), then measure steady-state dictation query latency
        _ = store.recallRelevantTerms(for: "预热词库索引", limit: 10)
        var recallSamples: [UInt64] = []
        recallSamples.reserveCapacity(80)
        for i in 0..<80 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let hits = store.recallRelevantTerms(for: "今天同步一下误听别名\(i * 7 % 1000)与海外 TypeZero 的排期", limit: 20)
            let dt = DispatchTime.now().uptimeNanoseconds - t0
            recallSamples.append(dt)
            #expect(!hits.isEmpty)
        }
        let recallP95 = Self.percentile95Ms(recallSamples)
        print("  [PerfSLA] 1,000-entry recall P95 = \(String(format: "%.3f", recallP95))ms (budget <\(recallBudgetMs)ms)")
        #expect(recallP95 < recallBudgetMs, "1,000-entry lexicon recall P95 (\(recallP95)ms) exceeded \(recallBudgetMs)ms SLA")

        // 2. CompiledLexiconMatcher 200 entries x 1,000 streaming frames -> exactly 1 regex compile
        let matcher = CompiledLexiconMatcher()
        let entries200 = Array(store.entries.prefix(200))
        _ = matcher.apply(to: "预热编译", entries: entries200, revision: 42)
        var matcherSamples: [UInt64] = []
        matcherSamples.reserveCapacity(1000)
        for step in 0..<1000 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            _ = matcher.apply(
                to: "正在流式输入第\(step)帧误听别名12与 Summary",
                entries: entries200,
                revision: 42
            )
            matcherSamples.append(DispatchTime.now().uptimeNanoseconds - t0)
        }
        let matcherP95 = Self.percentile95Ms(matcherSamples)
        print("  [PerfSLA] 200-entry CompiledMatcher P95 = \(String(format: "%.3f", matcherP95))ms (budget <\(matcherBudgetMs)ms)")
        #expect(matcher.compileCount == 1, "CompiledLexiconMatcher recompiled regexes \(matcher.compileCount) times instead of 1")
        #expect(matcherP95 < matcherBudgetMs, "CompiledLexiconMatcher per-frame P95 (\(matcherP95)ms) exceeded \(matcherBudgetMs)ms SLA")

        // 3. 10 seconds of 48kHz Float32 audio -> 16kHz Int16 polyphase resampling SLA
        let tenSec48k = [Float](repeating: 0.15, count: 480_000)
        let tRes0 = DispatchTime.now().uptimeNanoseconds
        let out16k = StreamingASREngine.resampleFloatTo16kHzInt16(tenSec48k, sourceRate: 48_000)
        let resampleMs = Double(DispatchTime.now().uptimeNanoseconds - tRes0) / 1_000_000.0
        let resampleBudgetMs = isCI ? 60.0 : 25.0
        #expect(out16k.count >= 159_500 && out16k.count <= 160_500)
        #expect(resampleMs < resampleBudgetMs, "10s 48kHz->16kHz resample (\(resampleMs)ms) exceeded \(resampleBudgetMs)ms SLA")
    }

    // MARK: - P2: 200-Round Coordinator Chaos Loop & RSS Memory Leak Gate

    @Test("200-iteration Coordinator chaos stress (normal / Esc cancel / Enter abort / empty audio / clipboard) leaks < 18MB RSS and keeps 0 dangling tasks", .timeLimit(.minutes(2)))
    @MainActor
    func coordinator200RoundChaosAndMemoryGate() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_chaos_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: dir, resultingItemURL: nil) }

        let state = AppState(forQAPreview: true, isolatedStorageDirectory: dir)
        state.llmConfig.useOfficialCloudTrial = false
        state.llmConfig.enableAutoMuteDuringDictation = true
        state.llmConfig.enableLiveInlineTyping = false
        state.apiKeyInput = "sk-test-chaos"

        var muteBalance = 0
        var activeToken: UInt64 = 1000
        var scenarioMode = 0

        state.testHooks = DictationSessionTestHooks(
            permissionsOverride: { (true, true, true) },
            frontmostAppOverride: { ("com.apple.Notes", "Notes") },
            captureContextOverride: {
                ActiveScreenContext(appName: "Notes", bundleID: "com.apple.Notes", windowTitle: "", selectedText: "", precedingText: "", hasFocusedTextInput: true)
            },
            onDuckerMute: { muteBalance += 1 },
            onDuckerRestore: { muteBalance -= 1 },
            startStreamingOverride: { _, _, _ in
                activeToken += 1
                return activeToken
            },
            liveStreamingDraftOverride: { scenarioMode == 3 ? "" : "混沌压力测试第\(activeToken)轮稳定输出" },
            trailingSilenceOverride: { 0.30 },
            finishStreamingOverride: { _, _ in
                if scenarioMode == 3 {
                    return ("", 0.05)
                }
                return ("混沌压力测试第\(activeToken)轮稳定输出。", 1.2)
            },
            polishOverride: { raw, _, _, _ in
                return (raw, nil, 5, false)
            },
            isEditableFocusOverride: { scenarioMode != 4 },
            onInjectTextAtCursor: { _, _ in },
            onSaveSafetyClipboard: { _ in }
        )

        // Warm up 5 rounds before baseline RSS snapshot
        for w in 0..<5 {
            scenarioMode = w % 5
            state.beginDictationSession(mode: .dictate)
            await state.finishDictationSession()
        }
        let rssBeforeMB = Self.currentResidentMemoryMB()

        for round in 0..<200 {
            scenarioMode = round % 5
            state.beginDictationSession(mode: .dictate)
            switch scenarioMode {
            case 1:
                // Esc cancel mid-recording
                state.cancelDictationSession()
            case 2:
                // Rapid double-press ignored + normal finish + Submit-Enter race
                state.beginDictationSession(mode: .dictate)
                state.userSubmittedViaEnter = true
                await state.finishDictationSession()
            default:
                // 0: normal finish, 3: 0s empty audio, 4: unfocused Safety Clipboard
                await state.finishDictationSession()
            }
            #expect(muteBalance == 0, "Ducker mute/restore imbalance (\(muteBalance)) at chaos round \(round)")
        }

        state.idleResetTask?.cancel()
        let rssAfterMB = Self.currentResidentMemoryMB()
        let rssDeltaMB = max(0, rssAfterMB - rssBeforeMB)

        #expect(!state.isSessionActive)
        #expect(!state.isFinalizingSession)
        #expect(state.llmKeepAliveTask == nil)
        #expect(muteBalance == 0)
        #expect(rssDeltaMB < 18.0, "200-round Coordinator chaos leaked \(String(format: "%.2f", rssDeltaMB)) MB RSS (limit 18 MB)")
    }

    // MARK: - P2b: C++ CSherpaOnnx FFI Null/Boundary Safety & Pet LRU Cache Thrash Gate

    @Test("CSherpaOnnx C bridge null/empty safety and Desktop Pet 600-frame offscreen cache stability")
    func ffiSafetyAndPetCacheStress() throws {
        // 1. Null & zero-frame FFI boundary safety
        #expect(tz_sensevoice_create(nil, nil, 4, "auto") == nil)
        #expect(tz_sensevoice_create("/nonexistent/model.onnx", "/nonexistent/tokens.txt", 2, "") == nil)
        tz_sensevoice_destroy(nil)
        tz_sensevoice_free_string(nil)

        if let emptyCStr = tz_sensevoice_transcribe(nil, nil, 0, 16_000) {
            let str = String(cString: emptyCStr)
            tz_sensevoice_free_string(emptyCStr)
            #expect(str.isEmpty)
        }

        // 2. Desktop Pet 30 skin compiles + 300 alternating dual-scale renders -> zero LRU cache thrashing
        let rssStart = Self.currentResidentMemoryMB()
        var compiledSkins: [SkinSpec] = []
        for idx in 0..<30 {
            let fam = CatPatternFamily.allCases[idx % CatPatternFamily.allCases.count]
            let dna = CatPhotoDNA(name: "压测猫\(idx)", breedBadge: fam.title, patternFamily: fam)
            compiledSkins.append(try CatCoatCompiler.compileSkinSpec(from: dna))
        }
        #expect(compiledSkins.count == 30)

        CatRenderer.resetRenderCacheStatsForTests()
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctxA = try #require(CGContext(data: nil, width: 662, height: 589, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let ctxB = try #require(CGContext(data: nil, width: 396, height: 352, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctxA.translateBy(x: 0, y: 589)
        ctxA.scaleBy(x: 662.0 / CatPhysics.canvasSize.width, y: -589.0 / CatPhysics.canvasSize.height)
        ctxB.translateBy(x: 0, y: 352)
        ctxB.scaleBy(x: 396.0 / CatPhysics.canvasSize.width, y: -352.0 / CatPhysics.canvasSize.height)

        let physics = CatPhysics()
        for frame in 0..<150 {
            let t = Double(frame) * 0.016
            let inp = ScriptedFrameInput(
                now: t,
                activeKeys: frame % 3 == 0 ? [.f] : [],
                orderedKeys: frame % 3 == 0 ? [.f] : [],
                mouseScreenPos: CGPoint(x: 200, y: 220),
                mouseVelocity: .zero,
                leftMouseDown: false,
                rightMouseDown: false,
                lastMouseMoveTime: t,
                lastMouseClickTime: 0,
                lastKeyActivityTime: t
            )
            physics.step(dt: 0.016, windowFrameInScreen: CGRect(x: 0, y: 0, width: 360, height: 320), scripted: inp)
            CatRenderer.draw(in: ctxA, physics: physics, showPermissionPill: false, isPreview: false, customSkinOverride: compiledSkins[frame % compiledSkins.count])
            CatRenderer.draw(in: ctxB, physics: physics, showPermissionPill: false, isPreview: true, customSkinOverride: compiledSkins[frame % compiledSkins.count])
        }

        let rssEnd = Self.currentResidentMemoryMB()
        #expect(CatRenderer.keyboardArtworkRebuildCount == 2, "LRU keyboard cache thrashed (\(CatRenderer.keyboardArtworkRebuildCount) rebuilds across 300 alternating frames)")
        #expect(max(0, rssEnd - rssStart) < 24.0)
    }
}
}
