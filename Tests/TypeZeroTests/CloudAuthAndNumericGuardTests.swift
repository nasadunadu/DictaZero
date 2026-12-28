import Foundation
import Network
import Testing
@testable import TypeZeroKit

/// Minimal loopback HTTP/WS server for deterministic HTTP 401/503/200 header & body tests.
private final class LoopbackCloudHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "io.github.typezero.test.cloudhttp")
    private let lock = NSLock()
    private var _connectionCount = 0
    private var _didResumeStart = false
    private var connections: [NWConnection] = []
    private let responder: @Sendable (String) -> String

    var connectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _connectionCount
    }

    init(responder: @escaping @Sendable (String) -> String) throws {
        self.responder = responder
        self.listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async -> UInt16 {
        await withCheckedContinuation { cont in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                if case .ready = state, let port = self.listener.port?.rawValue {
                    self.lock.lock()
                    let shouldResume = !self._didResumeStart
                    self._didResumeStart = true
                    self.lock.unlock()
                    if shouldResume {
                        cont.resume(returning: port)
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            listener.start(queue: queue)
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        lock.lock()
        _connectionCount += 1
        connections.append(conn)
        lock.unlock()

        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let reqText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let rawResp = self.responder(reqText)
            conn.send(content: Data(rawResp.utf8), completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
    }

    func stop() {
        listener.cancel()
        lock.lock()
        let active = connections
        connections.removeAll()
        lock.unlock()
        for c in active { c.cancel() }
    }
}

private final class ThreadSafeBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }

    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@Suite("Cloud 401 Auth, Sliding Refresh & Numeric Guard Regressions", .tags(.t1, .t2, .error, .boundary))
struct CloudAuthNumericAuditP0RegressionTests {

    @Test("numericFactGuard accepts real-device Chinese spoken decimals, mixed Latin digits, and colloquial integers")
    func numericFactGuardSpokenChineseEquivalence() {
        // Real-device failure reproductions (space & hyphenated model forms + mixed Arabic/Chinese 点)
        let realRaw = "那查一个历史线程就是有一个公共服组建的 G PT IA二点六的生图的那个"
        let realPolishedSpace = "那查一个历史线程，就是有一个公共服务组件的 GPT Image 2.6 生图的那个。"
        let realPolishedHyphen = "那查一个历史线程，就是有一个公共服务组件的 gpt-image-2.6 生图的那个。"
        #expect(PolishEngine.guardAgainstHallucinatedAnswerWithReason(rawInput: realRaw, llmOutput: realPolishedSpace).guardHit == "none")
        #expect(PolishEngine.guardAgainstHallucinatedAnswerWithReason(rawInput: realRaw, llmOutput: realPolishedHyphen).guardHit == "none")

        let validPairs: [(String, String)] = [
            ("那查一个历史线程就是有一个公共服组建的 G PT IA 2点6的生图的那个", "那查一个历史线程，就是有一个公共服务组件的 GPT Image 2.6 生图的那个。"),
            ("那查一个历史线程就是有一个公共服组建的 G PT IA 二点6的生图的那个", "那查一个历史线程，就是有一个公共服务组件的 GPT Image 2.6 生图的那个。"),
            ("模型升级到二点六版本了。", "模型升级到 2.6 版本了。"),
            ("这个延迟大概零点五秒。", "这个延迟大概 0.5 秒。"),
            ("误差控制在零点零五以内。", "误差控制在 0.05 以内。"),
            ("缩放比例设成一点二五倍。", "缩放比例设成 1.25 倍。"),
            ("今天气温二十点五度。", "今天气温 20.5 度。"),
            ("我们试试 G PT六的效果。", "我们试试 GPT-6 的效果。"),
            ("我们试试 G PT六的效果。", "我们试试 GPT 6 的效果。"),
            ("我想试一个 G PT六的效果。", "我想试一个 GPT 6 的效果。"),
            ("把参数改成六。", "把参数改成 6。"),
            ("一共十六个样本。", "一共 16 个样本。"),
            ("一共二十六个样本。", "一共 26 个样本。"),
            ("预算大约两百块。", "预算大约 200 块。"),
            ("总计两百三十条记录。", "总计 230 条记录。"),
            ("月费大概三千五。", "月费大概 3500。"),
            ("目标做到一万五。", "目标做到 15000。"),
            ("目标做到一万五。", "目标做到 1.5 万。"),
            // Clock phrases with time-of-day cue or explicit 分/十 remain preserved
            ("下午三点零五开会。", "下午 3:05 开会。"),
            ("我们明天三点零五分准时出发。", "我们明天 3:05 准时出发。"),
            ("明天三点二十开会。", "明天 3:20 开会。"),
            // P1-1: Spoken summary count -> contiguous numbered list & Chinese comma list headers
            ("我们今天要做三件事，先检查接口，再看分段，最后测稳定性", "1. 检查接口\n2. 看分段\n3. 测稳定性"),
            ("这里有两个问题，首先是登录超时，其次是提示不清楚", "1. 登录超时\n2. 提示不清楚"),
            ("先检查日志，再看权限，最后重登测试", "一，检查日志\n二，看权限\n三，重登测试"),
            // P1-2: Mixed Chinese/Latin spoken numerals -> compact alphanumeric model/spec tokens
            ("我们测试一下 G PT六推理表现", "我们测试一下 GPT6 推理表现。"),
            ("这台电脑是苹果 M四芯片运行很快", "这台电脑是苹果 M4 芯片，运行很快。"),
            ("今年准备换一台 iPhone十六手机", "今年准备换一台 iPhone16 手机。"),
            ("本地部署了阿里 Qwen三模型", "本地部署了阿里 Qwen3 模型。"),
            ("把视频导出成 MP四格式发给我", "把视频导出成 MP4 格式发给我。"),
            ("这是一个 P零级别的线上问题", "这是一个 P0 级别的线上问题。"),
            ("接口已经切到了 v二版本", "接口已经切到了 v2 版本。"),
            // P1-3: Unhyphenated ASR tech tokens -> standard hyphenated/spaced notation
            ("文件编码统一保存成 utf8 格式", "文件编码统一保存成 UTF-8 格式。"),
            ("下载后核对一下安装包 sha256 校验值", "下载后核对一下安装包 SHA-256 校验值。"),
            ("语音转写备选可以用 gpt4o 模型", "语音转写备选可以用 GPT-4o 模型。"),
            ("家里路由器已经支持 wifi6 网络了", "家里路由器已经支持 Wi-Fi 6 网络了。"),
            ("先把这段签名转成 base64 字符串", "先把这段签名转成 Base-64 字符串。"),
            // R2-P1-2 legitimate self-repair + R2-P1-3 inline period numbered list
            ("不对，把编码从 utf8 改成 utf16", "把编码改成 utf16。"),
            ("我们今天要做三件事，先检查接口，再看分段，最后测稳定性", "今天要做：1. 检查接口；2. 看分段；3. 测稳定性。")
        ]
        for (raw, out) in validPairs {
            let res = PolishEngine.guardAgainstHallucinatedAnswerWithReason(rawInput: raw, llmOutput: out)
            #expect(res.guardHit == "none", "Expected pass for '\(raw)' -> '\(out)', got guardHit=\(res.guardHit)")
        }
    }

    @Test("numericFactGuard strictly blocks numeric tampering and fabricated numbers")
    func numericFactGuardBlocksTamperingAndFabrication() {
        let invalidPairs: [(String, String)] = [
            ("那查一个历史线程就是有一个公共服组建的 G PT IA二点六的生图的那个", "那查一个历史线程，就是有一个公共服务组件的 GPT Image 2.7 生图的那个。"),
            ("那查一个历史线程就是有一个公共服组建的 G PT IA二点六的生图的那个", "那查一个历史线程，就是有一个公共服务组件的 gpt-image-2.7 生图的那个。"),
            ("模型升级到二点六了。", "模型升级到 2.8 了。"),
            ("模型升级到二点六了。", "模型升级到 26 了。"),
            ("一共二十六个样本。", "一共 2.6 个样本。"),
            ("误差控制在零点零五以内。", "误差控制在 0.5 以内。"),
            ("今天气温二十点五度。", "今天气温 20 度。"),
            ("把参数改成六。", "把参数改成 5。"),
            ("我们试试 G PT六的效果。", "我们试试 GPT-5 的效果。"),
            ("预算大约两百块。", "预算大约 2000 块。"),
            ("请帮我把这段话整理得更通顺一些。", "请帮我把这 3 段话整理得更通顺一些。"),
            ("今天天气真不错我们出门走走。", "今天天气真不错，满分 100 分，我们出门走走。"),
            // P1-1 / P1-2 / P1-3 tampering & truncation counterexamples MUST stay blocked
            ("我们今天要做三件事，先检查接口，再看分段，最后测稳定性", "1. 检查接口\n2. 看分段"),
            ("这台电脑是苹果 M四芯片运行很快", "这台电脑是苹果 M3 芯片，运行很快。"),
            ("我们测试一下 G PT六推理表现", "我们测试一下 GPT5 推理表现。"),
            ("文件编码统一保存成 utf8 格式", "文件编码统一保存成 UTF-16 格式。"),
            ("下载后核对一下安装包 sha256 校验值", "下载后核对一下安装包 SHA-512 校验值。"),
            ("语音转写备选可以用 gpt4o 模型", "语音转写备选可以用 GPT-5o 模型。"),
            ("家里路由器已经支持 wifi6 网络了", "家里路由器已经支持 Wi-Fi 7 网络了。"),
            ("先把这段签名转成 base64 字符串", "先把这段签名转成 Base-32 字符串。"),
            ("接口已经切到了 v二版本", "接口已经切到了 v3 版本。"),
            ("这是一个 P零级别的线上问题", "这是一个 P1 级别的线上问题。"),
            ("今天开会讨论一下项目进度。", "今天 3 点开会讨论一下项目进度。"),
            // R2-P1-1: tech token digits must NEVER authorize fabricated standalone factual numbers
            ("我们是 B2B 团队，专注企业软件服务", "我们是 B2B 团队，专注企业软件服务，2 天就能交付。"),
            ("把视频导出成 MP4 格式发到群里", "把这 4 段视频导出成 MP4 格式发到群里。"),
            ("手机连上了 5G 信号很稳定", "手机连上了 5G 信号，5 小时都很稳定。"),
            // R2-P1-2: tech token tampering under self-repair keywords & fabricated extra tech models
            ("把文件编码改成 utf8 格式", "把文件编码改成 utf16 格式。"),
            ("把导出格式改成 MP4 文件", "把导出格式改成 MP3 文件。"),
            ("这台主力电脑是苹果 M4 芯片，旁边还有一台旧电脑", "这台主力电脑是苹果 M4 芯片，旁边还有一台 M3 旧电脑。"),
            // R2-P1-3 boundary: decimals after comma/semicolon must NEVER be treated as inline period list counts
            ("我们今天要做三件事，参数先记下来", "参数：1.5；2.6；3.8。")
        ]
        for (raw, out) in invalidPairs {
            let res = PolishEngine.guardAgainstHallucinatedAnswerWithReason(rawInput: raw, llmOutput: out)
            #expect(res.guardHit == "numericFactGuard", "Expected numericFactGuard for '\(raw)' -> '\(out)', got guardHit=\(res.guardHit)")
        }
    }

    @Test("VolcSeedASRClient skips earlyRetry on HTTP 401 (with or without X-TypeZero-Auth-Error) while preserving earlyRetry on 503")
    func volcSeedASR401SkipsEarlyRetryAndPreservesTransientRetry() async throws {
        // 1. HTTP 401 with X-TypeZero-Auth-Error header -> 1 attempt only, authExpired == true
        let server401Header = try LoopbackCloudHTTPServer { _ in
            "HTTP/1.1 401 Unauthorized\r\nX-TypeZero-Auth-Error: auth_expired\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        }
        let port401Header = await server401Header.start()
        defer { server401Header.stop() }

        let client1 = VolcSeedASRClient()
        let fired1 = ThreadSafeBox(false)
        let outcome1: (reason: String, isAuthExpired: Bool) = await withCheckedContinuation { cont in
            client1.onConnectionFallbackNeededWithAuth = { reason, isAuthExpired in
                let shouldResume = fired1.withLock { flag -> Bool in
                    guard !flag else { return false }
                    flag = true
                    return true
                }
                if shouldResume {
                    cont.resume(returning: (reason, isAuthExpired))
                }
            }
            client1.startSession(
                apiKey: "expired.jwt.token",
                hotwords: [],
                customEndpointURL: "ws://127.0.0.1:\(port401Header)/api/asr/ws",
                useBearerAuth: true
            )
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        client1.stopAndReset()

        #expect(outcome1.isAuthExpired == true)
        #expect(outcome1.reason.contains("401"))
        #expect(server401Header.connectionCount == 1, "HTTP 401 must NOT trigger earlyRetry")

        // 2. Bare HTTP 401 without custom header -> still skips earlyRetry, authExpired == true
        let server401Bare = try LoopbackCloudHTTPServer { _ in
            "HTTP/1.1 401 Unauthorized\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        }
        let port401Bare = await server401Bare.start()
        defer { server401Bare.stop() }

        let client2 = VolcSeedASRClient()
        let fired2 = ThreadSafeBox(false)
        let outcome2: (reason: String, isAuthExpired: Bool) = await withCheckedContinuation { cont in
            client2.onConnectionFallbackNeededWithAuth = { reason, isAuthExpired in
                let shouldResume = fired2.withLock { flag -> Bool in
                    guard !flag else { return false }
                    flag = true
                    return true
                }
                if shouldResume {
                    cont.resume(returning: (reason, isAuthExpired))
                }
            }
            client2.startSession(
                apiKey: "expired.jwt.token",
                hotwords: [],
                customEndpointURL: "ws://127.0.0.1:\(port401Bare)/api/asr/ws",
                useBearerAuth: true
            )
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        client2.stopAndReset()

        #expect(outcome2.isAuthExpired == true)
        #expect(server401Bare.connectionCount == 1)

        // 3. Transient HTTP 503 -> MUST still perform earlyRetry (2 attempts) with isAuthExpired == false
        let server503 = try LoopbackCloudHTTPServer { _ in
            "HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        }
        let port503 = await server503.start()
        defer { server503.stop() }

        let client3 = VolcSeedASRClient()
        let fired3 = ThreadSafeBox(false)
        let outcome3: (reason: String, isAuthExpired: Bool) = await withCheckedContinuation { cont in
            client3.onConnectionFallbackNeededWithAuth = { reason, isAuthExpired in
                let shouldResume = fired3.withLock { flag -> Bool in
                    guard !flag else { return false }
                    flag = true
                    return true
                }
                if shouldResume {
                    cont.resume(returning: (reason, isAuthExpired))
                }
            }
            client3.startSession(
                apiKey: "valid.jwt.token",
                hotwords: [],
                customEndpointURL: "ws://127.0.0.1:\(port503)/api/asr/ws",
                useBearerAuth: true
            )
        }
        client3.stopAndReset()

        #expect(outcome3.isAuthExpired == false)
        #expect(server503.connectionCount == 2, "Transient 503 should still execute earlyRetry once")
    }

    @Test("CloudTokenRefreshHandler strictly validates 3-segment JWT, case-insensitive header, 2xx status, and never overwrites with invalid values")
    func cloudTokenRefreshValidationMatrix() {
        guard let url = URL(string: "https://typezero.mykkai.com/api/me") else {
            Issue.record("Failed to construct test URL")
            return
        }
        let existingToken = "eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiJ1MSJ9.oldSig_123"
        let freshToken = "eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiJ1MSIsImV4cCI6OTk5fQ.newSig-456"

        // Case-insensitive header on 200 -> updates atomically
        let savedTokens = ThreadSafeBox<[String]>([])
        let okRespLower = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["x-typezero-refreshed-token": freshToken]
        )
        let updated = CloudTokenRefreshHandler.applyRefreshedTokenIfPresent(
            from: okRespLower,
            currentToken: existingToken,
            loadToken: { existingToken },
            saveToken: { tok in
                savedTokens.withLock { $0.append(tok) }
                return true
            }
        )
        #expect(updated == true)
        #expect(savedTokens.get() == [freshToken])

        // Identical token -> no-op
        let sameResp = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["X-TypeZero-Refreshed-Token": existingToken]
        )
        #expect(CloudTokenRefreshHandler.extractValidatedRefreshedToken(from: sameResp ?? HTTPURLResponse(), currentToken: existingToken) == nil)

        // Non-2xx response with valid JWT -> MUST be ignored
        let errResp = HTTPURLResponse(
            url: url,
            statusCode: 401,
            httpVersion: "HTTP/1.1",
            headerFields: ["X-TypeZero-Refreshed-Token": freshToken]
        )
        #expect(CloudTokenRefreshHandler.applyRefreshedTokenIfPresent(
            from: errResp,
            currentToken: existingToken,
            saveToken: { _ in Issue.record("Non-2xx must never overwrite token"); return true }
        ) == false)

        // Invalid / malformed / whitespace / control-char tokens -> MUST be rejected
        let invalidCandidates = [
            "",
            "   ",
            "onlyonepart",
            "two.parts",
            "four.parts.here.extra",
            ".missing.first",
            "missing..middle",
            "missing.last.",
            "eyJhbG.eyJ1aWQ.sig with space",
            "eyJhbG.eyJ1aWQ.sig\nnewline",
            "eyJhbG.eyJ1aWQ.sig\tcontrol",
            "eyJhbG.eyJ1aWQ.sig\u{0007}bell",
            "eyJhbG.eyJ1aWQ.sig$invalid"
        ]
        for bad in invalidCandidates {
            #expect(CloudTokenRefreshHandler.isValidJWTStructure(bad) == false, "Expected invalid JWT for '\(bad)'")
            let badResp = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["X-TypeZero-Refreshed-Token": bad]
            )
            let wrote = CloudTokenRefreshHandler.applyRefreshedTokenIfPresent(
                from: badResp,
                currentToken: existingToken,
                saveToken: { _ in Issue.record("Malformed token '\(bad)' must never overwrite Keychain"); return true }
            )
            #expect(wrote == false)
        }
    }

    @Test("CloudAuthExpirationTracker alerts immediately on 1st failure, throttles duplicates, recovers cleanly, and never fires for BYOK")
    func cloudAuthExpirationTrackerStateMachine() {
        var tracker = CloudAuthExpirationTracker()

        // BYOK mode (useOfficialCloudTrial == false) -> strictly ignored
        let byokRes = tracker.recordExpiration(isOfficialCloudMode: false, source: "asr_ws", reason: "HTTP 401")
        #expect(byokRes.accepted == false)
        #expect(byokRes.shouldNotifyUser == false)
        #expect(tracker.isExpired == false)

        // Official cloud mode: 1st 401 -> immediate alert
        let first = tracker.recordExpiration(isOfficialCloudMode: true, source: "asr_ws", reason: "HTTP 401 (auth_expired)")
        #expect(first.accepted == true)
        #expect(first.shouldNotifyUser == true)
        #expect(tracker.isExpired == true)

        // 2nd & 3rd 401 in same cycle -> throttled
        let second = tracker.recordExpiration(isOfficialCloudMode: true, source: "llm_chat_sse", reason: "auth_expired")
        #expect(second.accepted == true)
        #expect(second.shouldNotifyUser == false)
        let third = tracker.recordExpiration(isOfficialCloudMode: true, source: "api_me", reason: "auth_invalid")
        #expect(third.accepted == true)
        #expect(third.shouldNotifyUser == false)

        // Recovery clears expired state & resets throttle
        tracker.recordRecovery()
        #expect(tracker.isExpired == false)
        #expect(tracker.hasNotifiedInCurrentCycle == false)

        // Next expiration cycle alerts immediately again
        let nextCycle = tracker.recordExpiration(isOfficialCloudMode: true, source: "api_me", reason: "auth_expired")
        #expect(nextCycle.accepted == true)
        #expect(nextCycle.shouldNotifyUser == true)
    }

    @Test("StreamingASREngine.cloudTrialJWT handles 20,000 concurrent cross-thread long-JWT reads and writes with zero torn reads")
    func streamingASREngineCloudTrialJWTConcurrentReadWriteSafety() {
        let engine = StreamingASREngine()
        let tokenA = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9." + String(repeating: "A", count: 140) + ".sig_alpha_111111"
        let tokenB = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9." + String(repeating: "B", count: 220) + ".sig_bravo_222222222222"
        engine.cloudTrialJWT = tokenA

        let iterations = 20_000
        let corruptedReads = ThreadSafeBox(0)
        let writerReady = DispatchSemaphore(value: 0)
        let readerReady = DispatchSemaphore(value: 0)
        let goSignal = DispatchSemaphore(value: 0)
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            writerReady.signal()
            goSignal.wait()
            for i in 0..<iterations {
                engine.cloudTrialJWT = (i % 2 == 0) ? tokenA : tokenB
            }
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInteractive).async {
            readerReady.signal()
            goSignal.wait()
            for _ in 0..<iterations {
                let snap = engine.cloudTrialJWT
                if snap != tokenA && snap != tokenB {
                    corruptedReads.withLock { $0 += 1 }
                }
            }
            group.leave()
        }

        writerReady.wait()
        readerReady.wait()
        goSignal.signal()
        goSignal.signal()
        group.wait()

        #expect(corruptedReads.get() == 0, "Expected 0 torn reads across \(iterations) concurrent long-JWT reads/writes")
    }
}

extension StatefulSystemRegressionRoot {
    @Suite("Cloud 401 End-to-End HTTP, Sliding Token Refresh & AppState Alert Integration", .serialized, .tags(.t1, .t2, .error, .flow))
    struct CloudAuthIntegrationAuditP0RegressionTests {

        @Test("CloudAuthClient /api/me handles 401 auth_expired/auth_invalid and persists sliding X-TypeZero-Refreshed-Token on 200")
        func apiMe401AndSlidingRefresh() async throws {
            let savedTokens = ThreadSafeBox<[String]>([])
            let observerTokens = ThreadSafeBox<[String]>([])
            CloudAuthClient.setOnTokenRefreshed { tok in
                observerTokens.withLock { $0.append(tok) }
            }
            defer {
                CloudAuthClient.setOnTokenRefreshed(nil)
            }

            let oldToken = "eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiJ1MSJ9.oldSig111"
            let refreshedToken = "eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiJ1MSIsImV4cCI6OTk5OX0.freshSig222"

            // 1. /api/me 401 auth_expired
            let server401 = try LoopbackCloudHTTPServer { _ in
                let body = #"{"code":"auth_expired","error":"登录凭证已过期，请重新登录"}"#
                return "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nX-TypeZero-Auth-Error: auth_expired\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            }
            let port401 = await server401.start()
            defer { server401.stop() }

            do {
                _ = try await CloudAuthClient.fetchProfile(
                    token: oldToken,
                    baseURL: "http://127.0.0.1:\(port401)",
                    saveRefreshedToken: { tok in
                        savedTokens.withLock { $0.append(tok) }
                        return true
                    }
                )
                Issue.record("Expected CloudAuthError.authExpired on /api/me 401")
            } catch let err as CloudAuthError {
                if case .authExpired(let code, _) = err {
                    #expect(code == "auth_expired")
                } else {
                    Issue.record("Expected .authExpired, got \(err)")
                }
            }

            // 2. /api/me 200 with lowercase sliding refreshed token header
            let server200 = try LoopbackCloudHTTPServer { _ in
                let body = """
                {"ok":true,"user":{"id":"u1","email":"tester@example.com","balanceCny":10.0,"totalUsedCny":0.0,"asrSecondsUsed":0,"llmRequestsUsed":0,"trialGranted":true,"isBanned":false}}
                """
                return "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nx-typezero-refreshed-token: \(refreshedToken)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            }
            let port200 = await server200.start()
            defer { server200.stop() }

            let profile = try await CloudAuthClient.fetchProfile(
                token: oldToken,
                baseURL: "http://127.0.0.1:\(port200)",
                saveRefreshedToken: { tok in
                    savedTokens.withLock { $0.append(tok) }
                    return true
                }
            )
            #expect(profile.email == "tester@example.com")
            #expect(savedTokens.get() == [refreshedToken])
            #expect(observerTokens.get() == [refreshedToken])
        }

        @Test("PolishEngine handles 401 auth_expired/auth_invalid and sliding token refresh on /api/llm/v1/chat/completions and /models")
        func polishEngine401AndSlidingRefresh() async throws {
            let savedTokens = ThreadSafeBox<[String]>([])
            let oldToken = "eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiJ1MiJ9.oldSigAAA"
            let refreshedToken = "eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiJ1MiIsImV4cCI6OTk5OX0.freshSigBBB"

            // 1. /chat/completions SSE returns 401 with code: auth_expired; /models returns 401 with X-TypeZero-Auth-Error: auth_invalid
            let server401 = try LoopbackCloudHTTPServer { req in
                if req.hasPrefix("GET /api/llm/v1/models") {
                    let body = #"{"code":"auth_invalid","error":"invalid jwt"}"#
                    return "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nX-TypeZero-Auth-Error: auth_invalid\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                }
                let body = #"{"code":"auth_expired","error":"jwt expired"}"#
                return "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            }
            let port401 = await server401.start()
            defer { server401.stop() }

            let engine = PolishEngine()
            engine.treatAllRequestsAsOfficialCloudForTesting = true
            engine.saveRefreshedTokenOverrideForTesting = { tok in
                savedTokens.withLock { $0.append(tok) }
                return true
            }
            let expiredEvents = ThreadSafeBox<[(source: String, code: String?)]>([])
            engine.onOfficialCloudAuthExpired = { source, code, _ in
                expiredEvents.withLock { $0.append((source, code)) }
            }

            var cfg = LLMConfig()
            cfg.baseURL = "http://127.0.0.1:\(port401)/api/llm/v1"
            cfg.modelName = "typezero-engine"
            cfg.formattingStyle = .structured

            // Trigger /models 401
            engine.prewarmConnection(baseURL: cfg.baseURL, apiKey: oldToken)
            try? await Task.sleep(nanoseconds: 180_000_000)

            // Trigger /chat/completions SSE 401
            _ = try? await engine.previewStyle(
                sampleRawSpeech: "这是一段用来测试云端接口四零一认证过期提醒的完整长句子内容。",
                sceneContext: .empty,
                recalledTerms: [],
                config: cfg,
                apiKey: oldToken
            )

            let captured = expiredEvents.get()
            let sawModels401 = captured.contains { event in
                event.source == "llm_models" && event.code == "auth_invalid"
            }
            let sawChat401 = captured.contains { event in
                event.source == "llm_chat_sse" && event.code == "auth_expired"
            }
            #expect(sawModels401)
            #expect(sawChat401)

            // 2. /models 200 with X-TypeZero-Refreshed-Token persists new JWT & fires callback
            let server200 = try LoopbackCloudHTTPServer { _ in
                let body = #"{"data":[{"id":"typezero-engine"}]}"#
                return "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-TypeZero-Refreshed-Token: \(refreshedToken)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            }
            let port200 = await server200.start()
            defer { server200.stop() }

            let refreshedEvents = ThreadSafeBox<[String]>([])
            engine.onOfficialCloudTokenRefreshed = { tok in
                refreshedEvents.withLock { $0.append(tok) }
            }
            engine.prewarmConnection(baseURL: "http://127.0.0.1:\(port200)/api/llm/v1", apiKey: oldToken)
            try? await Task.sleep(nanoseconds: 200_000_000)

            #expect(savedTokens.get() == [refreshedToken])
            #expect(refreshedEvents.get() == [refreshedToken])
        }

        @Test("AppState alerts immediately on official cloud 401 failover, throttles repeats, recovers on re-auth, and never misalerts BYOK")
        @MainActor
        func appStateOfficial401AlertThrottleRecoveryAndBYOKIsolation() {
            let savedJWTWrites = ThreadSafeBox<[String]>([])
            let tmpDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("tz-cloud-auth-test-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let app = AppState(forQAPreview: true, isolatedStorageDirectory: tmpDir)
            app.saveCloudJWTOverrideForTesting = { val in
                savedJWTWrites.withLock { $0.append(val) }
                return true
            }
            var presentedAlerts: [(title: String, message: String, source: String)] = []
            app.onCloudAuthExpiredNoticePresented = { title, message, source in
                presentedAlerts.append((title, message, source))
            }

            // 1. BYOK mode (useOfficialCloudTrial == false): 401 MUST NOT alert as official cloud expiration
            app.llmConfig.useOfficialCloudTrial = false
            let byokNotified = app.handleCloudASRFailoverEvent(
                sessionToken: 101,
                reason: "HTTP 401 (auth_expired)",
                isAuthExpired: true
            )
            #expect(byokNotified == false)
            #expect(app.isCloudAuthExpired == false)
            #expect(presentedAlerts.isEmpty)
            #expect(!app.statusBanner.contains(AppState.cloudAuthExpiredUserMessage))

            // 2. Official cloud mode (useOfficialCloudTrial == true): 1st 401 alerts immediately
            app.llmConfig.useOfficialCloudTrial = true
            let firstNotified = app.handleCloudASRFailoverEvent(
                sessionToken: 201,
                reason: "HTTP 401 (auth_expired)",
                isAuthExpired: true
            )
            #expect(firstNotified == true)
            #expect(app.isCloudAuthExpired == true)
            #expect(app.isOfficialCloudTrialActive == false)
            #expect(presentedAlerts.count == 1)
            #expect(presentedAlerts[0].message == AppState.cloudAuthExpiredUserMessage)
            #expect(app.statusBanner.contains(AppState.cloudAuthExpiredUserMessage))
            #expect(app.cloudAuthMessage == AppState.cloudAuthExpiredUserMessage)

            // 3. Subsequent 401s in same cycle do NOT spam popups
            let secondNotified = app.handleCloudASRFailoverEvent(
                sessionToken: 202,
                reason: "HTTP 401 (auth_expired)",
                isAuthExpired: true
            )
            #expect(secondNotified == false)
            #expect(presentedAlerts.count == 1)

            // 4. Token refresh / re-login clears expiration state & resets throttle
            let freshToken = "eyJhbGciOiJIUzI1NiJ9.eyJ1aWQiOiJ1MyJ9.freshSigCCC"
            app.handleOfficialCloudTokenRefreshed(freshToken)
            #expect(app.isCloudAuthExpired == false)
            #expect(app.asrEngine.cloudTrialJWT == freshToken)
            #expect(app.statusBanner.isEmpty)

            // 5. Next expiration cycle alerts cleanly once again
            let nextCycleNotified = app.handleCloudASRFailoverEvent(
                sessionToken: 301,
                reason: "HTTP 401 (auth_expired)",
                isAuthExpired: true
            )
            #expect(nextCycleNotified == true)
            #expect(presentedAlerts.count == 2)

            // 6. Trace log records authExpired=true shown=true and NEVER prints plaintext JWT
            let traceURL = FileManager.default.temporaryDirectory.appendingPathComponent("typezero_injection_trace.log")
            if let traceContent = try? String(contentsOf: traceURL, encoding: .utf8) {
                #expect(traceContent.contains("asrFailover count=1 shown=true authExpired=true"))
                #expect(!traceContent.contains(freshToken), "Plaintext JWT must never appear in trace logs")
            }
        }
    }
}
