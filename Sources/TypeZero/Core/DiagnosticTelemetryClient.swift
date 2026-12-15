import Foundation

/// Strictly zero-PII, numeric & allowlisted-identifier diagnostic event for troubleshooting intermittent dictation issues.
/// NEVER contains spoken audio, raw/polished text, window titles, lexicon entries, clipboard contents, or API keys.
public struct DictationTelemetryEvent: Codable, Sendable, Equatable {
    public let ts: Int64
    public let appVer: String
    public let appBuild: String
    public let osVer: String
    public let arch: String
    public let mode: String
    public let asr: String
    public let llmProvider: String
    public let model: String
    public let style: String
    public let hasCustomStyle: Bool
    public let liveInline: Bool
    public let warmStandby: Bool
    public let appBundle: String
    public let gapSec: Int
    public let sameApp: Bool
    public let dialogCtxChars: Int
    public let recentCtxChars: Int
    public let precedingChars: Int
    public let selectedChars: Int
    public let asrRawChars: Int
    public let draftChars: Int
    public let emittedChars: Int
    public let boxLen: Int
    public let finalChars: Int
    public let durationMs: Int
    public let asrMs: Int
    public let ttftMs: Int
    public let llmTotalMs: Int
    public let e2eMs: Int
    public let fastPath: Bool
    public let specStatus: String
    public let guardHit: String
    public let finalizeBranch: String
    public let landed: Bool
    public let errorCode: String

    public init(
        ts: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        appVer: String,
        appBuild: String,
        osVer: String,
        arch: String,
        mode: String,
        asr: String,
        llmProvider: String,
        model: String,
        style: String,
        hasCustomStyle: Bool,
        liveInline: Bool,
        warmStandby: Bool,
        appBundle: String,
        gapSec: Int,
        sameApp: Bool,
        dialogCtxChars: Int,
        recentCtxChars: Int,
        precedingChars: Int,
        selectedChars: Int,
        asrRawChars: Int,
        draftChars: Int,
        emittedChars: Int,
        boxLen: Int,
        finalChars: Int,
        durationMs: Int,
        asrMs: Int,
        ttftMs: Int,
        llmTotalMs: Int,
        e2eMs: Int,
        fastPath: Bool,
        specStatus: String,
        guardHit: String,
        finalizeBranch: String,
        landed: Bool,
        errorCode: String = ""
    ) {
        self.ts = ts
        self.appVer = DiagnosticTelemetryClient.sanitizeIdentifier(appVer, maxLen: 24)
        self.appBuild = DiagnosticTelemetryClient.sanitizeIdentifier(appBuild, maxLen: 16)
        self.osVer = DiagnosticTelemetryClient.sanitizeIdentifier(osVer, maxLen: 24)
        self.arch = DiagnosticTelemetryClient.sanitizeIdentifier(arch, maxLen: 16)
        self.mode = DiagnosticTelemetryClient.sanitizeIdentifier(mode, maxLen: 20)
        self.asr = DiagnosticTelemetryClient.sanitizeIdentifier(asr, maxLen: 24)
        self.llmProvider = DiagnosticTelemetryClient.sanitizeIdentifier(llmProvider, maxLen: 24)
        self.model = DiagnosticTelemetryClient.sanitizeIdentifier(model, maxLen: 48)
        self.style = DiagnosticTelemetryClient.sanitizeIdentifier(style, maxLen: 20)
        self.hasCustomStyle = hasCustomStyle
        self.liveInline = liveInline
        self.warmStandby = warmStandby
        self.appBundle = DiagnosticTelemetryClient.sanitizeIdentifier(appBundle, maxLen: 64)
        self.gapSec = max(-1, min(604_800, gapSec))
        self.sameApp = sameApp
        self.dialogCtxChars = max(0, min(50_000, dialogCtxChars))
        self.recentCtxChars = max(0, min(50_000, recentCtxChars))
        self.precedingChars = max(0, min(50_000, precedingChars))
        self.selectedChars = max(0, min(50_000, selectedChars))
        self.asrRawChars = max(0, min(50_000, asrRawChars))
        self.draftChars = max(0, min(50_000, draftChars))
        self.emittedChars = max(0, min(50_000, emittedChars))
        self.boxLen = max(-1, min(200_000, boxLen))
        self.finalChars = max(0, min(50_000, finalChars))
        self.durationMs = max(0, min(600_000, durationMs))
        self.asrMs = max(0, min(600_000, asrMs))
        self.ttftMs = max(0, min(600_000, ttftMs))
        self.llmTotalMs = max(0, min(600_000, llmTotalMs))
        self.e2eMs = max(0, min(600_000, e2eMs))
        self.fastPath = fastPath
        self.specStatus = DiagnosticTelemetryClient.sanitizeIdentifier(specStatus, maxLen: 32)
        self.guardHit = DiagnosticTelemetryClient.sanitizeIdentifier(guardHit, maxLen: 32)
        self.finalizeBranch = DiagnosticTelemetryClient.sanitizeIdentifier(finalizeBranch, maxLen: 48)
        self.landed = landed
        self.errorCode = DiagnosticTelemetryClient.sanitizeIdentifier(errorCode, maxLen: 48)
    }
}

/// Lightweight, best-effort background batch uploader for strictly numeric/enum dictation diagnostics.
/// Flushes every 10 events or after 60s idle; silently drops batches on network failure and never blocks dictation.
public final class DiagnosticTelemetryClient: @unchecked Sendable {
    public static let shared = DiagnosticTelemetryClient()
    public static let endpointURLString = "\(CloudAuthClient.baseURL)/api/telemetry/diagnostics"

    private let lock = NSLock()
    private var _isEnabled: Bool = true
    private var _includeAccountIdentity: Bool = false
    private var pending: [DictationTelemetryEvent] = []
    private var flushTimer: DispatchWorkItem?
    private let queue = DispatchQueue(label: "io.github.typezero.telemetry.diagnostics", qos: .utility)
    private let ephemeralAnonymousDeviceID: String = {
        let raw = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        return "anon-\(raw.prefix(16))"
    }()

    private let maxQueueSize = 60
    private let flushBatchThreshold = 10
    private let flushIdleSeconds: TimeInterval = 60.0

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.0
        cfg.timeoutIntervalForResource = 10.0
        return URLSession(configuration: cfg)
    }()

    public var isEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _isEnabled
        }
        set {
            lock.lock()
            _isEnabled = newValue
            if !newValue {
                pending.removeAll(keepingCapacity: false)
                flushTimer?.cancel()
                flushTimer = nil
            }
            lock.unlock()
            if !newValue {
                session.getAllTasks { tasks in
                    for task in tasks { task.cancel() }
                }
            }
        }
    }

    /// Controls whether diagnostics attach stable device/account identity for 1-on-1 support (`false` by default).
    /// When `false`, uploads use an ephemeral per-launch `anon-*` ID, coarse app category, and zero auth headers.
    public var includeAccountIdentity: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _includeAccountIdentity
        }
        set {
            lock.lock()
            _includeAccountIdentity = newValue
            lock.unlock()
        }
    }

    public static func coarseAppCategory(for bundleID: String) -> String {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return "unknown" }
        if lower.contains("typezero") || lower.contains("dictazero") { return "own" }
        if ["terminal", "iterm", "warp", "ghostty", "alacritty", "kitty"].contains(where: { lower.contains($0) }) {
            return "terminal"
        }
        if ["xcode", "cursor", "vscode", "code", "zed", "antigravity", "jetbrains"].contains(where: { lower.contains($0) }) {
            return "code"
        }
        if ["wechat", "xinwechat", "qq", "slack", "telegram", "discord", "lark", "feishu", "messages", "whatsapp", "dingtalk"].contains(where: { lower.contains($0) }) {
            return "im"
        }
        if ["safari", "chrome", "firefox", "edgemac", "brave", "arc", "browser", "vivaldi", "opera"].contains(where: { lower.contains($0) }) {
            return "browser"
        }
        if ["mail", "outlook", "spark", "mimestream", "word", "pages", "notes", "obsidian", "notion"].contains(where: { lower.contains($0) }) {
            return "doc_mail"
        }
        return "other"
    }

    public func anonymizedEvent(_ event: DictationTelemetryEvent) -> DictationTelemetryEvent {
        DictationTelemetryEvent(
            ts: event.ts,
            appVer: event.appVer,
            appBuild: event.appBuild,
            osVer: event.osVer,
            arch: event.arch,
            mode: event.mode,
            asr: event.asr,
            llmProvider: event.llmProvider,
            model: event.model,
            style: event.style,
            hasCustomStyle: event.hasCustomStyle,
            liveInline: event.liveInline,
            warmStandby: event.warmStandby,
            appBundle: Self.coarseAppCategory(for: event.appBundle),
            gapSec: event.gapSec,
            sameApp: event.sameApp,
            dialogCtxChars: event.dialogCtxChars,
            recentCtxChars: event.recentCtxChars,
            precedingChars: event.precedingChars,
            selectedChars: event.selectedChars,
            asrRawChars: event.asrRawChars,
            draftChars: event.draftChars,
            emittedChars: event.emittedChars,
            boxLen: event.boxLen,
            finalChars: event.finalChars,
            durationMs: event.durationMs,
            asrMs: event.asrMs,
            ttftMs: event.ttftMs,
            llmTotalMs: event.llmTotalMs,
            e2eMs: event.e2eMs,
            fastPath: event.fastPath,
            specStatus: event.specStatus,
            guardHit: event.guardHit,
            finalizeBranch: event.finalizeBranch,
            landed: event.landed,
            errorCode: event.errorCode
        )
    }

    /// Strict ASCII identifier whitelist: strips any non-`[A-Za-z0-9._:/+-]` scalars so prose/CJK/tokens can never leak.
    public static func sanitizeIdentifier(_ raw: String, maxLen: Int) -> String {
        guard !raw.isEmpty, maxLen > 0 else { return "" }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(min(raw.unicodeScalars.count, maxLen))
        for sc in raw.unicodeScalars {
            let v = sc.value
            let allowed = (v >= 0x30 && v <= 0x39)      // 0-9
                || (v >= 0x41 && v <= 0x5A)             // A-Z
                || (v >= 0x61 && v <= 0x7A)             // a-z
                || v == 0x2E || v == 0x5F || v == 0x2D  // . _ -
                || v == 0x3A || v == 0x2F || v == 0x2B  // : / +
            if allowed {
                scalars.append(sc)
                if scalars.count >= maxLen { break }
            }
        }
        return String(scalars)
    }

    public static var currentArchLabel: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "other"
        #endif
    }

    public static var currentOSVersionLabel: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    public static var currentAppBuildLabel: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
    }

    public func record(_ event: DictationTelemetryEvent) {
        lock.lock()
        guard _isEnabled else {
            lock.unlock()
            return
        }
        pending.append(event)
        if pending.count > maxQueueSize {
            pending.removeFirst(pending.count - maxQueueSize)
        }
        let shouldFlushNow = pending.count >= flushBatchThreshold
        if !shouldFlushNow && flushTimer == nil {
            let item = DispatchWorkItem { [weak self] in
                self?.flushAsync()
            }
            flushTimer = item
            queue.asyncAfter(deadline: .now() + flushIdleSeconds, execute: item)
        }
        lock.unlock()

        if shouldFlushNow {
            flushAsync()
        }
    }

    public func flushAsync() {
        queue.async { [weak self] in
            self?.drainAndUploadBatch()
        }
    }

    /// Encodes a strictly sanitized JSON upload payload (`deviceId` + `events`), exposed for unit testing.
    public static func encodePayload(deviceId: String, events: [DictationTelemetryEvent], anonymous: Bool = false) -> Data? {
        struct WireBody: Encodable {
            let deviceId: String
            let anonymous: Bool?
            let events: [DictationTelemetryEvent]
        }
        let safeDevice = sanitizeIdentifier(deviceId, maxLen: 64)
        guard !safeDevice.isEmpty, !events.isEmpty else { return nil }
        return try? JSONEncoder().encode(WireBody(deviceId: safeDevice, anonymous: anonymous ? true : nil, events: Array(events.prefix(30))))
    }

    private func drainAndUploadBatch() {
        lock.lock()
        flushTimer?.cancel()
        flushTimer = nil
        guard _isEnabled, !pending.isEmpty else {
            pending.removeAll(keepingCapacity: false)
            lock.unlock()
            return
        }
        let attachIdentity = _includeAccountIdentity
        let batch = Array(pending.prefix(30))
        pending.removeFirst(batch.count)
        let hasMore = !pending.isEmpty
        lock.unlock()

        let outgoingEvents = attachIdentity ? batch : batch.map { anonymizedEvent($0) }
        let outgoingDeviceID = attachIdentity ? CloudAuthClient.persistentDeviceId : ephemeralAnonymousDeviceID
        guard let url = URL(string: Self.endpointURLString),
              let body = Self.encodePayload(deviceId: outgoingDeviceID, events: outgoingEvents, anonymous: !attachIdentity) else {
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if attachIdentity {
            let jwt = KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines)
            if !jwt.isEmpty {
                req.setValue("Bearer \(jwt)", forHTTPHeaderField: "Authorization")
            }
        }
        req.httpBody = body

        session.dataTask(with: req) { _, _, _ in
            // Fire-and-forget: never retry aggressively or surface UI errors.
        }.resume()

        if hasMore {
            queue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.drainAndUploadBatch()
            }
        }
    }
}
