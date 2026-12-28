import Foundation
import zlib

/// Native Swift binary WebSocket client for Volcengine Doubao Streaming ASR 2.0 (`Seed-ASR` / `volc.seedasr.sauc.duration`).
/// - Connects directly via domestic backbone (`connectionProxyDictionary = [:]`, immune to VPN proxy detour latency!).
/// - Streams 16kHz 16-bit mono PCM chunks every 160ms with Gzip framing (`wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async`).
/// - Injects user's personal lexicon directly into Seed-ASR's acoustic `corpus.context` hotwords layer!
public final class VolcSeedASRClient: @unchecked Sendable {
    private static let endpointURLString = "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async"
    public static let defaultResourceID = "volc.seedasr.sauc.duration"

    public struct WebSocketAuthInspection: Equatable, Sendable {
        public let isAuthExpired: Bool
        public let statusCode: Int?
        public let authErrorCode: String?
    }

    private final class SessionDelegateProxy: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate, @unchecked Sendable {
        weak var owner: VolcSeedASRClient?

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let owner else { return }
            if let http = task.response as? HTTPURLResponse {
                owner.recordHTTPResponse(http, forTaskID: task.taskIdentifier)
            }
            if let error, let wsTask = task as? URLSessionWebSocketTask {
                owner.handleDelegateTaskCompletionError(wsTask, error: error)
            }
        }
    }

    private let directSession: URLSession
    private let delegateProxy: SessionDelegateProxy
    private let sendQueue = DispatchQueue(label: "io.github.typezero.volc.seedasr.send", qos: .userInteractive)
    private let stateLock = NSLock()
    private var taskHTTPResponses: [Int: HTTPURLResponse] = [:]

    private var webSocketTask: URLSessionWebSocketTask?
    private var lastPrewarmAt: Date = .distantPast

    private var activeAPIKey: String = ""
    private var activeResourceID: String = VolcSeedASRClient.defaultResourceID
    private var activeEndpointURLString: String = VolcSeedASRClient.endpointURLString
    private var activeUseBearerAuth: Bool = false
    private var didRetryFreshSocket: Bool = false
    private var replayHandshakeFrames: [Data] = []
    private var sentAudioChunkCount: Int = 0

    private var pendingPCM16Bytes = Data()
    private var sessionGeneration: UInt64 = 0
    private var isActive: Bool = false
    private var isFinishing: Bool = false
    private var isRetryingSocket: Bool = false
    private var hasFailedOver: Bool = false
    private var latestServerText: String = ""
    private var isLastUtteranceDefinite: Bool = false
    private var didReceiveFinalPacket: Bool = false
    private var hasDispatchedFinalPacket: Bool = false
    private var receivedFrameAfterFinalPacket: Bool = false
    private var _lastFinalizationPath: String = "none"
    private var receivedServerFrameCount: Int = 0
    private var finalContinuation: CheckedContinuation<String?, Never>?
    private var finalTimeoutWorkItem: DispatchWorkItem?
    private var postFinalSettleWorkItem: DispatchWorkItem?
    private var postFinalSettleToken: UInt64 = 0
    private var activeFinalTrailingSilenceSec: Double = 0.0
    private var activeFinalTimeoutMs: UInt64 = 0
    private var activePostFinalSettleWindowMs: UInt64 = DictationCoreContract.volcPostFinalSettleWindowMs
    private var finalizationIntermediateHandler: (@Sendable (String) -> Void)?

    public var onStreamingTranscript: ((_ text: String, _ isDefiniteUtterance: Bool) -> Void)?
    public var onConnectionFallbackNeeded: ((_ reason: String) -> Void)?
    public var onConnectionFallbackNeededWithAuth: ((_ reason: String, _ isAuthExpired: Bool) -> Void)?

    public static func inspectAuthExpiration(
        response: URLResponse?,
        reason: String = ""
    ) -> WebSocketAuthInspection {
        guard let http = response as? HTTPURLResponse else {
            return WebSocketAuthInspection(isAuthExpired: false, statusCode: nil, authErrorCode: nil)
        }
        let headerCode = CloudTokenRefreshHandler.headerValue(
            named: CloudTokenRefreshHandler.authErrorHeaderName,
            in: http
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyHeaderCode = (headerCode?.isEmpty == false) ? headerCode : nil
        let isAuthExpired = (http.statusCode == 401) || (nonEmptyHeaderCode != nil)
        return WebSocketAuthInspection(
            isAuthExpired: isAuthExpired,
            statusCode: http.statusCode,
            authErrorCode: nonEmptyHeaderCode
        )
    }

    fileprivate func recordHTTPResponse(_ response: HTTPURLResponse, forTaskID taskID: Int) {
        stateLock.lock()
        taskHTTPResponses[taskID] = response
        stateLock.unlock()
    }

    fileprivate func handleDelegateTaskCompletionError(_ task: URLSessionWebSocketTask, error: Error) {
        stateLock.lock()
        let isCurrent = (webSocketTask === task)
        let gen = sessionGeneration
        stateLock.unlock()
        guard isCurrent else { return }
        handleEarlySocketErrorOrFailover(
            failedTask: task,
            generation: gen,
            reason: error.localizedDescription
        )
    }

    private var currentSessionGeneration: UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return sessionGeneration
    }

    public static func retryDelayMilliseconds(for reason: String) -> Int {
        let lower = reason.lowercased()
        if lower.contains("429")
            || lower.contains("too many requests")
            || lower.contains("bad response")
            || lower.contains("busy") {
            return 180
        }
        return 0
    }

    private static func sanitizeTraceReason(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = cleaned.replacingOccurrences(of: " ", with: "_")
        return String(compact.prefix(96))
    }

    public var hasReceivedAnyServerFrame: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return receivedServerFrameCount > 0
    }

    /// Thread-safe snapshot of the latest streaming transcript received from Seed-ASR before two-pass finalization.
    public var currentServerTranscript: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return latestServerText
    }

    /// True when Seed-ASR already finalized the most recent spoken clause (`"definite": true`, two-pass already completed).
    public var hasDefiniteLatestUtterance: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isLastUtteranceDefinite
    }

    public var lastFinalizationPath: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _lastFinalizationPath
    }

    public init() {
        let proxy = SessionDelegateProxy()
        let cfg = URLSessionConfiguration.ephemeral
        // CRITICAL: Bypass system VPN/proxy so domestic WebSocket RTT stays ~25ms instead of ~300ms overseas detour!
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 5.0
        cfg.timeoutIntervalForResource = 300.0
        self.delegateProxy = proxy
        self.directSession = URLSession(configuration: cfg, delegate: proxy, delegateQueue: nil)
        proxy.owner = self
    }

    deinit {
        directSession.invalidateAndCancel()
    }

    /// Safely pre-warms DNS + TCP + TLS 1.3 Session Ticket to `openspeech.bytedance.com:443` (rate-limited to <= 1x per 25s).
    public func prewarmStandbySocket(apiKey: String, resourceID: String = VolcSeedASRClient.defaultResourceID) {
        stateLock.lock()
        guard Date().timeIntervalSince(lastPrewarmAt) >= 25.0 else {
            stateLock.unlock()
            return
        }
        lastPrewarmAt = Date()
        stateLock.unlock()

        guard let httpsURL = URL(string: "https://openspeech.bytedance.com/") else { return }
        var req = URLRequest(url: httpsURL)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 3.0
        directSession.dataTask(with: req) { _, _, _ in }.resume()
    }

    private func makeWebSocketTask(apiKey: String, resourceID: String, wsURL: URL, useBearerAuth: Bool = false) -> URLSessionWebSocketTask {
        var req = URLRequest(url: wsURL)
        req.timeoutInterval = 4.5
        if useBearerAuth {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        } else {
            req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
            req.setValue(resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        }
        req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Connect-Id")
        req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        let t = directSession.webSocketTask(with: req)
        t.resume()
        return t
    }

    static func buildInitPayload(
        hotwords: [String],
        dialogContext: [String],
        enableDDC: Bool,
        enableNonstream: Bool,
        endWindowSizeMs: Int? = nil
    ) -> [String: Any] {
        let hotwordObjs: [[String: String]] = hotwords.prefix(65).map { ["word": $0] }
        let dialogObjs: [[String: String]] = dialogContext
            .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).suffix(120)) }
            .filter { !$0.isEmpty }.prefix(2).map { ["text": $0] }
        var ctxObj: [String: Any] = [:]
        if !hotwordObjs.isEmpty { ctxObj["hotwords"] = hotwordObjs }
        if !dialogObjs.isEmpty { ctxObj["context_type"] = "dialog_ctx"; ctxObj["context_data"] = dialogObjs }
        var reqDict: [String: Any] = [
            "model_name": "bigmodel", "enable_itn": true, "enable_punc": true,
            "enable_ddc": enableDDC, "enable_nonstream": enableNonstream,
            "show_utterances": true, "result_type": "full"
        ]
        if let endWindowSizeMs, endWindowSizeMs > 0 { reqDict["end_window_size"] = endWindowSizeMs }
        if !ctxObj.isEmpty, let d = try? JSONSerialization.data(withJSONObject: ctxObj), let s = String(data: d, encoding: .utf8) {
            reqDict["corpus"] = ["context": s]
        }
        return [
            "user": ["uid": "typezero_macos_client"],
            "audio": ["format": "pcm", "codec": "raw", "rate": 16000, "bits": 16, "channel": 1],
            "request": reqDict
        ]
    }

    public func startSession(
        apiKey: String,
        hotwords: [String],
        dialogContext: [String] = [],
        enableDDC: Bool = true,
        enableNonstream: Bool = DictationCoreContract.volcEnableNonstreamTwoPass,
        endWindowSizeMs: Int? = nil,
        resourceID: String = VolcSeedASRClient.defaultResourceID,
        customEndpointURL: String? = nil,
        useBearerAuth: Bool = false
    ) {
        stopAndReset()
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCustomURL = customEndpointURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetURLString = trimmedCustomURL.isEmpty ? Self.endpointURLString : trimmedCustomURL
        guard !cleanKey.isEmpty, let wsURL = URL(string: targetURLString) else {
            onConnectionFallbackNeeded?(useBearerAuth ? "请先登录激活 TypeZero 自研云端引擎" : "未配置豆包语音 API Key")
            return
        }

        let initPayload = Self.buildInitPayload(
            hotwords: hotwords,
            dialogContext: dialogContext,
            enableDDC: enableDDC,
            enableNonstream: enableNonstream,
            endWindowSizeMs: endWindowSizeMs
        )

        guard let initJSONData = try? JSONSerialization.data(withJSONObject: initPayload) else {
            onConnectionFallbackNeeded?("云端握手包编码失败")
            return
        }
        // Encode initFrame synchronously BEFORE starting `listenLoop` so `replayHandshakeFrames` is ALWAYS populated
        // even if the initial WebSocket handshake fails within 1ms!
        let initFrame = Self.makeBinaryFrame(
            msgType: 0x1,
            flags: 0x0,
            serialization: 0x1,
            compression: 0x1,
            payload: Self.gzipCompress(initJSONData)
        )

        let task = makeWebSocketTask(apiKey: cleanKey, resourceID: resourceID, wsURL: wsURL, useBearerAuth: useBearerAuth)

        stateLock.lock()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        isActive = true
        isFinishing = false
        isRetryingSocket = false
        hasFailedOver = false
        latestServerText = ""
        isLastUtteranceDefinite = false
        didReceiveFinalPacket = false
        hasDispatchedFinalPacket = false
        receivedFrameAfterFinalPacket = false
        _lastFinalizationPath = "none"
        receivedServerFrameCount = 0
        sentAudioChunkCount = 0
        activeAPIKey = cleanKey
        activeResourceID = resourceID
        activeEndpointURLString = targetURLString
        activeUseBearerAuth = useBearerAuth
        didRetryFreshSocket = false
        replayHandshakeFrames = [initFrame]
        pendingPCM16Bytes.removeAll(keepingCapacity: true)
        self.webSocketTask = task
        sendQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillValid = (self.sessionGeneration == gen && self.webSocketTask === task && self.isActive)
            self.stateLock.unlock()
            guard stillValid else { return }

            task.send(.data(initFrame)) { [weak self] err in
                if let err {
                    self?.handleEarlySocketErrorOrFailover(
                        failedTask: task,
                        generation: gen,
                        reason: err.localizedDescription
                    )
                }
            }
        }
        stateLock.unlock()

        listenLoop(for: task, generation: gen)
    }

    /// Appends anti-aliased 16kHz Int16 PCM samples:
    /// Uses 60ms (1920-byte) fast-start packets for the first 3 frames to shave 40ms off first-word arrival,
    /// then transitions to 100ms (3200-byte) steady bidirectional packets!
    public func appendPCM16Samples(_ samples: [Int16]) {
        guard !samples.isEmpty else { return }

        var chunksToSend: [Data] = []
        stateLock.lock()
        guard isActive, !hasFailedOver else {
            stateLock.unlock()
            return
        }
        samples.withUnsafeBytes { rawBuf in
            pendingPCM16Bytes.append(contentsOf: rawBuf)
        }

        // While a replacement socket is replaying `initFrame` + early frames, hold incoming PCM safely in
        // `pendingPCM16Bytes` so `0x2` audio frames NEVER race ahead of the `0x1` handshake frame!
        guard !isRetryingSocket, let task = self.webSocketTask else {
            stateLock.unlock()
            return
        }

        while true {
            let packetBytes = (sentAudioChunkCount < DictationCoreContract.volcFastStartPacketCount)
                ? DictationCoreContract.volcFastStartPacketBytes
                : DictationCoreContract.volcSteadyPacketBytes
            guard pendingPCM16Bytes.count >= packetBytes else { break }
            chunksToSend.append(Data(pendingPCM16Bytes.prefix(packetBytes)))
            pendingPCM16Bytes.removeFirst(packetBytes)
            sentAudioChunkCount += 1
        }
        let gen = self.sessionGeneration
        let keepReplay = (receivedServerFrameCount == 0 && replayHandshakeFrames.count < 16)
        if !chunksToSend.isEmpty {
            enqueueAudioChunks(chunksToSend, on: task, generation: gen, keepReplay: keepReplay)
        }
        stateLock.unlock()
    }

    public func flushPendingAudioPacketIfNeeded() {
        stateLock.lock()
        guard isActive, !isRetryingSocket, !hasFailedOver, let task = webSocketTask, !pendingPCM16Bytes.isEmpty else {
            stateLock.unlock(); return
        }
        let chunk = pendingPCM16Bytes
        pendingPCM16Bytes.removeAll(keepingCapacity: true)
        sentAudioChunkCount += 1
        let gen = sessionGeneration
        let keepReplay = (receivedServerFrameCount == 0 && replayHandshakeFrames.count < 16)
        enqueueAudioChunks([chunk], on: task, generation: gen, keepReplay: keepReplay)
        stateLock.unlock()
    }

    private func enqueueAudioChunks(_ chunksToSend: [Data], on task: URLSessionWebSocketTask, generation gen: UInt64, keepReplay: Bool) {
        sendQueue.async { [weak self] in
            guard let self else { return }
            for chunk in chunksToSend {
                self.stateLock.lock()
                let stillValid = (self.sessionGeneration == gen && self.webSocketTask === task && (self.isActive || self.isFinishing) && !self.hasFailedOver)
                self.stateLock.unlock()
                guard stillValid else { return }
                let frame = Self.makeBinaryFrame(msgType: 0x2, flags: 0x0, serialization: 0x0, compression: 0x1, payload: Self.gzipCompress(chunk))
                if keepReplay {
                    self.stateLock.lock()
                    if self.sessionGeneration == gen && self.receivedServerFrameCount == 0 && self.replayHandshakeFrames.count < 16 {
                        self.replayHandshakeFrames.append(frame)
                    }
                    self.stateLock.unlock()
                }
                task.send(.data(frame)) { [weak self] err in
                    if let err { self?.handleEarlySocketErrorOrFailover(failedTask: task, generation: gen, reason: err.localizedDescription) }
                }
            }
        }
    }

    struct TimeoutResolution: Equatable { let text: String?; let finPath: String }

    static func resolveTimeoutFinalization(
        didReceiveFinalPacket: Bool, isLastUtteranceDefinite: Bool, remainingPCMBytes: Int,
        hasFailedOver: Bool, receivedServerFrameCount: Int, latestServerText: String,
        receivedFrameAfterFinalPacket: Bool, releaseTrailingSilenceSec: Double
    ) -> TimeoutResolution {
        let clean = latestServerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hasFailedOver, !clean.isEmpty else { return TimeoutResolution(text: nil, finPath: "timeoutLocal") }
        if didReceiveFinalPacket || (isLastUtteranceDefinite && remainingPCMBytes <= DictationCoreContract.volcSteadyPacketBytes) {
            return TimeoutResolution(text: clean, finPath: didReceiveFinalPacket ? "final" : "definite")
        }
        if receivedServerFrameCount > 0 && (receivedFrameAfterFinalPacket || releaseTrailingSilenceSec >= 0.24) {
            return TimeoutResolution(text: clean, finPath: "timeoutCloud")
        }
        return TimeoutResolution(text: nil, finPath: "timeoutLocal")
    }

    private enum FinalizationAction {
        case immediate(text: String?, generation: UInt64, reason: String, rxFrames: Int, txChunks: Int)
        case sendFinalAndAwait(remainingPCMBytes: Int, generation: UInt64)
    }

    private func prepareFinalizationState() -> FinalizationAction {
        stateLock.lock()
        defer { stateLock.unlock() }
        let gen = sessionGeneration
        let rx = receivedServerFrameCount
        let tx = sentAudioChunkCount
        guard isActive, !hasFailedOver, let task = webSocketTask else {
            let partialIfAny = hasFailedOver ? nil : (latestServerText.isEmpty ? nil : latestServerText)
            let reason = hasFailedOver ? "failedOver" : (webSocketTask == nil ? "noSocket" : "inactive")
            isActive = false
            isRetryingSocket = false
            _lastFinalizationPath = partialIfAny == nil ? "timeoutLocal" : (didReceiveFinalPacket ? "final" : "timeoutCloud")
            return .immediate(text: partialIfAny, generation: gen, reason: reason, rxFrames: rx, txChunks: tx)
        }
        isActive = false
        isFinishing = true
        isRetryingSocket = false
        let remainingPCM = pendingPCM16Bytes
        pendingPCM16Bytes.removeAll(keepingCapacity: false)
        if didReceiveFinalPacket {
            isFinishing = false
            let ready = latestServerText
            _lastFinalizationPath = ready.isEmpty ? "timeoutLocal" : "final"
            return .immediate(text: ready.isEmpty ? nil : ready, generation: gen, reason: "alreadyFinalPacket", rxFrames: rx, txChunks: tx)
        }
        // Enqueue `flags=0x2` inside `stateLock` so trailing chunks from `appendPCM16Samples` / `flushPendingAudioPacketIfNeeded` can never reorder after finish.
        sendQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillCurrent = (self.sessionGeneration == gen && self.webSocketTask === task)
            if stillCurrent {
                self.hasDispatchedFinalPacket = true
            }
            self.stateLock.unlock()
            guard stillCurrent else { return }
            let finalFrame = Self.makeBinaryFrame(
                msgType: 0x2,
                flags: 0x2,
                serialization: 0x0,
                compression: 0x1,
                payload: Self.gzipCompress(remainingPCM)
            )
            task.send(.data(finalFrame)) { _ in }
        }
        return .sendFinalAndAwait(remainingPCMBytes: remainingPCM.count, generation: gen)
    }

    /// Caller MUST hold `stateLock`. Returns any superseded settle work item to cancel and any newly armed work item to schedule after unlock.
    private func schedulePostFinalSettleLocked(
        generation: UInt64,
        textChanged: Bool
    ) -> (cancelledItem: DispatchWorkItem?, newItem: DispatchWorkItem?, delayMs: UInt64) {
        guard sessionGeneration == generation,
              finalContinuation != nil,
              activePostFinalSettleWindowMs > 0,
              activePostFinalSettleWindowMs < activeFinalTimeoutMs else {
            return (nil, nil, 0)
        }
        let clean = latestServerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard DictationCoreContract.canEarlySettlePostFinal(
            isFinishing: isFinishing,
            hasFailedOver: hasFailedOver,
            receivedFrameAfterFinalPacket: receivedFrameAfterFinalPacket,
            hasNonEmptyText: !clean.isEmpty,
            isLastUtteranceDefinite: isLastUtteranceDefinite,
            trailingSilenceSec: activeFinalTrailingSilenceSec
        ) else {
            return (nil, nil, 0)
        }
        if postFinalSettleWorkItem != nil && !textChanged {
            return (nil, nil, 0)
        }
        let previous = postFinalSettleWorkItem
        postFinalSettleToken &+= 1
        let expectedToken = postFinalSettleToken
        let delayMs = activePostFinalSettleWindowMs
        let settleItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            guard self.sessionGeneration == generation,
                  self.postFinalSettleToken == expectedToken,
                  let waiting = self.finalContinuation else {
                self.stateLock.unlock()
                return
            }
            let settledText = self.latestServerText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard DictationCoreContract.canEarlySettlePostFinal(
                isFinishing: self.isFinishing,
                hasFailedOver: self.hasFailedOver,
                receivedFrameAfterFinalPacket: self.receivedFrameAfterFinalPacket,
                hasNonEmptyText: !settledText.isEmpty,
                isLastUtteranceDefinite: self.isLastUtteranceDefinite,
                trailingSilenceSec: self.activeFinalTrailingSilenceSec
            ) else {
                self.postFinalSettleWorkItem = nil
                self.stateLock.unlock()
                return
            }
            self.finalContinuation = nil
            let timeoutItem = self.finalTimeoutWorkItem
            self.finalTimeoutWorkItem = nil
            self.postFinalSettleWorkItem = nil
            self.finalizationIntermediateHandler = nil
            self._lastFinalizationPath = "postFinalSettled"
            let rx = self.receivedServerFrameCount
            let tx = self.sentAudioChunkCount
            self.stateLock.unlock()

            timeoutItem?.cancel()
            ContextInjector.appendInjectionTrace("seedASR postFinalSettled gen=\(generation) settleMs=\(delayMs) rxFrames=\(rx) txChunks=\(tx) postFinalRx=1")
            waiting.resume(returning: settledText)
        }
        postFinalSettleWorkItem = settleItem
        return (previous, settleItem, delayMs)
    }

    /// Sends final trailing audio frame (`flags = 0x2`) and waits up to `timeoutMs` for Seed-ASR 2.0's definitive full-utterance result.
    /// Returns `nil` only when cloud draft cannot be safely used (failover, 0 frames, empty draft, or unconfirmed mid-speech tail).
    public func finishAndAwaitFinalTranscript(
        timeoutMs: UInt64 = 550,
        trailingSilenceSec: Double = 0.0,
        postFinalSettleWindowMs: UInt64 = DictationCoreContract.volcPostFinalSettleWindowMs,
        onIntermediateTranscript: (@Sendable (String) -> Void)? = nil
    ) async -> String? {
        let remainingPCMBytes: Int
        let gen: UInt64
        switch prepareFinalizationState() {
        case .immediate(let ready, let g, let reason, let rx, let tx):
            if ready == nil {
                ContextInjector.appendInjectionTrace("seedASR finishImmediate gen=\(g) outcome=nil reason=\(reason) rxFrames=\(rx) txChunks=\(tx)")
            }
            stopAndReset()
            return ready
        case .sendFinalAndAwait(let tailBytes, let g):
            remainingPCMBytes = tailBytes
            gen = g
        }

        let result: String? = await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            stateLock.lock()
            if sessionGeneration != gen || didReceiveFinalPacket || hasFailedOver {
                let txt = (sessionGeneration != gen || hasFailedOver) ? nil : (latestServerText.isEmpty ? nil : latestServerText)
                _lastFinalizationPath = txt == nil ? "timeoutLocal" : "final"
                stateLock.unlock()
                cont.resume(returning: txt)
                return
            }
            self.finalTimeoutWorkItem?.cancel()
            self.postFinalSettleWorkItem?.cancel()
            self.postFinalSettleWorkItem = nil
            self.postFinalSettleToken &+= 1
            self.activeFinalTrailingSilenceSec = trailingSilenceSec
            self.activeFinalTimeoutMs = timeoutMs
            self.activePostFinalSettleWindowMs = postFinalSettleWindowMs
            self.finalContinuation = cont
            self.finalizationIntermediateHandler = onIntermediateTranscript

            // Cancellable, generation-scoped hard timeout guard so old timers NEVER hijack a subsequent session!
            let timeoutItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                guard self.sessionGeneration == gen, let waiting = self.finalContinuation else {
                    self.stateLock.unlock()
                    return
                }
                self.finalContinuation = nil
                self.finalTimeoutWorkItem = nil
                let settleItem = self.postFinalSettleWorkItem
                self.postFinalSettleWorkItem = nil
                self.postFinalSettleToken &+= 1
                self.finalizationIntermediateHandler = nil
                let resolution = Self.resolveTimeoutFinalization(
                    didReceiveFinalPacket: self.didReceiveFinalPacket,
                    isLastUtteranceDefinite: self.isLastUtteranceDefinite,
                    remainingPCMBytes: remainingPCMBytes,
                    hasFailedOver: self.hasFailedOver,
                    receivedServerFrameCount: self.receivedServerFrameCount,
                    latestServerText: self.latestServerText,
                    receivedFrameAfterFinalPacket: self.receivedFrameAfterFinalPacket,
                    releaseTrailingSilenceSec: trailingSilenceSec
                )
                self._lastFinalizationPath = resolution.finPath
                let rx = self.receivedServerFrameCount
                let tx = self.sentAudioChunkCount
                let postRx = self.receivedFrameAfterFinalPacket ? 1 : 0
                self.stateLock.unlock()
                settleItem?.cancel()
                if resolution.text == nil || resolution.finPath == "timeoutCloud" {
                    ContextInjector.appendInjectionTrace("seedASR finishTimeout gen=\(gen) budgetMs=\(timeoutMs) rxFrames=\(rx) txChunks=\(tx) postFinalRx=\(postRx) outcome=\(resolution.finPath)")
                }
                waiting.resume(returning: resolution.text)
            }
            self.finalTimeoutWorkItem = timeoutItem
            let earlySettle = self.schedulePostFinalSettleLocked(generation: gen, textChanged: false)
            stateLock.unlock()

            earlySettle.cancelledItem?.cancel()
            if let settleItem = earlySettle.newItem {
                DispatchQueue.global(qos: .userInteractive).asyncAfter(
                    deadline: .now() + .milliseconds(Int(earlySettle.delayMs)),
                    execute: settleItem
                )
            }
            DispatchQueue.global(qos: .userInteractive).asyncAfter(
                deadline: .now() + .milliseconds(Int(timeoutMs)),
                execute: timeoutItem
            )
        }

        stopAndReset()
        return result
    }

    public func stopAndReset() {
        stateLock.lock()
        sessionGeneration &+= 1
        isActive = false
        isFinishing = false
        isRetryingSocket = false
        hasFailedOver = false
        latestServerText = ""
        isLastUtteranceDefinite = false
        didReceiveFinalPacket = false
        hasDispatchedFinalPacket = false
        receivedFrameAfterFinalPacket = false
        receivedServerFrameCount = 0
        sentAudioChunkCount = 0
        activeFinalTrailingSilenceSec = 0.0
        activeFinalTimeoutMs = 0
        activePostFinalSettleWindowMs = DictationCoreContract.volcPostFinalSettleWindowMs
        let task = webSocketTask
        webSocketTask = nil
        let timeoutItem = finalTimeoutWorkItem
        finalTimeoutWorkItem = nil
        let settleItem = postFinalSettleWorkItem
        postFinalSettleWorkItem = nil
        postFinalSettleToken &+= 1
        let waiting = finalContinuation
        finalContinuation = nil
        finalizationIntermediateHandler = nil
        replayHandshakeFrames.removeAll(keepingCapacity: false)
        pendingPCM16Bytes.removeAll(keepingCapacity: false)
        taskHTTPResponses.removeAll(keepingCapacity: false)
        stateLock.unlock()

        timeoutItem?.cancel()
        settleItem?.cancel()
        waiting?.resume(returning: nil)
        task?.cancel(with: .normalClosure, reason: nil)
    }

    /// If a pre-warmed standby WebSocket silently closed or hit a brief 429 overlap right on `startSession`,
    /// transparently swap in a fresh WebSocket and replay `initFrame` + early audio frames IN STRICT ORDER with 0 lost syllables!
    private func handleEarlySocketErrorOrFailover(
        failedTask: URLSessionWebSocketTask,
        generation: UInt64,
        reason: String
    ) {
        stateLock.lock()
        guard sessionGeneration == generation, webSocketTask === failedTask else {
            stateLock.unlock()
            return
        }
        let capturedResponse = (failedTask.response as? HTTPURLResponse) ?? taskHTTPResponses[failedTask.taskIdentifier]
        let authInspection = Self.inspectAuthExpiration(response: capturedResponse, reason: reason)
        if authInspection.isAuthExpired {
            stateLock.unlock()
            failedTask.cancel(with: .normalClosure, reason: nil)
            let codeTag = authInspection.authErrorCode ?? "auth_expired"
            let statusTag = authInspection.statusCode.map { "HTTP \($0)" } ?? "HTTP 401"
            let effectiveReason = "\(statusTag) (\(codeTag))"
            triggerFailover(generation: generation, reason: effectiveReason, isAuthExpired: true)
            return
        }
        if isActive,
           !didRetryFreshSocket,
           receivedServerFrameCount == 0,
           !replayHandshakeFrames.isEmpty,
           let wsURL = URL(string: activeEndpointURLString) {
            didRetryFreshSocket = true
            isRetryingSocket = true
            webSocketTask = nil
            let key = activeAPIKey
            let resID = activeResourceID
            let useBearer = activeUseBearerAuth
            let framesToReplay = replayHandshakeFrames
            stateLock.unlock()

            let retryDelayMs = Self.retryDelayMilliseconds(for: reason)
            ContextInjector.appendInjectionTrace("seedASR earlyRetry gen=\(generation) delayMs=\(retryDelayMs) replayFrames=\(framesToReplay.count) reason=\(Self.sanitizeTraceReason(reason))")
            failedTask.cancel(with: .normalClosure, reason: nil)

            let performReplacement = { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                guard self.sessionGeneration == generation, self.isActive, !self.hasFailedOver else {
                    self.isRetryingSocket = false
                    self.stateLock.unlock()
                    return
                }
                self.stateLock.unlock()

                let replacement = self.makeWebSocketTask(apiKey: key, resourceID: resID, wsURL: wsURL, useBearerAuth: useBearer)

                // Drain any PCM accumulated during the brief retry window right behind `framesToReplay`
                // BEFORE unlocking `isRetryingSocket`, guaranteeing `0x1` handshake ALWAYS precedes `0x2` audio!
                var queuedChunks: [Data] = []
                self.stateLock.lock()
                guard self.sessionGeneration == generation, self.isActive, !self.hasFailedOver else {
                    self.isRetryingSocket = false
                    self.stateLock.unlock()
                    replacement.cancel(with: .normalClosure, reason: nil)
                    return
                }
                while true {
                    let packetBytes = (self.sentAudioChunkCount < DictationCoreContract.volcFastStartPacketCount)
                        ? DictationCoreContract.volcFastStartPacketBytes
                        : DictationCoreContract.volcSteadyPacketBytes
                    guard self.pendingPCM16Bytes.count >= packetBytes else { break }
                    queuedChunks.append(Data(self.pendingPCM16Bytes.prefix(packetBytes)))
                    self.pendingPCM16Bytes.removeFirst(packetBytes)
                    self.sentAudioChunkCount += 1
                }
                self.webSocketTask = replacement
                self.isRetryingSocket = false
                self.stateLock.unlock()

                for f in framesToReplay {
                    replacement.send(.data(f)) { [weak self] err in
                        if let err {
                            self?.handleReplacementSocketSendError(
                                replacementTask: replacement,
                                generation: generation,
                                reason: err.localizedDescription
                            )
                        }
                    }
                }
                for chunk in queuedChunks {
                    let frame = Self.makeBinaryFrame(
                        msgType: 0x2,
                        flags: 0x0,
                        serialization: 0x0,
                        compression: 0x1,
                        payload: Self.gzipCompress(chunk)
                    )
                    replacement.send(.data(frame)) { [weak self] err in
                        if let err {
                            self?.handleReplacementSocketSendError(
                                replacementTask: replacement,
                                generation: generation,
                                reason: err.localizedDescription
                            )
                        }
                    }
                }
                self.listenLoop(for: replacement, generation: generation)
            }

            if retryDelayMs > 0 {
                sendQueue.asyncAfter(deadline: .now() + .milliseconds(retryDelayMs), execute: performReplacement)
            } else {
                sendQueue.async(execute: performReplacement)
            }
            return
        }
        stateLock.unlock()
        triggerFailover(generation: generation, reason: reason)
    }

    private func handleReplacementSocketSendError(
        replacementTask: URLSessionWebSocketTask,
        generation: UInt64,
        reason: String
    ) {
        stateLock.lock()
        let stillCurrent = (sessionGeneration == generation && webSocketTask === replacementTask)
        stateLock.unlock()
        guard stillCurrent else { return }
        triggerFailover(generation: generation, reason: reason)
    }

    private func triggerFailover(generation: UInt64, reason: String, isAuthExpired: Bool = false) {
        stateLock.lock()
        guard sessionGeneration == generation, !hasFailedOver else {
            stateLock.unlock()
            return
        }
        hasFailedOver = true
        isRetryingSocket = false
        _lastFinalizationPath = "timeoutLocal"
        let timeoutItem = finalTimeoutWorkItem
        finalTimeoutWorkItem = nil
        let settleItem = postFinalSettleWorkItem
        postFinalSettleWorkItem = nil
        postFinalSettleToken &+= 1
        let waiting = finalContinuation
        finalContinuation = nil
        finalizationIntermediateHandler = nil
        let rx = receivedServerFrameCount
        let tx = sentAudioChunkCount
        let wasActive = isActive
        stateLock.unlock()

        ContextInjector.appendInjectionTrace("seedASR failover gen=\(generation) active=\(wasActive) authExpired=\(isAuthExpired) rxFrames=\(rx) txChunks=\(tx) reason=\(Self.sanitizeTraceReason(reason))")
        timeoutItem?.cancel()
        settleItem?.cancel()
        waiting?.resume(returning: nil)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.currentSessionGeneration == generation else { return }
            self.onConnectionFallbackNeededWithAuth?(reason, isAuthExpired)
            self.onConnectionFallbackNeeded?(reason)
        }
    }

    private func listenLoop(for task: URLSessionWebSocketTask, generation: UInt64) {
        task.receive { [weak self] result in
            guard let self else { return }
            self.stateLock.lock()
            let isCurrent = (self.sessionGeneration == generation && self.webSocketTask === task)
            self.stateLock.unlock()
            guard isCurrent else { return }

            switch result {
            case .failure(let err):
                self.handleEarlySocketErrorOrFailover(
                    failedTask: task,
                    generation: generation,
                    reason: err.localizedDescription
                )

            case .success(let message):
                if case .data(let raw) = message {
                    let keepReading = self.handleIncomingBinaryFrame(raw, generation: generation)
                    if keepReading {
                        self.listenLoop(for: task, generation: generation)
                    }
                } else {
                    self.listenLoop(for: task, generation: generation)
                }
            }
        }
    }

    /// Returns `true` to continue reading subsequent frames, `false` when final packet or error arrived.
    private func handleIncomingBinaryFrame(_ raw: Data, generation: UInt64) -> Bool {
        guard raw.count >= 8 else { return true }
        let byte1 = raw[1]
        let byte2 = raw[2]
        let msgType = byte1 >> 4
        let flags = byte1 & 0x0F
        let serial = byte2 >> 4
        let comp = byte2 & 0x0F

        if msgType == 0xF {
            // Server Error Response
            var errMsg = "Seed-ASR server error"
            if raw.count >= 12 {
                let errLen = Int(raw.subdata(in: 8..<12).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
                let body = raw.subdata(in: 12..<min(raw.count, 12 + errLen))
                let unzipped = (comp == 0x1) ? Self.gzipDecompress(body) : body
                if let str = String(data: unzipped, encoding: .utf8), !str.isEmpty {
                    errMsg = str
                }
            }
            triggerFailover(generation: generation, reason: errMsg)
            return false
        }

        var offset = 4
        if flags == 0x1 || flags == 0x2 || flags == 0x3 {
            offset += 4
        }
        let isFinalStreamPacket = (flags == 0x2 || flags == 0x3)

        stateLock.lock()
        guard sessionGeneration == generation else {
            stateLock.unlock()
            return false
        }
        receivedServerFrameCount += 1
        if hasDispatchedFinalPacket {
            receivedFrameAfterFinalPacket = true
        }
        stateLock.unlock()

        guard raw.count >= offset + 4 else {
            if isFinalStreamPacket {
                completeFinalPacketIfNeeded(generation: generation)
                return false
            }
            armPostFinalSettleIfNeeded(generation: generation)
            return true
        }
        let payloadSize = Int(raw.subdata(in: offset..<(offset + 4)).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
        offset += 4
        guard payloadSize > 0, raw.count >= offset else {
            if isFinalStreamPacket {
                completeFinalPacketIfNeeded(generation: generation)
                return false
            }
            armPostFinalSettleIfNeeded(generation: generation)
            return true
        }

        let body = raw.subdata(in: offset..<min(raw.count, offset + payloadSize))
        let unzipped = (comp == 0x1) ? Self.gzipDecompress(body) : body

        if serial == 0x1,
           let json = try? JSONSerialization.jsonObject(with: unzipped) as? [String: Any],
           let resObj = json["result"] as? [String: Any],
           let text = resObj["text"] as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var isDefiniteClause = false
            if let utterances = resObj["utterances"] as? [[String: Any]],
               let lastUtt = utterances.last,
               let def = lastUtt["definite"] as? Bool {
                isDefiniteClause = def
            }

            stateLock.lock()
            guard sessionGeneration == generation else {
                stateLock.unlock()
                return false
            }
            let previousText = latestServerText
            if !trimmed.isEmpty {
                latestServerText = trimmed
                isLastUtteranceDefinite = isDefiniteClause
            }
            let textChanged = !trimmed.isEmpty && (trimmed != previousText)
            if isFinalStreamPacket {
                didReceiveFinalPacket = true
                let timeoutItem = finalTimeoutWorkItem
                finalTimeoutWorkItem = nil
                let settleItem = postFinalSettleWorkItem
                postFinalSettleWorkItem = nil
                postFinalSettleToken &+= 1
                let waiting = finalContinuation
                finalContinuation = nil
                finalizationIntermediateHandler = nil
                let finalOut = latestServerText
                let stillRecording = isActive
                _lastFinalizationPath = finalOut.isEmpty ? "timeoutLocal" : "final"
                stateLock.unlock()

                timeoutItem?.cancel()
                settleItem?.cancel()
                if stillRecording && finalOut.isEmpty {
                    triggerFailover(generation: generation, reason: "Seed-ASR_early_empty_final")
                    return false
                }
                if !trimmed.isEmpty {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.currentSessionGeneration == generation else { return }
                        self.onStreamingTranscript?(trimmed, true)
                    }
                }
                waiting?.resume(returning: finalOut.isEmpty ? nil : finalOut)
                return false
            }
            let settleAction = schedulePostFinalSettleLocked(generation: generation, textChanged: textChanged)
            let intermediateHandler = finalizationIntermediateHandler
            stateLock.unlock()

            settleAction.cancelledItem?.cancel()
            if let settleItem = settleAction.newItem {
                DispatchQueue.global(qos: .userInteractive).asyncAfter(
                    deadline: .now() + .milliseconds(Int(settleAction.delayMs)),
                    execute: settleItem
                )
            }

            if !trimmed.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.currentSessionGeneration == generation else { return }
                    self.onStreamingTranscript?(trimmed, isDefiniteClause)
                    intermediateHandler?(trimmed)
                }
            }
        } else if isFinalStreamPacket {
            completeFinalPacketIfNeeded(generation: generation)
            return false
        } else {
            armPostFinalSettleIfNeeded(generation: generation)
        }
        return true
    }

    private func armPostFinalSettleIfNeeded(generation: UInt64) {
        stateLock.lock()
        let settleAction = schedulePostFinalSettleLocked(generation: generation, textChanged: false)
        stateLock.unlock()
        settleAction.cancelledItem?.cancel()
        if let settleItem = settleAction.newItem {
            DispatchQueue.global(qos: .userInteractive).asyncAfter(
                deadline: .now() + .milliseconds(Int(settleAction.delayMs)),
                execute: settleItem
            )
        }
    }

    private func completeFinalPacketIfNeeded(generation: UInt64) {
        stateLock.lock()
        guard sessionGeneration == generation else {
            stateLock.unlock()
            return
        }
        didReceiveFinalPacket = true
        let timeoutItem = finalTimeoutWorkItem
        finalTimeoutWorkItem = nil
        let settleItem = postFinalSettleWorkItem
        postFinalSettleWorkItem = nil
        postFinalSettleToken &+= 1
        let waiting = finalContinuation
        finalContinuation = nil
        finalizationIntermediateHandler = nil
        let finalOut = latestServerText
        let stillRecording = isActive
        _lastFinalizationPath = finalOut.isEmpty ? "timeoutLocal" : "final"
        stateLock.unlock()

        timeoutItem?.cancel()
        settleItem?.cancel()
        if stillRecording && finalOut.isEmpty {
            triggerFailover(generation: generation, reason: "Seed-ASR_early_empty_final_frame")
            return
        }
        waiting?.resume(returning: finalOut.isEmpty ? nil : finalOut)
    }

    /// Live diagnostic probe: verifies `volc.seedasr.sauc.duration` (or TypeZero Cloud voucher relay) WebSocket auth + RTT in milliseconds.
    public static func probeHandshakeLatency(
        apiKey: String,
        resourceID: String = defaultResourceID,
        customEndpointURL: String? = nil,
        useBearerAuth: Bool = false
    ) async throws -> Int {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCustomURL = customEndpointURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetURLString = trimmedCustomURL.isEmpty ? endpointURLString : trimmedCustomURL
        guard !cleanKey.isEmpty, let wsURL = URL(string: targetURLString) else {
            throw NSError(domain: "TypeZero.SeedASR", code: -1, userInfo: [NSLocalizedDescriptionKey: "请先粘贴豆包语音 API Key 或兑换码"])
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 5.0
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: wsURL)
        req.timeoutInterval = 5.0
        if useBearerAuth {
            req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        } else {
            req.setValue(cleanKey, forHTTPHeaderField: "X-Api-Key")
            req.setValue(resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        }
        req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Connect-Id")
        req.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")

        let t0 = DispatchTime.now().uptimeNanoseconds
        let task = session.webSocketTask(with: req)
        task.resume()

        let initPayload: [String: Any] = [
            "user": ["uid": "typezero_probe"],
            "audio": ["format": "pcm", "codec": "raw", "rate": 16000, "bits": 16, "channel": 1],
            "request": ["model_name": "bigmodel", "enable_itn": true, "enable_punc": true, "result_type": "full"]
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: initPayload)
        let initFrame = makeBinaryFrame(msgType: 0x1, flags: 0x0, serialization: 0x1, compression: 0x1, payload: gzipCompress(jsonData))
        try await task.send(.data(initFrame))

        // Send 100ms silent final frame (`flags = 0x2`) and measure first server response frame
        let silentPCM = Data(count: 3200)
        let audioFrame = makeBinaryFrame(msgType: 0x2, flags: 0x2, serialization: 0x0, compression: 0x1, payload: gzipCompress(silentPCM))
        try await task.send(.data(audioFrame))

        let msg = try await task.receive()
        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
        task.cancel(with: .normalClosure, reason: nil)

        if case .data(let raw) = msg, raw.count >= 8 {
            let msgType = raw[1] >> 4
            let comp = raw[2] & 0x0F
            if msgType == 0xF {
                var detail = "鉴权或资源包错误"
                if raw.count >= 12 {
                    let errLen = Int(raw.subdata(in: 8..<12).withUnsafeBytes { $0.load(as: UInt32.self).bigEndian })
                    let body = raw.subdata(in: 12..<min(raw.count, 12 + errLen))
                    let unzipped = (comp == 0x1) ? gzipDecompress(body) : body
                    if let str = String(data: unzipped, encoding: .utf8), !str.isEmpty {
                        detail = str
                    }
                }
                throw NSError(domain: "TypeZero.SeedASR", code: -2, userInfo: [NSLocalizedDescriptionKey: detail])
            }
        }
        return max(1, elapsedMs)
    }

    // MARK: - Binary Framing & Native Zlib Gzip Helpers

    private static func makeBinaryFrame(
        msgType: UInt8,
        flags: UInt8,
        serialization: UInt8,
        compression: UInt8,
        payload: Data
    ) -> Data {
        var d = Data(capacity: 8 + payload.count)
        d.append((0x1 << 4) | 0x1)
        d.append((msgType << 4) | (flags & 0x0F))
        d.append((serialization << 4) | (compression & 0x0F))
        d.append(0x00)
        var beLen = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &beLen) { d.append(contentsOf: $0) }
        d.append(payload)
        return d
    }

    private static func gzipCompress(_ data: Data) -> Data {
        guard !data.isEmpty else {
            // Valid gzip representation of empty 0-byte payload
            var emptyStream = z_stream()
            guard deflateInit2_(&emptyStream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                return Data()
            }
            defer { deflateEnd(&emptyStream) }
            var out = Data(count: 32)
            out.withUnsafeMutableBytes { outBuf in
                if let base = outBuf.bindMemory(to: Bytef.self).baseAddress {
                    emptyStream.next_out = base
                    emptyStream.avail_out = uInt(outBuf.count)
                    _ = deflate(&emptyStream, Z_FINISH)
                }
            }
            out.count = Int(emptyStream.total_out)
            return out
        }

        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return data
        }
        defer { deflateEnd(&stream) }

        var out = Data(count: data.count + 64)
        data.withUnsafeBytes { inBuf in
            out.withUnsafeMutableBytes { outBuf in
                guard let inBase = inBuf.bindMemory(to: Bytef.self).baseAddress,
                      let outBase = outBuf.bindMemory(to: Bytef.self).baseAddress else { return }
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBase)
                stream.avail_in = uInt(data.count)
                stream.next_out = outBase
                stream.avail_out = uInt(outBuf.count)
                _ = deflate(&stream, Z_FINISH)
            }
        }
        out.count = Int(stream.total_out)
        return out
    }

    private static func gzipDecompress(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return data
        }
        defer { inflateEnd(&stream) }

        var fullOut = Data()
        let chunkCap = max(4096, data.count * 4)
        var temp = [UInt8](repeating: 0, count: chunkCap)

        data.withUnsafeBytes { inBuf in
            guard let inBase = inBuf.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBase)
            stream.avail_in = uInt(data.count)
            repeat {
                temp.withUnsafeMutableBufferPointer { outPtr in
                    guard let outBase = outPtr.baseAddress else { return }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkCap)
                    let ret = inflate(&stream, Z_NO_FLUSH)
                    let have = chunkCap - Int(stream.avail_out)
                    if have > 0 {
                        fullOut.append(outBase, count: have)
                    }
                    if ret != Z_OK {
                        stream.avail_out = 1
                    }
                }
            } while stream.avail_out == 0
        }
        return fullOut
    }
}
