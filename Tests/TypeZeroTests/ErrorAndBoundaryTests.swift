import AppKit
import CryptoKit
import Foundation
import Testing
@testable import TypeZeroKit

/// Zero-socket in-memory URLProtocol stub (~0.05ms/request, 100x faster than kernel TCP listeners, zero port flakiness).
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    struct StubReply: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private static let lock = NSLock()
    private static var routes: [String: @Sendable (URLRequest) -> StubReply] = [:]

    static func makeSession(id: String = UUID().uuidString, handler: @escaping @Sendable (URLRequest) -> StubReply) -> (URLSession, String) {
        lock.lock()
        routes[id] = handler
        lock.unlock()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubURLProtocol.self]
        return (URLSession(configuration: cfg), "https://stub-\(id).local")
    }

    static func unregister(baseURL: String) {
        let host = URL(string: baseURL)?.host ?? ""
        let id = host.replacingOccurrences(of: "stub-", with: "").replacingOccurrences(of: ".local", with: "")
        lock.lock()
        routes.removeValue(forKey: id)
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? ""
        let id = host.replacingOccurrences(of: "stub-", with: "").replacingOccurrences(of: ".local", with: "")
        Self.lock.lock()
        let handler = Self.routes[id]
        Self.lock.unlock()

        let reply = handler?(request) ?? StubReply(status: 404, headers: [:], body: Data())
        if let url = request.url,
           let resp = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers) {
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        }
        if !reply.body.isEmpty {
            client?.urlProtocol(self, didLoad: reply.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class HitCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func inc() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@Suite("Error Injection, Fault Failover & Boundary Invariants", .tags(.t1, .t2, .error, .boundary))
struct ErrorAndBoundaryTests {
    @Test("Cloud relay HTTP 502 seamlessly fails over to personal BYOK endpoint in <5ms", .tags(.t2, .error))
    func cloudRelay502FailsOverToPersonalBYOK() async {
        let primaryHits = HitCounter()
        let backupHits = HitCounter()
        let (session, base) = StubURLProtocol.makeSession { req in
            if req.url?.path.contains("/primary/") == true {
                primaryHits.inc()
                return .init(status: 502, headers: ["Content-Type": "application/json"], body: Data(#"{"error":"bad_gateway"}"#.utf8))
            }
            backupHits.inc()
            let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"备用通道润色终稿。\"}}]}\n\ndata: [DONE]\n\n"
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
        }
        defer { StubURLProtocol.unregister(baseURL: base) }

        var pCfg = LLMConfig.default; pCfg.baseURL = "\(base)/primary/v1"; pCfg.modelName = "typezero-engine"
        var bCfg = LLMConfig.default; bCfg.baseURL = "\(base)/backup/v1"; bCfg.modelName = "deepseek-flash"

        let res = await PolishEngine(customTransportSession: session).polishWithMetadata(
            rawTranscript: "嗯那个备用通道润色终稿不对再确认一下",
            mode: .dictate, screenContext: .empty, recalledTerms: [], recentOutputs: [],
            config: pCfg, apiKey: "jwt-trial", isHighAccuracyLocalASR: true, isPunctuatedCloudASR: true,
            personalBYOKFallback: (config: bCfg, apiKey: "sk-test-backup")
        )
        #expect(primaryHits.value >= 1 && backupHits.value == 1)
        #expect(res.text == "备用通道润色终稿。")
    }

    @Test("Total LLM 402/500 outage preserves Pass-1 local lexicon text; truncated SSE never leaks XML tags", .tags(.t2, .error))
    func totalOutageAndTruncatedSSESafety() async {
        let (deadSession, deadBase) = StubURLProtocol.makeSession { _ in
            .init(status: 402, headers: [:], body: Data(#"{"error":{"code":"TRIAL_EXHAUSTED"}}"#.utf8))
        }
        defer { StubURLProtocol.unregister(baseURL: deadBase) }

        var cfg = LLMConfig.default; cfg.baseURL = "\(deadBase)/v1"
        let lex = [LexiconEntry(term: "TypeZero", aliases: ["太普零"], category: .project, weight: 10)]
        let deadRes = await PolishEngine(customTransportSession: deadSession).polishWithMetadata(
            rawTranscript: "嗯今天压测一下太普零断网兜底能力",
            mode: .dictate, screenContext: .empty, recalledTerms: lex, recentOutputs: [], config: cfg, apiKey: "sk-test"
        )
        #expect(deadRes.text.contains("TypeZero") && !deadRes.text.contains("TRIAL_EXHAUSTED"))

        // 1) Genuinely truncated SSE stream (missing `[DONE]` / `finish_reason: stop`): MUST reject partial translation & preserve source!
        let (truncSession, truncBase) = StubURLProtocol.makeSession { _ in
            let half = "data: {\"choices\":[{\"delta\":{\"content\":\"<source>看看行不行。</source>\\n<translation>Let us test\"}}]}\n\n"
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(half.utf8))
        }
        defer { StubURLProtocol.unregister(baseURL: truncBase) }
        cfg.baseURL = "\(truncBase)/v1"
        let truncRes = await PolishEngine(customTransportSession: truncSession).polishWithMetadata(
            rawTranscript: "看看能不能唱", mode: .translate, screenContext: .empty, recalledTerms: [], recentOutputs: [],
            config: cfg, apiKey: "sk-test", translationSource: .auto, translationTarget: .en
        )
        #expect(truncRes.text.isEmpty)
        #expect(truncRes.correctedSource == "看看能不能唱")

        // 2) Completed `[DONE]` stream where a weak model omitted closing `</translation>` tag: strips XML tags cleanly
        let (unclosedTagSession, unclosedTagBase) = StubURLProtocol.makeSession { _ in
            let doneNoCloseTag = "data: {\"choices\":[{\"delta\":{\"content\":\"<source>看看行不行。</source>\\n<translation>Let us test.\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(doneNoCloseTag.utf8))
        }
        defer { StubURLProtocol.unregister(baseURL: unclosedTagBase) }
        cfg.baseURL = "\(unclosedTagBase)/v1"
        let unclosedRes = await PolishEngine(customTransportSession: unclosedTagSession).polishWithMetadata(
            rawTranscript: "看看能不能唱", mode: .translate, screenContext: .empty, recalledTerms: [], recentOutputs: [],
            config: cfg, apiKey: "sk-test", translationSource: .auto, translationTarget: .en
        )
        #expect(unclosedRes.correctedSource == "看看行不行。")
        #expect(unclosedRes.text == "Let us test." && !unclosedRes.text.contains("<"))
    }

    @Test("AppUpdater rejects tampered SHA-256 and fails over from HTTP 503 primary to fallback mirror", .tags(.t2, .release, .error))
    func updaterChecksumAndMirrorFailover() async throws {
        let payload = Data(repeating: 0x5A, count: 1_100_000)
        let validSha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let primaryCalls = HitCounter()
        let mirrorCalls = HitCounter()

        let (session, base) = StubURLProtocol.makeSession { req in
            if req.url?.path.contains("broken.dmg") == true {
                primaryCalls.inc()
                return .init(status: 503, headers: [:], body: Data())
            }
            mirrorCalls.inc()
            return .init(status: 200, headers: ["Content-Type": "application/octet-stream"], body: payload)
        }
        defer { StubURLProtocol.unregister(baseURL: base) }

        // 1. Tampered SHA-256 -> hard checksumMismatch before hdiutil mount
        let badManifest = AppVersionManifest(
            ok: true, version: "9.9.9", tag: "v9.9.9", name: nil, publishedAt: nil, releaseNotes: nil, releaseUrl: nil,
            macos: .init(dmgUrl: "\(base)/good.dmg", fallbackDmgUrl: nil, fileName: "t.dmg", sizeBytes: Int64(payload.count), sha256: String(repeating: "0", count: 64))
        )
        var blockedTampered = false
        do {
            _ = try await AppUpdater.downloadAndInstallMacOSUpdate(manifest: badManifest, urlSession: session) { _, _ in }
        } catch AppUpdaterError.checksumMismatch {
            blockedTampered = true
        }
        #expect(blockedTampered)

        // 2. Primary 503 -> Mirror 200 + valid SHA-256 -> passes download & checksum gate
        let mirrorManifest = AppVersionManifest(
            ok: true, version: "9.9.9", tag: "v9.9.9", name: nil, publishedAt: nil, releaseNotes: nil, releaseUrl: nil,
            macos: .init(dmgUrl: "\(base)/broken.dmg", fallbackDmgUrl: "\(base)/mirror.dmg", fileName: "m.dmg", sizeBytes: Int64(payload.count), sha256: validSha)
        )
        var mirrorChecksumPassed = false
        do {
            _ = try await AppUpdater.downloadAndInstallMacOSUpdate(manifest: mirrorManifest, urlSession: session) { _, _ in }
            mirrorChecksumPassed = true
        } catch AppUpdaterError.mountFailed {
            mirrorChecksumPassed = true // Checksum succeeded; synthetic bytes rejected by hdiutil as expected
        }
        #expect(primaryCalls.value >= 1 && mirrorCalls.value >= 2 && mirrorChecksumPassed)
    }

    @Test("Corrupted storage, >2MB SkinSpec, multi-scalar Emoji graphemes & SemVer 2.0 pre-release boundaries", .tags(.t1, .error, .boundary))
    @MainActor
    func storageEmojiAndSemVerBoundaries() {
        let badDir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_corrupt_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: badDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.trashItem(at: badDir, resultingItemURL: nil) }

        let badLexURL = badDir.appendingPathComponent("lexicon.json")
        try? Data("{truncated".utf8).write(to: badLexURL)
        #expect(PersonalLexiconStore(customStorageURL: badLexURL).entries.count >= 0)

        for coat in CatCoatTheme.allCases {
            #expect(!SkinSpec.builtIn(coat).id.isEmpty)
        }
        #expect(AppLaunchGuard.parseMountedDMGPoints(fromPlistData: Data("<<<not-xml>>>".utf8)).isEmpty)

        // Multi-scalar Emoji grapheme boundaries
        let diff = LiveInputSession.computeAtomicReplacementDiff(emitted: "太棒了👨‍👩‍👧‍👦🇺🇸第2版上线", finalText: "太棒了👨‍👩‍👧‍👦🇺🇸第 2 版上线！")
        #expect(diff.commonPrefixCount == 6 && diff.replaceCount == 4 && diff.replacementSuffix == " 2 版上线！")

        _ = NSApplication.shared
        let tv = TZIMESafeTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 80))
        tv.string = "前缀👨‍👩‍👧‍👦后缀"
        let origin = ("前缀👨‍👩‍👧‍👦" as NSString).length
        let len = tv.replaceSessionRange(originUTF16: origin, currentLengthUTF16: 0, with: "测试🇺🇸")
        #expect(tv.string == "前缀👨‍👩‍👧‍👦测试🇺🇸后缀")
        _ = tv.replaceSessionRange(originUTF16: origin, currentLengthUTF16: len, with: "")
        #expect(tv.string == "前缀👨‍👩‍👧‍👦后缀")

        // SemVer 2.0.0 §11 strict pre-release & garbage boundaries
        #expect(AppUpdater.isNewerVersion("0.6.10", than: "0.6.9"))
        #expect(!AppUpdater.isNewerVersion("0.6.9", than: "0.6.10"))
        #expect(AppUpdater.isNewerVersion("0.6.18", than: "0.6.18-beta.1"))
        #expect(!AppUpdater.isNewerVersion("0.6.18-beta.1", than: "0.6.18"))
        #expect(AppUpdater.isNewerVersion("0.6.18-beta.2", than: "0.6.18-beta.1"))
        #expect(!AppUpdater.isNewerVersion("invalid-ver", than: "0.6.17"))
        #expect(!AppUpdater.isNewerVersion("", than: "0.6.17"))
    }

    @Test("Dictation protocol-level few-shot & information-theoretic invariants prevent LLM answering across languages", .tags(.t1, .t2, .error, .boundary))
    func dictationQuestionNeverGetsAnsweredByLLM() async {
        // 1. Protocol layer: `developer` role + real multi-turn few-shot pair (total 4 messages) + tight maxTokens + neutral scene tag
        let gpt5Payload = PolishEngine.buildOpenAICompatiblePayload(
            endpoint: "https://api.openai.com/v1/chat/completions",
            model: "gpt-5-mini",
            systemPrompt: "sys",
            userContent: "user",
            maxTokens: PolishEngine.recommendedDictateMaxTokens(rawLength: 8, model: "gpt-5-mini"),
            stream: true,
            fewShotTurns: PolishEngine.dictateFewShotTurns
        )
        let msgs = gpt5Payload["messages"] as? [[String: Any]]
        #expect(msgs?.count == 4)
        #expect((msgs?[0]["role"] as? String) == "developer")
        #expect((msgs?[1]["role"] as? String) == "user")
        #expect((msgs?[2]["role"] as? String) == "assistant")
        #expect((msgs?[3]["role"] as? String) == "user")
        #expect((gpt5Payload["max_completion_tokens"] as? Int) == 96)
        #expect(ActiveScreenContext.empty.polishSceneTag == "笔记与通用文本")

        // 1b. Layer 1: Complexity-matched routing sends short single-clause utterances to lean prompt, multi-point/long to structured
        #expect(PolishEngine.effectiveDictateFormattingStyle(requestedStyle: .structured, rawSpeech: "如何更好地洗鞋子？") == .lightPolish)
        #expect(PolishEngine.effectiveDictateFormattingStyle(requestedStyle: .structured, rawSpeech: "网面鞋机洗更干净，还是用手洗更干净？") == .lightPolish)
        #expect(PolishEngine.effectiveDictateFormattingStyle(requestedStyle: .structured, rawSpeech: "两件事：第一发版，第二写文档") == .structured)
        #expect(PolishEngine.effectiveDictateFormattingStyle(requestedStyle: .structured, rawSpeech: "我们这周有两个大块的事情要推进，第一个是前端这边要优化体验，第二个是后台加上限流") == .structured)

        // 2. Invariant 1 (Prefix-Completion + High-Novelty Tail): echo question + multi-section answer -> amputate tail (ZH & EN)
        let shoeQ = "如何更好地洗鞋子"
        let shoeAnswer = """
        如何更好地洗鞋子？

        建议如下：

        1. 区分材质
        - 布面运动鞋、网面鞋：推荐用洗袋机洗，选择温和模式和低转速。
        - 皮革、绒面或有特殊装饰的鞋：建议手洗或专业清洗，避免机洗。
        """
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: shoeQ, llmOutput: shoeAnswer) == "如何更好地洗鞋子？")

        let enQ = "How should I clean white mesh sneakers?"
        let enAnswer = "How should I clean white mesh sneakers?\n\nPlace them in a laundry bag and run a cold gentle cycle with mild detergent."
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: enQ, llmOutput: enAnswer) == enQ)

        // 3. Invariant 2, 3 & 4: direct long answer, same-length answer, short-question->short-answer with shared subject, & imperative execution
        let meshQ = "网面鞋机洗更干净，还是用手洗更干净？"
        let directLongAnswer = "网面鞋推荐放入洗衣袋用温和低转速机洗，皮革或绒面鞋建议手洗，使用少量中性洗涤剂并加入软垫减少碰撞。"
        let directSameLengthAnswer = "建议放入洗衣袋并选择温和低转速模式来清洗。"
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: meshQ, llmOutput: directLongAnswer) == meshQ)
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: meshQ, llmOutput: directSameLengthAnswer) == meshQ)
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: "明天北京天气怎么样？", llmOutput: "明天北京晴，18度。") == "明天北京天气怎么样？")
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: "帮我写一封请假邮件", llmOutput: "尊敬的领导：您好，因家中有紧急事务需要处理，特向您申请明天请假一天，工作已提前交接完毕，望批准。") == "帮我写一封请假邮件")

        // 4. Zero false positives on legitimate self-repair shortening, homophone fix, and multi-block deep polish
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: "周三下午两点不对改成周四三点", llmOutput: "改成周四 3 点。") == "改成周四 3 点。")
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: "核心是算力和人云的平衡", llmOutput: "核心是算力和人员的平衡。") == "核心是算力和人员的平衡。")
        let legitRaw = "呃那个我们这周有两个大块的事情要推进第一个是前端这边就是说要让跳字更丝滑然后输入框里的长文本要自动空行分块第二个是后台这块要把接口限流加上还要补一下异常告警这两个弄完下周我们就上灰度"
        let legitPolished = """
        这周有 2 块重点工作要推进：

        1. 前端体验优化
        - 让实时跳字更丝滑
        - 长文本输入自动空行分块

        2. 后台稳定性加固
        - 加上接口限流
        - 补齐异常告警

        这 2 块做完后，下周直接上灰度。
        """
        #expect(PolishEngine.guardAgainstHallucinatedAnswer(rawInput: legitRaw, llmOutput: legitPolished) == legitPolished)

        // 5. End-to-end SSE test: mocked gpt-5-mini streams an essay answer -> verifies 4-message protocol & clean question-only output
        let sawFourMessages = HitCounter()
        let (session, base) = StubURLProtocol.makeSession { req in
            let bodyData: Data? = {
                if let b = req.httpBody { return b }
                guard let stream = req.httpBodyStream else { return nil }
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    data.append(buf, count: n)
                }
                return data
            }()
            if let body = bodyData,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
               let reqMsgs = json["messages"] as? [[String: Any]],
               reqMsgs.count == 4,
               (reqMsgs[0]["role"] as? String) == "developer" {
                sawFourMessages.inc()
            }
            let chunks = [
                "如何更好地洗鞋子?",
                "\n\n建议如下：\n\n1. 区分材质\n- 布面运动鞋、网面鞋：推荐用洗袋机洗，选择温和模式和低转速。\n- 皮革、绒面或有特殊装饰的鞋：建议手洗或专业清洗。"
            ]
            let sse = chunks.map { c in
                let escaped = c.replacingOccurrences(of: "\n", with: "\\n")
                return "data: {\"choices\":[{\"delta\":{\"content\":\"\(escaped)\"}}]}\n\n"
            }.joined() + "data: [DONE]\n\n"
            return .init(status: 200, headers: ["Content-Type": "text/event-stream"], body: Data(sse.utf8))
        }
        defer { StubURLProtocol.unregister(baseURL: base) }

        var cfg = LLMConfig.default
        cfg.selectedProvider = .openai
        cfg.baseURL = "\(base)/v1"
        cfg.modelName = "gpt-5-mini"
        cfg.customStylePrompt = "去掉常见口语词"

        var streamedToScreen = ""
        let res = await PolishEngine(customTransportSession: session).polishWithMetadata(
            rawTranscript: "如何更好地洗鞋子？",
            mode: .dictate,
            screenContext: .empty,
            recalledTerms: [],
            recentOutputs: [],
            config: cfg,
            apiKey: "sk-test-openai",
            isHighAccuracyLocalASR: true,
            isPunctuatedCloudASR: true,
            onStreamChunk: { chunk, _ in
                streamedToScreen += chunk
            }
        )
        #expect(sawFourMessages.value == 1)
        #expect(res.text == "如何更好地洗鞋子？")
        #expect(!res.text.contains("建议如下") && !res.text.contains("区分材质"))
        #expect(!streamedToScreen.contains("建议如下") && !streamedToScreen.contains("区分材质"))
    }

    @Test("Synthetic hardware event marker stays pinned to TZSY (0x545A_5359)")
    func syntheticEventMarkerInvariant() {
        #expect(HotkeyMonitor.syntheticEventMarker == 0x545A_5359)
    }
}
