import Foundation

/// Pure-Swift OpenAI Realtime Transcription WebSocket Client (`wss://api.openai.com/v1/realtime?intent=transcription`).
/// Supports OpenAI's low-latency streaming transcription models (`gpt-live-transcribe`, `gpt-realtime-whisper`):
/// - Streams 24kHz mono PCM16 audio via `input_audio_buffer.append` (Base64)
/// - Receives incremental `conversation.item.input_audio_transcription.delta` and `.completed` events live
/// - Pads short buffers to >=120ms before `input_audio_buffer.commit` so short taps never fail with `input_audio_buffer_commit_empty`
/// - Generation-scoped callbacks so rapid back-to-back dictation sessions can never cross-contaminate.
public final class OpenAIRealtimeASRClient: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    public var onTranscriptUpdate: ((String, Bool) -> Void)?
    public var onConnectionError: ((String) -> Void)?

    private var urlSession: URLSession!
    private var webSocketTask: URLSessionWebSocketTask?
    private let stateLock = NSLock()
    private let sendQueue = DispatchQueue(label: "com.typezero.openai.realtime.send", qos: .userInteractive)

    private var sessionGeneration: UInt64 = 0
    private var isActive: Bool = false
    private var isFinalizing: Bool = false
    private var handshakeSent: Bool = false
    private var didRetryMinimalSessionUpdate: Bool = false

    private var activeModel: String = OpenAITranscriptionClient.defaultLiveModel
    private var activeHotwords: [String] = []
    private var activeLanguageISO: String? = nil

    private var pendingPCM16Bytes = Data()
    private var totalAppendedPCM16Bytes: Int = 0
    private var completedItems: [String] = []
    private var currentItemDelta: String = ""
    private var latestTranscript: String = ""
    private var receivedServerEventCount: Int = 0

    private var finalContinuation: CheckedContinuation<String?, Never>?
    private var finalTimeoutWorkItem: DispatchWorkItem?

    /// 100ms @ 24kHz mono 16-bit PCM = 2400 samples * 2 bytes = 4800 bytes.
    private static let chunkSizeBytes = 4_800
    /// Minimum buffer length required by OpenAI Realtime before `input_audio_buffer.commit` (120ms @ 24kHz Int16).
    private static let minCommitBytes = 5_760

    public override init() {
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10.0
        cfg.timeoutIntervalForResource = 180.0
        cfg.waitsForConnectivity = false
        self.urlSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    public var currentServerTranscript: String {
        stateLock.lock()
        defer { stateLock.unlock() }
        return latestTranscript
    }

    /// Normalizes a user-supplied base URL (e.g. `https://api.openai.com/v1`) into
    /// `wss://api.openai.com/v1/realtime?intent=transcription` without any `?model=` query parameter.
    public static func normalizeRealtimeEndpoint(_ rawBaseURL: String) -> String {
        var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            trimmed = "https://api.openai.com/v1"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        if trimmed.lowercased().hasPrefix("https://") {
            trimmed = "wss://" + trimmed.dropFirst("https://".count)
        } else if trimmed.lowercased().hasPrefix("http://") {
            trimmed = "ws://" + trimmed.dropFirst("http://".count)
        } else if !trimmed.lowercased().hasPrefix("wss://") && !trimmed.lowercased().hasPrefix("ws://") {
            trimmed = "wss://" + trimmed
        }

        if let audioRange = trimmed.range(of: "/audio/transcriptions", options: [.caseInsensitive]) {
            trimmed = String(trimmed[..<audioRange.lowerBound])
        }

        let lower = trimmed.lowercased()
        if lower.contains("/realtime") {
            if lower.contains("intent=") {
                return trimmed
            }
            return trimmed + (trimmed.contains("?") ? "&intent=transcription" : "?intent=transcription")
        }
        if lower.hasSuffix("/v1") || lower.contains("/v1/") {
            return trimmed + "/realtime?intent=transcription"
        }
        return trimmed + "/v1/realtime?intent=transcription"
    }

    /// Sanitizes user lexicon hotwords for OpenAI Realtime `keywords` array (alphanumeric / CJK / space / hyphen / dot).
    public static func sanitizeKeywords(_ hotwords: [String], languageLocale: String? = nil, maxItems: Int = 25) -> [String] {
        let preferLatinOnly = languageLocale.flatMap { OpenAITranscriptionClient.isoLanguageCode(from: $0) } == "en"
        var seen = Set<String>()
        var out: [String] = []
        for raw in hotwords {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 32 else { continue }
            if preferLatinOnly {
                let hasCJK = trimmed.unicodeScalars.contains { ($0.value >= 0x4E00 && $0.value <= 0x9FFF) || ($0.value >= 0x3400 && $0.value <= 0x4DBF) }
                if hasCJK { continue }
            }
            // Strip characters that Realtime API rejects inside `keywords`
            let safeScalars = trimmed.unicodeScalars.filter { scalar in
                CharacterSet.alphanumerics.contains(scalar)
                    || scalar == " " || scalar == "-" || scalar == "_" || scalar == "."
                    || (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF)
                    || (scalar.value >= 0x3400 && scalar.value <= 0x4DBF)
            }
            let cleaned = String(String.UnicodeScalarView(safeScalars)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard cleaned.count >= 2 else { continue }
            let key = cleaned.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            out.append(cleaned)
            if out.count >= maxItems { break }
        }
        return out
    }

    /// Builds the GA OpenAI Realtime transcription `session.update` JSON payload.
    public static func buildSessionUpdatePayload(
        model: String,
        languageISO: String?,
        keywords: [String],
        minimal: Bool = false
    ) -> [String: Any] {
        let effectiveModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? OpenAITranscriptionClient.defaultLiveModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)

        var transcriptionObj: [String: Any] = [
            "model": effectiveModel
        ]
        if !minimal {
            if let iso = languageISO, !iso.isEmpty {
                // `gpt-live-transcribe` uses plural `languages` array (never send singular `language` alongside it)
                transcriptionObj["languages"] = [iso]
            }
            if !keywords.isEmpty {
                transcriptionObj["keywords"] = keywords
            }
        }

        return [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": 24_000
                        ],
                        "transcription": transcriptionObj,
                        "turn_detection": NSNull()
                    ]
                ]
            ]
        ]
    }

    public func startSession(
        baseURL: String,
        model: String,
        apiKey: String,
        hotwords: [String] = [],
        languageLocale: String? = nil
    ) {
        stopAndReset()

        let endpointStr = Self.normalizeRealtimeEndpoint(baseURL)
        guard let url = URL(string: endpointStr) else {
            onConnectionError?("无效的 OpenAI Realtime 接口地址：\(endpointStr)")
            return
        }

        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        if !cleanKey.isEmpty {
            req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        }

        let task = urlSession.webSocketTask(with: req)
        let iso = languageLocale.flatMap { OpenAITranscriptionClient.isoLanguageCode(from: $0) }
        let cleanKeywords = Self.sanitizeKeywords(hotwords, languageLocale: languageLocale)

        stateLock.lock()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        webSocketTask = task
        isActive = true
        isFinalizing = false
        handshakeSent = false
        didRetryMinimalSessionUpdate = false
        activeModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? OpenAITranscriptionClient.defaultLiveModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)
        activeHotwords = cleanKeywords
        activeLanguageISO = iso
        pendingPCM16Bytes.removeAll(keepingCapacity: true)
        totalAppendedPCM16Bytes = 0
        completedItems.removeAll(keepingCapacity: true)
        currentItemDelta = ""
        latestTranscript = ""
        receivedServerEventCount = 0
        stateLock.unlock()

        task.resume()
        listenLoop(task: task, generation: gen)

        // Safety fallback: if a compatible relay does not emit `session.created` within 450ms,
        // send `session.update` proactively so audio streaming is never blocked.
        sendQueue.asyncAfter(deadline: .now() + .milliseconds(450)) { [weak self] in
            self?.sendSessionUpdateIfNeeded(generation: gen, minimal: false)
        }
    }

    /// Streams 24kHz mono PCM16 samples into the Realtime transcription session.
    public func appendPCM16Samples24k(_ pcm16: [Int16]) {
        guard !pcm16.isEmpty else { return }
        let rawBytes = pcm16.withUnsafeBufferPointer { ptr -> Data in
            guard let base = ptr.baseAddress else { return Data() }
            return Data(bytes: base, count: ptr.count * MemoryLayout<Int16>.size)
        }
        guard !rawBytes.isEmpty else { return }

        stateLock.lock()
        guard isActive, !isFinalizing else {
            stateLock.unlock()
            return
        }
        let gen = sessionGeneration
        pendingPCM16Bytes.append(rawBytes)
        let canFlush = handshakeSent
        let task = webSocketTask
        var chunksToSend: [Data] = []
        if canFlush {
            while pendingPCM16Bytes.count >= Self.chunkSizeBytes {
                chunksToSend.append(pendingPCM16Bytes.prefix(Self.chunkSizeBytes))
                pendingPCM16Bytes.removeFirst(Self.chunkSizeBytes)
            }
        }
        stateLock.unlock()

        guard let task, !chunksToSend.isEmpty else { return }
        sendQueue.async { [weak self] in
            for chunk in chunksToSend {
                self?.sendAudioAppendFrame(chunk, task: task, generation: gen)
            }
        }
    }

    private enum FinishPreparation {
        case inactive(String?)
        case ready(task: URLSessionWebSocketTask, generation: UInt64, remainingAudio: Data, padSilenceBytes: Int, needsHandshake: Bool)
    }

    private func prepareFinishState() -> FinishPreparation {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard isActive, let task = webSocketTask else {
            let fallback = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            return .inactive(fallback.isEmpty ? nil : fallback)
        }
        isFinalizing = true
        let gen = sessionGeneration
        let remaining = pendingPCM16Bytes
        pendingPCM16Bytes.removeAll(keepingCapacity: false)
        let projectedBytes = totalAppendedPCM16Bytes + remaining.count
        let padBytes = projectedBytes < Self.minCommitBytes ? (Self.minCommitBytes - projectedBytes) : 0
        return .ready(
            task: task,
            generation: gen,
            remainingAudio: remaining,
            padSilenceBytes: padBytes,
            needsHandshake: !handshakeSent
        )
    }

    private func installFinalContinuation(_ cont: CheckedContinuation<String?, Never>, generation: UInt64, timeoutMs: Int) {
        stateLock.lock()
        guard isActive, sessionGeneration == generation else {
            let fallback = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            stateLock.unlock()
            cont.resume(returning: fallback.isEmpty ? nil : fallback)
            return
        }
        finalContinuation = cont
        finalTimeoutWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            guard self.sessionGeneration == generation, let pending = self.finalContinuation else {
                self.stateLock.unlock()
                return
            }
            self.finalContinuation = nil
            self.finalTimeoutWorkItem = nil
            self.isActive = false
            self.isFinalizing = false
            let best = self.latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            let task = self.webSocketTask
            self.webSocketTask = nil
            self.stateLock.unlock()

            task?.cancel(with: .normalClosure, reason: nil)
            pending.resume(returning: best.isEmpty ? nil : best)
        }
        finalTimeoutWorkItem = work
        stateLock.unlock()

        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(timeoutMs), execute: work)
    }

    public func finishAndAwaitFinalTranscript(timeoutMs: Int = 3500) async -> String? {
        let prep = prepareFinishState()
        switch prep {
        case .inactive(let existing):
            return existing
        case .ready(let task, let gen, let remainingAudio, let padSilenceBytes, let needsHandshake):
            return await withCheckedContinuation { cont in
                installFinalContinuation(cont, generation: gen, timeoutMs: timeoutMs)

                sendQueue.async { [weak self] in
                    guard let self else { return }
                    if needsHandshake {
                        self.sendSessionUpdateIfNeeded(generation: gen, minimal: false)
                    }
                    var tail = remainingAudio
                    if padSilenceBytes > 0 {
                        tail.append(Data(count: padSilenceBytes))
                    }
                    if !tail.isEmpty {
                        self.sendAudioAppendFrame(tail, task: task, generation: gen)
                    }
                    self.sendJSON(["type": "input_audio_buffer.commit"], task: task, generation: gen)
                }
            }
        }
    }

    public func stopAndReset() {
        stateLock.lock()
        sessionGeneration &+= 1
        isActive = false
        isFinalizing = false
        handshakeSent = false
        didRetryMinimalSessionUpdate = false
        let task = webSocketTask
        webSocketTask = nil
        let pending = finalContinuation
        finalContinuation = nil
        finalTimeoutWorkItem?.cancel()
        finalTimeoutWorkItem = nil
        pendingPCM16Bytes.removeAll(keepingCapacity: false)
        totalAppendedPCM16Bytes = 0
        completedItems.removeAll(keepingCapacity: false)
        currentItemDelta = ""
        latestTranscript = ""
        receivedServerEventCount = 0
        stateLock.unlock()

        task?.cancel(with: .goingAway, reason: nil)
        pending?.resume(returning: nil)
    }

    // MARK: - Live Connectivity & Model Probe

    /// End-to-end probe for `gpt-live-transcribe` / `gpt-realtime-whisper`:
    /// opens WS, sends `session.update`, awaits `session.updated` (or surfaces exact API error), and returns RTT in ms.
    public static func probeLatency(
        baseURL: String,
        model: String,
        apiKey: String,
        timeoutSeconds: TimeInterval = 8.0
    ) async throws -> Int {
        let endpointStr = normalizeRealtimeEndpoint(baseURL)
        guard let url = URL(string: endpointStr) else {
            throw NSError(domain: "TypeZero.OpenAIRealtime", code: -10, userInfo: [NSLocalizedDescriptionKey: "无效的 Realtime 接口地址：\(endpointStr)"])
        }
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty || PolishEngine.isKeylessLocalEndpoint(baseURL) else {
            throw NSError(domain: "TypeZero.OpenAIRealtime", code: -11, userInfo: [NSLocalizedDescriptionKey: "未配置 OpenAI API Key"])
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeoutSeconds
        cfg.timeoutIntervalForResource = timeoutSeconds
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
        if !cleanKey.isEmpty {
            req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let task = session.webSocketTask(with: req)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        let updatePayload = buildSessionUpdatePayload(model: model, languageISO: nil, keywords: [], minimal: true)
        let updateData = try JSONSerialization.data(withJSONObject: updatePayload)
        guard let updateText = String(data: updateData, encoding: .utf8) else {
            throw NSError(domain: "TypeZero.OpenAIRealtime", code: -12, userInfo: [NSLocalizedDescriptionKey: "无法编码 Realtime 握手请求"])
        }

        var didSendUpdate = false
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let msg = try await task.receive()
            let rawStr: String? = {
                switch msg {
                case .string(let s): return s
                case .data(let d): return String(data: d, encoding: .utf8)
                @unknown default: return nil
                }
            }()
            guard let text = rawStr,
                  let data = text.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["type"] as? String else {
                continue
            }

            if type == "session.created" && !didSendUpdate {
                didSendUpdate = true
                try await task.send(.string(updateText))
            } else if type == "session.updated" {
                let rttMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
                return max(1, rttMs)
            } else if type == "error" {
                let errObj = obj["error"] as? [String: Any]
                let errMsg = (errObj?["message"] as? String) ?? "Realtime 会话配置被拒绝"
                throw NSError(domain: "TypeZero.OpenAIRealtime", code: -13, userInfo: [NSLocalizedDescriptionKey: errMsg])
            }
        }
        throw NSError(domain: "TypeZero.OpenAIRealtime", code: -14, userInfo: [NSLocalizedDescriptionKey: "Realtime 握手超时（\(Int(timeoutSeconds))s）"])
    }

    // MARK: - Private Transport Helpers

    private func sendSessionUpdateIfNeeded(generation: UInt64, minimal: Bool) {
        stateLock.lock()
        guard isActive, sessionGeneration == generation, let task = webSocketTask else {
            stateLock.unlock()
            return
        }
        if handshakeSent && !minimal {
            stateLock.unlock()
            return
        }
        handshakeSent = true
        let model = activeModel
        let iso = activeLanguageISO
        let keywords = activeHotwords
        var bufferedChunks: [Data] = []
        while pendingPCM16Bytes.count >= Self.chunkSizeBytes {
            bufferedChunks.append(pendingPCM16Bytes.prefix(Self.chunkSizeBytes))
            pendingPCM16Bytes.removeFirst(Self.chunkSizeBytes)
        }
        stateLock.unlock()

        let payload = Self.buildSessionUpdatePayload(
            model: model,
            languageISO: iso,
            keywords: keywords,
            minimal: minimal
        )
        sendJSON(payload, task: task, generation: generation)
        for chunk in bufferedChunks {
            sendAudioAppendFrame(chunk, task: task, generation: generation)
        }
    }

    private func sendAudioAppendFrame(_ pcmBytes: Data, task: URLSessionWebSocketTask, generation: UInt64) {
        guard !pcmBytes.isEmpty else { return }
        stateLock.lock()
        guard sessionGeneration == generation, isActive else {
            stateLock.unlock()
            return
        }
        totalAppendedPCM16Bytes += pcmBytes.count
        stateLock.unlock()

        let b64 = pcmBytes.base64EncodedString()
        sendJSON(["type": "input_audio_buffer.append", "audio": b64], task: task, generation: generation)
    }

    private func sendJSON(_ obj: [String: Any], task: URLSessionWebSocketTask, generation: UInt64) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(text)) { [weak self] err in
            if let err {
                self?.handleSocketFailure(err.localizedDescription, generation: generation)
            }
        }
    }

    private func listenLoop(task: URLSessionWebSocketTask, generation: UInt64) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handleServerEventText(text, generation: generation)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        self.handleServerEventText(text, generation: generation)
                    }
                @unknown default:
                    break
                }
                self.stateLock.lock()
                let keepListening = self.isActive && self.sessionGeneration == generation && self.webSocketTask === task
                self.stateLock.unlock()
                if keepListening {
                    self.listenLoop(task: task, generation: generation)
                }
            case .failure(let error):
                self.handleSocketFailure(error.localizedDescription, generation: generation)
            }
        }
    }

    private func handleServerEventText(_ text: String, generation: UInt64) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }

        stateLock.lock()
        guard isActive, sessionGeneration == generation else {
            stateLock.unlock()
            return
        }
        receivedServerEventCount += 1
        stateLock.unlock()

        switch type {
        case "session.created":
            sendQueue.async { [weak self] in
                self?.sendSessionUpdateIfNeeded(generation: generation, minimal: false)
            }

        case "conversation.item.input_audio_transcription.delta":
            guard let delta = obj["delta"] as? String, !delta.isEmpty else { return }
            stateLock.lock()
            guard isActive, sessionGeneration == generation else {
                stateLock.unlock()
                return
            }
            currentItemDelta += delta
            let combined = (completedItems + [currentItemDelta]).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            latestTranscript = combined
            stateLock.unlock()
            if !combined.isEmpty {
                onTranscriptUpdate?(combined, false)
            }

        case "conversation.item.input_audio_transcription.completed":
            let itemText = (obj["transcript"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            stateLock.lock()
            guard isActive, sessionGeneration == generation else {
                stateLock.unlock()
                return
            }
            if !itemText.isEmpty {
                completedItems.append(itemText)
            } else if !currentItemDelta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                completedItems.append(currentItemDelta.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            currentItemDelta = ""
            let combined = completedItems.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            latestTranscript = combined
            let pending = isFinalizing ? finalContinuation : nil
            if pending != nil {
                finalContinuation = nil
                finalTimeoutWorkItem?.cancel()
                finalTimeoutWorkItem = nil
                isActive = false
                isFinalizing = false
            }
            let task = pending != nil ? webSocketTask : nil
            if pending != nil {
                webSocketTask = nil
            }
            stateLock.unlock()

            if !combined.isEmpty {
                onTranscriptUpdate?(combined, true)
            }
            if let pending {
                task?.cancel(with: .normalClosure, reason: nil)
                pending.resume(returning: combined.isEmpty ? nil : combined)
            }

        case "conversation.item.input_audio_transcription.failed":
            let errObj = obj["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? "OpenAI Realtime 转写失败"
            handleSocketFailure(msg, generation: generation)

        case "error":
            let errObj = obj["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? "OpenAI Realtime 接口报错"
            let code = (errObj?["code"] as? String) ?? ""
            // Defensive fallback: if strict `keywords`/`languages` validation rejected `session.update`, retry minimal config once
            let lowerMsg = msg.lowercased()
            let isConfigRejection = lowerMsg.contains("keyword")
                || lowerMsg.contains("language")
                || lowerMsg.contains("prompt")
                || code.contains("invalid_request")
            stateLock.lock()
            let canRetryMinimal = isConfigRejection && !didRetryMinimalSessionUpdate && !isFinalizing
            if canRetryMinimal {
                didRetryMinimalSessionUpdate = true
            }
            stateLock.unlock()
            if canRetryMinimal {
                sendQueue.async { [weak self] in
                    self?.sendSessionUpdateIfNeeded(generation: generation, minimal: true)
                }
                return
            }
            handleSocketFailure(msg, generation: generation)

        default:
            break
        }
    }

    private func handleSocketFailure(_ message: String, generation: UInt64) {
        stateLock.lock()
        guard isActive, sessionGeneration == generation else {
            stateLock.unlock()
            return
        }
        isActive = false
        let wasFinalizing = isFinalizing
        isFinalizing = false
        let best = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = finalContinuation
        finalContinuation = nil
        finalTimeoutWorkItem?.cancel()
        finalTimeoutWorkItem = nil
        let task = webSocketTask
        webSocketTask = nil
        stateLock.unlock()

        task?.cancel(with: .goingAway, reason: nil)
        if let pending {
            pending.resume(returning: best.isEmpty ? nil : best)
        } else if !wasFinalizing {
            onConnectionError?(message)
        }
    }
}
