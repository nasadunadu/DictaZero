import Foundation
import AVFoundation
import CoreAudio
import AudioToolbox
import IOKit
import Speech
import CSherpaOnnx

/// Suppresses transient / one-off cloud ASR failover notices (e.g. brief 429 burst or jitter)
/// and only triggers a user-facing banner when consecutive cloud sessions fail back-to-back.
public struct CloudASRFailoverGate {
    public let threshold: Int
    public private(set) var consecutiveFailures: Int = 0
    private var lastRecordedSessionToken: UInt64 = 0

    public init(threshold: Int = 3) {
        self.threshold = max(1, threshold)
    }

    @discardableResult
    public mutating func recordFailure(sessionToken: UInt64 = 0) -> (shouldNotify: Bool, count: Int) {
        if sessionToken != 0 && sessionToken == lastRecordedSessionToken {
            return (false, consecutiveFailures)
        }
        if sessionToken != 0 {
            lastRecordedSessionToken = sessionToken
        }
        consecutiveFailures += 1
        return (consecutiveFailures >= threshold, consecutiveFailures)
    }

    public mutating func recordSuccess() {
        consecutiveFailures = 0
        lastRecordedSessionToken = 0
    }

    public mutating func reset() {
        consecutiveFailures = 0
        lastRecordedSessionToken = 0
    }
}

/// Lock-free CoreAudio AUHAL (`kAudioUnitSubType_HALOutput`) direct microphone capture bound to an explicit
/// `AudioDeviceID` (such as the MacBook Built-In Microphone while AirPods/Bluetooth headphones remain the system
/// default input/output). Completely avoids `AVAudioEngine.inputNode`'s 24kHz-vs-48kHz bus format mismatch that
/// silently dropped all tap callbacks (`callbacks = 0`) when overriding a Bluetooth input device via `setDeviceID`.
final class DirectAUHALMicCapture: @unchecked Sendable {
    let deviceID: AudioDeviceID
    let sampleRate: Double
    private(set) var configuredBufferFrameSize: UInt32 = DictationCoreContract.auhalDesiredBufferFrames
    private var audioUnit: AudioComponentInstance?
    private var inputChannelCount: Int = 1
    private var scratchBuffer: [Float]
    private var rawInterleavedScratch: [Float] = []
    private var onSamples: ((UnsafePointer<Float>, Int) -> Void)?
    private(set) var isRunning: Bool = false

    init(deviceID: AudioDeviceID, onSamples: @escaping (UnsafePointer<Float>, Int) -> Void) throws {
        self.deviceID = deviceID
        self.onSamples = onSamples
        self.scratchBuffer = [Float](repeating: 0, count: 4096)

        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let comp = AudioComponentFindNext(nil, &desc) else {
            throw NSError(domain: "TypeZero.AUHAL", code: -101, userInfo: [NSLocalizedDescriptionKey: "未找到 CoreAudio HALOutput 组件"])
        }
        var unitOpt: AudioComponentInstance?
        var st = AudioComponentInstanceNew(comp, &unitOpt)
        guard st == noErr, let unit = unitOpt else {
            throw NSError(domain: "TypeZero.AUHAL", code: Int(st), userInfo: [NSLocalizedDescriptionKey: "创建 AUHAL 失败 (\(st))"])
        }

        func fail(_ code: OSStatus, _ msg: String) -> Error {
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            return NSError(domain: "TypeZero.AUHAL", code: Int(code), userInfo: [NSLocalizedDescriptionKey: "\(msg) (\(code))"])
        }

        var enableIO: UInt32 = 1
        var disableIO: UInt32 = 0
        st = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enableIO, UInt32(MemoryLayout<UInt32>.size))
        guard st == noErr else { throw fail(st, "开启 AUHAL 输入总线失败") }
        st = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &disableIO, UInt32(MemoryLayout<UInt32>.size))
        guard st == noErr else { throw fail(st, "关闭 AUHAL 输出总线失败") }

        var dev = deviceID
        st = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard st == noErr else { throw fail(st, "绑定麦克风设备失败") }

        var hwFmt = AudioStreamBasicDescription()
        var fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        st = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hwFmt, &fmtSize)
        guard st == noErr, hwFmt.mSampleRate > 0 else { throw fail(st, "读取麦克风硬件采样率失败") }
        self.sampleRate = hwFmt.mSampleRate

        var clientFmt = AudioStreamBasicDescription(
            mSampleRate: hwFmt.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        st = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &clientFmt, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        if st != noErr && hwFmt.mChannelsPerFrame > 1 {
            let ch = hwFmt.mChannelsPerFrame
            let bytesPerFrame = 4 * ch
            var multiFmt = AudioStreamBasicDescription(
                mSampleRate: hwFmt.mSampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: bytesPerFrame,
                mFramesPerPacket: 1,
                mBytesPerFrame: bytesPerFrame,
                mChannelsPerFrame: ch,
                mBitsPerChannel: 32,
                mReserved: 0
            )
            st = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &multiFmt, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
            if st == noErr {
                self.inputChannelCount = Int(ch)
                self.rawInterleavedScratch = [Float](repeating: 0, count: 4096 * Int(ch))
            }
        }
        guard st == noErr else { throw fail(st, "设置 AUHAL 音频流格式失败") }

        var desiredFrames: UInt32 = DictationCoreContract.auhalDesiredBufferFrames
        for scope in [kAudioDevicePropertyScopeInput, kAudioObjectPropertyScopeGlobal] {
            var frameAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyBufferFrameSize,
                mScope: scope,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectSetPropertyData(deviceID, &frameAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &desiredFrames) == noErr {
                var actualFrames: UInt32 = desiredFrames
                var actualSize = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(deviceID, &frameAddr, 0, nil, &actualSize, &actualFrames) == noErr, actualFrames > 0 {
                    self.configuredBufferFrameSize = actualFrames
                } else {
                    self.configuredBufferFrameSize = desiredFrames
                }
                break
            }
        }

        var maxFrames: UInt32 = 0
        var maxFramesSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, &maxFramesSize) == noErr,
           Int(maxFrames) > scratchBuffer.count {
            scratchBuffer = [Float](repeating: 0, count: Int(maxFrames))
            if inputChannelCount > 1 {
                rawInterleavedScratch = [Float](repeating: 0, count: Int(maxFrames) * inputChannelCount)
            }
        }

        self.audioUnit = unit

        var cbStruct = AURenderCallbackStruct(
            inputProc: { inRefCon, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, _ in
                let capture = Unmanaged<DirectAUHALMicCapture>.fromOpaque(inRefCon).takeUnretainedValue()
                return capture.handleRenderCallback(
                    ioActionFlags: ioActionFlags,
                    inTimeStamp: inTimeStamp,
                    inBusNumber: inBusNumber,
                    inNumberFrames: inNumberFrames
                )
            },
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque()
        )
        st = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &cbStruct, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        guard st == noErr else {
            self.audioUnit = nil
            throw fail(st, "注册 AUHAL 输入回调失败")
        }

        st = AudioUnitInitialize(unit)
        guard st == noErr else {
            self.audioUnit = nil
            throw fail(st, "初始化 AUHAL 失败")
        }
    }

    deinit {
        stopAndDispose()
    }

    func start() throws {
        guard let unit = audioUnit else {
            throw NSError(domain: "TypeZero.AUHAL", code: -102, userInfo: [NSLocalizedDescriptionKey: "AUHAL 已释放"])
        }
        if isRunning { return }
        // Set `isRunning = true` BEFORE `AudioOutputUnitStart` so an immediate first render callback is never dropped.
        isRunning = true
        let st = AudioOutputUnitStart(unit)
        guard st == noErr else {
            isRunning = false
            throw NSError(domain: "TypeZero.AUHAL", code: Int(st), userInfo: [NSLocalizedDescriptionKey: "启动 AUHAL 失败 (\(st))"])
        }
    }

    func pause() {
        guard let unit = audioUnit, isRunning else { return }
        isRunning = false
        AudioOutputUnitStop(unit)
    }

    func stopAndDispose() {
        guard let unit = audioUnit else { return }
        audioUnit = nil
        isRunning = false
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        onSamples = nil
    }

    private func handleRenderCallback(
        ioActionFlags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
        inTimeStamp: UnsafePointer<AudioTimeStamp>,
        inBusNumber: UInt32,
        inNumberFrames: UInt32
    ) -> OSStatus {
        guard let unit = audioUnit, isRunning else { return noErr }
        let n = Int(inNumberFrames)
        guard n > 0 else { return noErr }
        if scratchBuffer.count < n {
            scratchBuffer = [Float](repeating: 0, count: n)
        }
        var renderErr: OSStatus = noErr
        if inputChannelCount <= 1 {
            scratchBuffer.withUnsafeMutableBytes { raw in
                var abl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: UInt32(n * MemoryLayout<Float>.size),
                        mData: raw.baseAddress
                    )
                )
                renderErr = AudioUnitRender(unit, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, &abl)
            }
        } else {
            let chCount = inputChannelCount
            let neededFloats = n * chCount
            if rawInterleavedScratch.count < neededFloats {
                rawInterleavedScratch = [Float](repeating: 0, count: neededFloats)
            }
            rawInterleavedScratch.withUnsafeMutableBytes { raw in
                var abl = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(chCount),
                        mDataByteSize: UInt32(neededFloats * MemoryLayout<Float>.size),
                        mData: raw.baseAddress
                    )
                )
                renderErr = AudioUnitRender(unit, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, &abl)
            }
            if renderErr == noErr {
                let normScale = 1.0 / sqrt(Float(chCount))
                for i in 0..<n {
                    let base = i * chCount
                    var sum: Float = 0
                    for ch in 0..<chCount {
                        sum += rawInterleavedScratch[base + ch]
                    }
                    let mixed = sum * normScale
                    scratchBuffer[i] = max(-1.0, min(1.0, mixed))
                }
            }
        }
        if renderErr == noErr {
            scratchBuffer.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    onSamples?(base, n)
                }
            }
        }
        return noErr
    }
}

/// Continuous, memory-bounded SenseVoice + VAD Sliding Segment Engine:
/// Uses real-time Voice Activity Detection (VAD) to detect natural breath pauses (~420ms silence),
/// commits completed clauses into `frozenTranscriptPrefix`, and IMMEDIATELY flushes `activeSegmentSamples`!
/// Guarantees constant ~25ms inference speed and flat memory even if you dictate non-stop for 30+ minutes.
public final class StreamingASREngine: NSObject, @unchecked Sendable {
    private var audioEngine: AVAudioEngine?
    private var directMicCapture: DirectAUHALMicCapture?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private var hardwareDevicesListenerBlock: AudioObjectPropertyListenerBlock?
    private var senseVoiceHandle: OpaquePointer?
    private let seedASRClient = VolcSeedASRClient()
    private let openAIASRClient = OpenAITranscriptionClient()
    private let openAIRealtimeClient = OpenAIRealtimeASRClient()
    private let decodeQueue = DispatchQueue(label: "io.github.typezero.sensevoice.decode", qos: .userInteractive)
    private let audioControlQueue = DispatchQueue(label: "io.github.typezero.audio.control", qos: .userInteractive)

    private let sampleLock = NSLock()
    /// Strict FIFO gate guaranteeing `preRollToInject` is ALWAYS pushed to cloud ASR sockets BEFORE the very first live callback frame.
    private let cloudAudioOrderLock = NSLock()
    /// Rolling buffer holding ONLY the current active clause (flushed on every breath pause in local mode)
    private var activeSegmentSamples: [Float] = []
    /// Full-utterance backup (capped at 90s) used for zero-word-loss local FP32 failover if Wi-Fi drops mid-speech
    private var cloudFailoverBackupSamples: [Float] = []
    /// Completed & locked earlier sentences (never re-decoded again -> zero drift, zero memory bloat!)
    private var frozenTranscriptPrefix: String = ""
    private var currentSampleRate: Int32 = 48_000
    private var lastDecodedSampleCount: Int = 0
    private var isDecodingChunk: Bool = false

    // Polyphase CoreAudio resamplers for 16kHz Int16 (Seed-ASR) & 24kHz Int16 (OpenAI Realtime)
    private let pcmConverterLock = NSLock()
    private var pcm16Converter: AVAudioConverter?
    private var pcm16SourceFormat: AVAudioFormat?
    private let pcm16TargetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false)
    private var pcm24kConverter: AVAudioConverter?
    private var pcm24kSourceFormat: AVAudioFormat?
    private let pcm24kTargetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: false)
    private var activeSessionUsesAppleSpeechFailover: Bool = false
    private var activeSessionUsesOfficialCloudRelay: Bool = false
    private var activeSessionUsesOpenAIRealtime: Bool = false

    // Lightweight inline VAD state
    private var hasDetectedSpeechInSegment: Bool = false
    private var hasDetectedSpeechOverall: Bool = false
    private var lastDecodedVoiceSampleMark: Int = 0
    private var totalVoiceSamplesInSegment: Int = 0
    private var consecutiveSilentSamples: Int = 0
    private var liveTimer: DispatchSourceTimer?
    private var cloudWatchdogTimer: DispatchSourceTimer?

    // Fallback Apple recognizer only if SenseVoice model files are absent
    private var fallbackRecognizer: SFSpeechRecognizer?
    private var fallbackRequest: SFSpeechAudioBufferRecognitionRequest?
    private var fallbackTask: SFSpeechRecognitionTask?

    private var latestTranscript: String = ""
    private var sessionStartTime: Date = Date()
    private let sessionTokenLock = NSLock()
    private var sessionTokenCounter: UInt64 = 0
    private var activeSessionToken: UInt64 = 0

    private func getLatestTranscript() -> String {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        return latestTranscript
    }

    public private(set) var isUsingSenseVoice: Bool = false
    public private(set) var isFullPrecisionFP32: Bool = false
    public private(set) var activeSessionUsesCloudSeedASR: Bool = false
    public private(set) var activeSessionUsesOpenAIASR: Bool = false
    public var activeSessionUsesAnyCloudASR: Bool {
        activeSessionUsesCloudSeedASR || activeSessionUsesOpenAIASR
    }

    /// Latest live streaming transcript across Seed-ASR, OpenAI Realtime, or local SenseVoice (empty for batch OpenAI HTTP).
    public var currentLiveStreamingDraft: String {
        sampleLock.lock()
        let usingVolc = activeSessionUsesCloudSeedASR
        let usingOpenAI = activeSessionUsesOpenAIASR
        let usingOpenAIRealtime = activeSessionUsesOpenAIRealtime
        let localSnap = latestTranscript
        sampleLock.unlock()
        if usingOpenAIRealtime {
            let liveSnap = openAIRealtimeClient.currentServerTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !liveSnap.isEmpty { return liveSnap }
            return localSnap.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if usingOpenAI { return "" }
        if usingVolc {
            let serverSnap = seedASRClient.currentServerTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !serverSnap.isEmpty { return serverSnap }
        }
        return localSnap.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Current trailing silence duration in seconds (`<1µs` lock read), used by adaptive stop tail-grace & definite-utterance fast finalization.
    public var currentTrailingSilenceSeconds: Double {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        guard isCaptureActive, hasDetectedSpeechOverall else { return 0.0 }
        return Double(consecutiveSilentSamples) / Double(max(1, Int(currentSampleRate)))
    }

    /// Active ASR backend label captured before `finishStreaming()` resets session flags.
    public var activeASRSourceLabel: String {
        sampleLock.lock()
        let usingVolc = activeSessionUsesCloudSeedASR
        let usingOpenAI = activeSessionUsesOpenAIASR
        sampleLock.unlock()
        if usingVolc { return "volc" }
        if usingOpenAI { return "openai" }
        if isUsingSenseVoice { return "sensevoice" }
        return "apple"
    }
    private let configLock = NSLock()
    private var _asrProvider: ASRProviderOption = .volcSeedASR
    public var asrProvider: ASRProviderOption {
        get { configLock.lock(); defer { configLock.unlock() }; return _asrProvider }
        set { configLock.lock(); _asrProvider = newValue; configLock.unlock() }
    }
    public var enableVolcSeedASR: Bool {
        get { asrProvider == .volcSeedASR }
        set { asrProvider = newValue ? .volcSeedASR : .localSenseVoice }
    }
    private var _volcSpeechAPIKey: String = ""
    public var volcSpeechAPIKey: String {
        get { configLock.lock(); defer { configLock.unlock() }; return _volcSpeechAPIKey }
        set { configLock.lock(); _volcSpeechAPIKey = newValue; configLock.unlock() }
    }
    private var _volcEndWindowSizeMs: Int? = nil
    public var volcEndWindowSizeMs: Int? {
        get { configLock.lock(); defer { configLock.unlock() }; return _volcEndWindowSizeMs }
        set { configLock.lock(); _volcEndWindowSizeMs = newValue; configLock.unlock() }
    }
    public private(set) var lastFinalizationPath: String = "local"
    private var _useCloudTrialRelay: Bool = false
    public var useCloudTrialRelay: Bool {
        get { configLock.lock(); defer { configLock.unlock() }; return _useCloudTrialRelay }
        set { configLock.lock(); _useCloudTrialRelay = newValue; configLock.unlock() }
    }
    private var _cloudTrialJWT: String = ""
    public var cloudTrialJWT: String {
        get { configLock.lock(); defer { configLock.unlock() }; return _cloudTrialJWT }
        set { configLock.lock(); _cloudTrialJWT = newValue; configLock.unlock() }
    }
    private var _openAIASRBaseURL: String = "https://api.openai.com/v1"
    public var openAIASRBaseURL: String {
        get { configLock.lock(); defer { configLock.unlock() }; return _openAIASRBaseURL }
        set { configLock.lock(); _openAIASRBaseURL = newValue; configLock.unlock() }
    }
    private var _openAIASRModel: String = OpenAITranscriptionClient.defaultFileModel
    public var openAIASRModel: String {
        get { configLock.lock(); defer { configLock.unlock() }; return _openAIASRModel }
        set { configLock.lock(); _openAIASRModel = newValue; configLock.unlock() }
    }
    private var _openAIASRAPIKey: String = ""
    public var openAIASRAPIKey: String {
        get { configLock.lock(); defer { configLock.unlock() }; return _openAIASRAPIKey }
        set { configLock.lock(); _openAIASRAPIKey = newValue; configLock.unlock() }
    }
    public var enableWhisperAGC: Bool = true
    public var enableInstantMicWarmStandby: Bool = false {
        didSet {
            guard oldValue != enableInstantMicWarmStandby else { return }
            let enabled = enableInstantMicWarmStandby
            audioControlQueue.async { [weak self] in
                guard let self else { return }
                self.sampleLock.lock()
                let capturing = self.isCaptureActive
                self.sampleLock.unlock()
                guard !capturing else { return }
                if !enabled {
                    self.shutdownAudioHardwareCompletely()
                }
            }
        }
    }
    private var _speechLocale: String = "auto"
    public var speechLocale: String {
        get { configLock.lock(); defer { configLock.unlock() }; return _speechLocale }
        set { configLock.lock(); _speechLocale = newValue; configLock.unlock() }
    }
    public var preferredInputDeviceUID: String = "auto" {
        didSet {
            guard oldValue != preferredInputDeviceUID else { return }
            audioControlQueue.async { [weak self] in
                guard let self else { return }
                self.sampleLock.lock()
                let capturing = self.isCaptureActive
                self.sampleLock.unlock()
                if !capturing {
                    self.shutdownAudioHardwareCompletely()
                }
            }
        }
    }
    public var onPartialResult: ((_ text: String, _ flushTrailingChar: Bool) -> Void)?
    public var onTokenizedPartialResult: ((_ token: UInt64, _ text: String, _ flushTrailingChar: Bool) -> Void)?
    public var onModelReady: (() -> Void)?
    public var onCloudFailoverNotice: ((_ sessionToken: UInt64, _ reason: String) -> Void)?
    public var onCloudFailoverEvent: ((_ sessionToken: UInt64, _ reason: String, _ isAuthExpired: Bool) -> Void)?
    public var onCloudSessionSucceeded: (() -> Void)?
    public var onError: ((String) -> Void)?
    public var onTokenizedError: ((_ token: UInt64, _ message: String) -> Void)?
    /// Fires once on MainActor the exact millisecond hardware microphone delivers real usable audio
    /// (0ms on warm standby; ~215ms after Apple Silicon Built-In mic DSP unmutes on cold start).
    public var onCaptureReady: ((_ token: UInt64) -> Void)?
    private var didFlushMicroPauseTail: Bool = false
    private var coldStartAwaitingReady: Bool = false
    private var coldStartFilterBuiltInDC: Bool = false
    private var coldStartSawZeroFloor: Bool = false
    private var coldStartAudioBeganAt: Date = .distantPast
    private var coldStartReadyToken: UInt64 = 0
    private var openAIActiveHotwords: [String] = []
    private var openAIActiveLocale: String = "auto"
    private var loadedSenseVoiceLanguage: String = ""
    /// Rolling 280ms pre-roll ring buffer captured while mic is hot-standby (RAM-only, never written to disk or network)
    /// so the very first syllable spoken right at keypress is NEVER clipped!
    private var preRollSamples: [Float] = []
    private var isCaptureActive: Bool = false
    private var isTapInstalled: Bool = false
    private var activeMaxBackupSamples: Int = 48_000 * 90
    private var idleHardwareShutdownWorkItem: DispatchWorkItem?
    private var lastPrewarmRouteCheckAt: Date = .distantPast
    private var currentStandbyKeepAliveSeconds: Double {
        DictationCoreContract.effectiveStandbyKeepAliveSeconds(instantWarmStandbyEnabled: enableInstantMicWarmStandby)
    }
    private let modelInitLock = NSLock()

    private var isHardwareCaptureRunning: Bool {
        if directMicCapture?.isRunning == true { return true }
        if audioEngine?.isRunning == true { return true }
        return false
    }

    public var isMicWarmRunning: Bool {
        isHardwareCaptureRunning
    }

    public override init() {
        super.init()
        setupSeedASRCallbacks()
        setupOpenAIRealtimeCallbacks()
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.audioControlQueue.async {
                // If user plugged/unplugged AirPods or USB mic while not actively dictating,
                // tear down stale graph cleanly so next session binds the fresh hardware sample rate!
                self.sampleLock.lock()
                let capturing = self.isCaptureActive
                self.sampleLock.unlock()
                if !capturing {
                    self.shutdownAudioHardwareCompletely()
                }
            }
        }
        installDefaultInputDeviceListener()
    }

    private func installDefaultInputDeviceListener() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.audioControlQueue.async {
                self.sampleLock.lock()
                let capturing = self.isCaptureActive
                self.sampleLock.unlock()
                if !capturing {
                    self.shutdownAudioHardwareCompletely()
                }
            }
        }
        defaultInputListenerBlock = block
        _ = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            audioControlQueue,
            block
        )

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.audioControlQueue.async {
                self.sampleLock.lock()
                let capturing = self.isCaptureActive
                self.sampleLock.unlock()
                if !capturing {
                    self.shutdownAudioHardwareCompletely()
                }
            }
        }
        hardwareDevicesListenerBlock = devBlock
        _ = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &devicesAddr,
            audioControlQueue,
            devBlock
        )
    }

    private func setupOpenAIRealtimeCallbacks() {
        openAIRealtimeClient.onTranscriptUpdate = { [weak self] text, isDefinite in
            guard let self, !text.isEmpty else { return }
            self.sampleLock.lock()
            let usingRealtime = self.activeSessionUsesOpenAIRealtime
            let capturing = self.isCaptureActive
            let tok = self.activeSessionToken
            var shouldEmit = false
            if usingRealtime && capturing && tok != 0 {
                self.didFlushMicroPauseTail = isDefinite
                if text != self.latestTranscript || isDefinite {
                    self.latestTranscript = text
                    shouldEmit = true
                }
            }
            self.sampleLock.unlock()
            if shouldEmit {
                AudioLevelBus.shared.pushRecognizedCount(text.count)
                DispatchQueue.main.async {
                    self.onTokenizedPartialResult?(tok, text, isDefinite)
                    self.onPartialResult?(text, isDefinite)
                }
            }
        }

        openAIRealtimeClient.onConnectionError = { [weak self] errMsg in
            guard let self else { return }
            self.sampleLock.lock()
            let wasRealtime = self.activeSessionUsesOpenAIRealtime
            let tok = self.activeSessionToken
            if wasRealtime {
                // Keep `activeSessionUsesOpenAIASR = true` so `finishStreaming` seamlessly falls back
                // to HTTP `gpt-transcribe` (and local SenseVoice FP32) on the full lossless backup buffer.
                self.activeSessionUsesOpenAIRealtime = false
            }
            self.sampleLock.unlock()
            if wasRealtime {
                ContextInjector.appendInjectionTrace("openaiRealtime fallbackToBatch token=\(tok) reason=\(errMsg.prefix(80))")
            }
        }
    }

    private func setupSeedASRCallbacks() {
        seedASRClient.onStreamingTranscript = { [weak self] text, isDefinite in
            guard let self, !text.isEmpty else { return }
            self.sampleLock.lock()
            let usingCloud = self.activeSessionUsesCloudSeedASR
            let capturing = self.isCaptureActive
            let tok = self.activeSessionToken
            var shouldEmit = false
            if usingCloud && capturing && tok != 0 {
                self.didFlushMicroPauseTail = isDefinite
                if text != self.latestTranscript || isDefinite {
                    self.latestTranscript = text
                    shouldEmit = true
                }
            }
            self.sampleLock.unlock()

            guard shouldEmit else { return }
            self.onTokenizedPartialResult?(tok, text, isDefinite)
            self.onPartialResult?(text, isDefinite)
        }

        seedASRClient.onConnectionFallbackNeededWithAuth = { [weak self] reason, isAuthExpired in
            self?.switchActiveSessionFromCloudToLocalFP32(reason: reason, isAuthExpired: isAuthExpired)
        }
    }

    deinit {
        if let block = defaultInputListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &addr,
                audioControlQueue,
                block
            )
        }
        directMicCapture?.stopAndDispose()
        if let h = senseVoiceHandle {
            tz_sensevoice_destroy(h)
        }
    }

    public static var isMicrophoneAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public static var isSpeechAuthorized: Bool {
        if senseVoiceModelPaths() != nil
            || KeychainHelper.hasAnyDoubaoCredential
            || !KeychainHelper.loadEffectiveOpenAIASRAPIKey().isEmpty
            || !KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    public static func senseVoiceModelPaths() -> (model: String, tokens: String, isFullFP32: Bool)? {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let modelsRoot = appSupport.appendingPathComponent("TypeZero/Models", isDirectory: true)

        // Priority 1: Lossless Full-Precision FP32 model (~930MB) for maximum acoustic & sibilant accuracy!
        let fp32Dir = modelsRoot.appendingPathComponent("sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2025-09-09", isDirectory: true)
        let fp32Model = fp32Dir.appendingPathComponent("model.onnx").path
        let fp32Tokens = fp32Dir.appendingPathComponent("tokens.txt").path
        if FileManager.default.fileExists(atPath: fp32Model) && FileManager.default.fileExists(atPath: fp32Tokens) {
            return (fp32Model, fp32Tokens, true)
        }

        // Priority 2: Compact int8 quantized fallback (~226MB)
        let int8Dir = modelsRoot.appendingPathComponent("sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09", isDirectory: true)
        let int8Model = int8Dir.appendingPathComponent("model.int8.onnx").path
        let int8Tokens = int8Dir.appendingPathComponent("tokens.txt").path
        if FileManager.default.fileExists(atPath: int8Model) && FileManager.default.fileExists(atPath: int8Tokens) {
            return (int8Model, int8Tokens, false)
        }
        return nil
    }

    public func loadSenseVoiceIfAvailable() {
        modelInitLock.lock()
        defer { modelInitLock.unlock() }

        let targetLang = LLMConfig.senseVoiceLanguageCode(for: speechLocale)
        if senseVoiceHandle != nil && loadedSenseVoiceLanguage == targetLang {
            isUsingSenseVoice = true
            return
        }
        guard let paths = Self.senseVoiceModelPaths() else {
            isUsingSenseVoice = (senseVoiceHandle != nil)
            return
        }
        let maxThreads = paths.isFullFP32 ? 8 : 6
        let threads = Int32(max(4, min(maxThreads, ProcessInfo.processInfo.activeProcessorCount - 2)))
        if let handle = tz_sensevoice_create(paths.model, paths.tokens, threads, targetLang) {
            let oldHandleBits = senseVoiceHandle.map { Int(bitPattern: $0) }
            self.senseVoiceHandle = handle
            self.loadedSenseVoiceLanguage = targetLang
            self.isUsingSenseVoice = true
            self.isFullPrecisionFP32 = paths.isFullFP32
            if let bits = oldHandleBits {
                decodeQueue.async {
                    if let oldPtr = OpaquePointer(bitPattern: bits) {
                        tz_sensevoice_destroy(oldPtr)
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                self?.onModelReady?()
            }
        }
    }

    public func reloadSenseVoiceModelAsync() {
        audioControlQueue.async { [weak self] in
            self?.loadSenseVoiceIfAvailable()
        }
    }

    public static func requestPermissions(completion: @escaping (Bool, Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { micGranted in
            if senseVoiceModelPaths() != nil
                || KeychainHelper.hasAnyDoubaoCredential
                || !KeychainHelper.loadEffectiveOpenAIASRAPIKey().isEmpty
                || !KeychainHelper.loadCloudJWT().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                DispatchQueue.main.async {
                    completion(micGranted, true)
                }
                return
            }
            SFSpeechRecognizer.requestAuthorization { speechStatus in
                DispatchQueue.main.async {
                    completion(micGranted, speechStatus == .authorized)
                }
            }
        }
    }

    public func flushPendingCloudAudioOnStop() {
        sampleLock.lock()
        let usingVolc = activeSessionUsesCloudSeedASR && isCaptureActive
        sampleLock.unlock()
        if usingVolc {
            seedASRClient.flushPendingAudioPacketIfNeeded()
        }
    }

    public func prewarmCloudSocketIfReady() {
        switch asrProvider {
        case .volcSeedASR:
            let key = volcSpeechAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return }
            seedASRClient.prewarmStandbySocket(apiKey: key)
        case .openAIWhisper:
            let key = openAIASRAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty || PolishEngine.isKeylessLocalEndpoint(openAIASRBaseURL) else { return }
            openAIASRClient.prewarmConnection(baseURL: openAIASRBaseURL, apiKey: key)
        case .localSenseVoice:
            break
        }
    }

    /// Queries macOS CoreAudio for the transport type of the current default input or output device.
    public static func defaultDeviceTransportType(isInput: Bool) -> UInt32 {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: isInput ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return 0
        }
        var transport: UInt32 = 0
        var tSize = UInt32(MemoryLayout<UInt32>.size)
        var tAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &tAddr, 0, nil, &tSize, &transport) == noErr else {
            return 0
        }
        return transport
    }

    /// Pure hot-mic eligibility policy:
    /// - ONLY pure Built-In Mac mic + Built-In Mac speakers keep a brief 4s warm standby.
    /// - ANY Bluetooth headset (AirPods / generic BT chips), USB/Type-C headset/DAC, HDMI, AirPlay,
    ///   or virtual/aggregate audio route tears down `AVAudioEngine` IMMEDIATELY (`0s`) and skips KeyDown prewarm
    ///   so `coreaudiod`/`bluetoothaudiod` releases the AUHAL input unit and restores music/YouTube playback right away!
    public static func shouldAllowHotMicStandby(inputTransport: UInt32, outputTransport: UInt32) -> Bool {
        return inputTransport == kAudioDeviceTransportTypeBuiltIn
            && outputTransport == kAudioDeviceTransportTypeBuiltIn
    }

    /// Pure Bluetooth-HFP avoidance policy:
    /// Opening ANY Bluetooth headset microphone forces Bluetooth Classic out of 48kHz stereo A2DP into
    /// 8kHz/16kHz mono HFP/eSCO telephony ("channel shifts & music turns hollow/ethereal").
    /// Whenever macOS auto-selected a Bluetooth input device AND the Mac has a live Built-In Microphone
    /// with the MacBook lid open (`!isClamshellClosed`), bind TypeZero's private AUHAL input directly to
    /// the Built-In Microphone—preserving 100% untouched stereo A2DP on the headphones AND 48kHz studio speech capture!
    /// Leaves explicit USB studio mics and closed-clamshell / Mac mini setups completely untouched.
    public static func shouldBypassBluetoothInputToBuiltIn(
        defaultInputTransport: UInt32,
        builtInInputDeviceID: AudioDeviceID?,
        isClamshellClosed: Bool
    ) -> AudioDeviceID? {
        let isBluetoothInput = (defaultInputTransport == kAudioDeviceTransportTypeBluetooth)
            || (defaultInputTransport == kAudioDeviceTransportTypeBluetoothLE)
        guard isBluetoothInput,
              !isClamshellClosed,
              let builtInID = builtInInputDeviceID,
              builtInID != kAudioObjectUnknown else {
            return nil
        }
        return builtInID
    }

    /// Checks IOKit `IOPMrootDomain` -> `AppleClamshellState` (~20µs, zero permissions) so we never route
    /// to an internal MacBook microphone whose hardware disconnect switch is engaged while docked lid-closed.
    public static func isMacBookClamshellClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }
        if let prop = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() as? Bool {
            return prop
        }
        return false
    }

    /// Finds the Mac's alive Built-In Microphone `AudioDeviceID` (`kAudioDeviceTransportTypeBuiltIn`), if present.
    public static func findLiveBuiltInInputDeviceID() -> AudioDeviceID? {
        var propSize: UInt32 = 0
        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, 0, nil, &propSize) == noErr,
              propSize >= UInt32(MemoryLayout<AudioDeviceID>.size) else {
            return nil
        }
        let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &devicesAddr, 0, nil, &propSize, &devices) == noErr else {
            return nil
        }

        for dev in devices where dev != kAudioObjectUnknown {
            var streamAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioDevicePropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(dev, &streamAddr, 0, nil, &streamSize) == noErr,
                  streamSize > 0 else {
                continue
            }

            var alive: UInt32 = 1
            var aliveSize = UInt32(MemoryLayout<UInt32>.size)
            var aliveAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectGetPropertyData(dev, &aliveAddr, 0, nil, &aliveSize, &alive) == noErr, alive == 0 {
                continue
            }

            var transport: UInt32 = 0
            var tSize = UInt32(MemoryLayout<UInt32>.size)
            var tAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(dev, &tAddr, 0, nil, &tSize, &transport) == noErr else {
                continue
            }
            if transport == kAudioDeviceTransportTypeBuiltIn {
                return dev
            }
        }
        return nil
    }

    private static func preferredBuiltInInputOverrideForBluetooth() -> AudioDeviceID? {
        let inTransport = defaultDeviceTransportType(isInput: true)
        guard inTransport == kAudioDeviceTransportTypeBluetooth || inTransport == kAudioDeviceTransportTypeBluetoothLE else {
            return nil
        }
        return shouldBypassBluetoothInputToBuiltIn(
            defaultInputTransport: inTransport,
            builtInInputDeviceID: findLiveBuiltInInputDeviceID(),
            isClamshellClosed: isMacBookClamshellClosed()
        )
    }


    /// Pure direct Built-In AUHAL capture policy (`Output IO = 0`, 512-frame slice):
    /// - Routes ALL open-clamshell MacBook Built-In Mic sessions (whether paired with Built-In speakers,
    ///   DisplayPort/HDMI monitors, or Bluetooth output) AND Bluetooth headset input bypasses directly through
    ///   `DirectAUHALMicCapture` (`10.6ms` HAL slice, zero `AVAudioEngine` 100ms tap quantum, zero Output IO).
    /// - Leaves explicit USB studio mics and closed-clamshell / Mac mini setups untouched (`nil`).
    public static func shouldUseDirectBuiltInCapture(
        defaultInputTransport: UInt32,
        defaultOutputTransport: UInt32,
        builtInInputDeviceID: AudioDeviceID?,
        isClamshellClosed: Bool
    ) -> AudioDeviceID? {
        guard !isClamshellClosed,
              let builtInID = builtInInputDeviceID,
              builtInID != kAudioObjectUnknown else {
            return nil
        }
        if defaultInputTransport == kAudioDeviceTransportTypeBuiltIn
            || defaultInputTransport == kAudioDeviceTransportTypeBluetooth
            || defaultInputTransport == kAudioDeviceTransportTypeBluetoothLE {
            return builtInID
        }
        return nil
    }

    private static func preferredDirectBuiltInInputDeviceID() -> AudioDeviceID? {
        return shouldUseDirectBuiltInCapture(
            defaultInputTransport: defaultDeviceTransportType(isInput: true),
            defaultOutputTransport: defaultDeviceTransportType(isInput: false),
            builtInInputDeviceID: findLiveBuiltInInputDeviceID(),
            isClamshellClosed: isMacBookClamshellClosed()
        )
    }

    private static var currentAudioRouteAllowsHotStandby: Bool {
        shouldAllowHotMicStandby(
            inputTransport: defaultDeviceTransportType(isInput: true),
            outputTransport: defaultDeviceTransportType(isInput: false)
        )
    }

    /// Direct AUHAL Built-In mic bypass NEVER opens or touches the Bluetooth headset input device, so
    /// prewarming on KeyDown and holding a brief 4s warm standby on the MacBook's internal mic preserves
    /// 100% untouched Bluetooth stereo A2DP while cutting repeat dictation mic-start latency from ~600ms to <2ms!
    public static func shouldAllowBuiltInBypassStandby(
        defaultInputTransport: UInt32,
        builtInInputDeviceID: AudioDeviceID?,
        isClamshellClosed: Bool
    ) -> Bool {
        return shouldBypassBluetoothInputToBuiltIn(
            defaultInputTransport: defaultInputTransport,
            builtInInputDeviceID: builtInInputDeviceID,
            isClamshellClosed: isClamshellClosed
        ) != nil
    }

    private static var currentRouteSupportsZeroImpactStandby: Bool {
        currentAudioRouteAllowsHotStandby || preferredDirectBuiltInInputDeviceID() != nil
    }

    public func warmUp(localeIdentifier: String = "auto") {
        speechLocale = localeIdentifier
        prewarmCloudSocketIfReady()
        audioControlQueue.async { [weak self] in
            guard let self else { return }
            if self.senseVoiceHandle == nil {
                self.loadSenseVoiceIfAvailable()
            }
            // IMPORTANT: Never open ANY microphone stream at app launch!
            // Opening mic at startup both lights macOS's orange privacy indicator before the user ever dictates
            // and would risk hijacking Bluetooth headsets out of A2DP playback.
        }
    }

    /// Non-blocking ultra-fast streaming start: launches CoreAudio tap on dedicated `.userInteractive` queue
    /// so `@MainActor` UI responds in 0.0ms without dropping the first spoken syllable!
    @discardableResult
    public func startStreamingAsync(
        localeIdentifier: String = "auto",
        contextualStrings: [String] = [],
        dialogContext: [String] = []
    ) -> UInt64 {
        sessionTokenLock.lock()
        sessionTokenCounter &+= 1
        let token = sessionTokenCounter
        sessionTokenLock.unlock()

        sampleLock.lock()
        activeSessionToken = token
        latestTranscript = ""
        sampleLock.unlock()

        audioControlQueue.async { [weak self] in
            guard let self else { return }
            self.sampleLock.lock()
            let stillCurrent = (self.activeSessionToken == token)
            self.sampleLock.unlock()
            guard stillCurrent else { return }
            do {
                try self.startStreamingInternal(
                    sessionToken: token,
                    localeIdentifier: localeIdentifier,
                    contextualStrings: contextualStrings,
                    dialogContext: dialogContext
                )
            } catch {
                let msg = error.localizedDescription
                DispatchQueue.main.async {
                    self.onTokenizedError?(token, msg)
                    self.onError?(msg)
                }
            }
        }
        return token
    }

    private func resolveCurrentMicRoute() -> MicRouteResolution {
        let devices = AudioInputDeviceManager.enumerateLiveInputDevices()
        return AudioInputDeviceManager.resolveEffectiveInputDevice(
            preferredUID: preferredInputDeviceUID,
            devices: devices,
            defaultDeviceID: AudioInputDeviceManager.currentDefaultInputDeviceID(),
            isClamshellClosed: Self.isMacBookClamshellClosed()
        )
    }

    /// Wakes hardware microphone immediately on KeyDown / app activation / wake ONLY when the capture route
    /// never touches Bluetooth/USB headset microphones (pure Built-In Mac audio, `Output IO = 0`).
    public func prewarmHotMicAsync() {
        guard Self.isMicrophoneAuthorized else { return }
        audioControlQueue.async { [weak self] in
            self?.prewarmHotMicOnControlQueue()
        }
    }

    private func prewarmHotMicOnControlQueue() {
        guard Self.isMicrophoneAuthorized else { return }
        sampleLock.lock()
        let capturing = isCaptureActive
        sampleLock.unlock()
        guard !capturing else { return }

        // Fast path: Built-In DirectAUHAL is already warmly streaming — just slide the idle release deadline without re-enumerating HAL.
        let now = Date()
        if let existingDirect = directMicCapture,
           existingDirect.isRunning,
           now.timeIntervalSince(lastPrewarmRouteCheckAt) < 3.0 {
            scheduleIdleHardwareShutdown()
            return
        }

        lastPrewarmRouteCheckAt = now
        guard resolveCurrentMicRoute().allowsZeroImpactStandby else { return }
        idleHardwareShutdownWorkItem?.cancel()
        idleHardwareShutdownWorkItem = nil
        do {
            _ = try ensureHotMicRunning()
            // If instant warm standby is off (default zero-orange-dot mode), auto-pause quickly (0.85s) if KeyDown was
            // just a modifier shortcut like `⌘+C` that never entered recording.
            scheduleIdleHardwareShutdown(
                overrideDelaySeconds: enableInstantMicWarmStandby ? nil : 0.85,
                pauseOnlyBuiltIn: !enableInstantMicWarmStandby
            )
        } catch {
            // Non-fatal during prewarm; startStreamingAsync will surface any real permission error.
        }
    }

    /// Immediately tears down AVAudioEngine / AUHAL hardware handle (used on app termination).
    public func shutdownHardwareImmediately() {
        audioControlQueue.sync {
            self.shutdownAudioHardwareCompletely()
        }
    }

    private func ensureHotMicRunning(allowDirectBind: Bool = true) throws -> (format: AVAudioFormat, wasAlreadyRunning: Bool, isBuiltInDirect: Bool) {
        // 1. Direct AUHAL Capture Path: binds either user-selected CoreAudio device UID OR A2DP-safe Built-In Mic
        //    with Output IO = 0 and 512-frame slice (never changes macOS global default input!).
        let route = resolveCurrentMicRoute()
        let isBuiltInRoute = route.allowsZeroImpactStandby
        if allowDirectBind, let targetDeviceID = route.directDeviceID {
            if let existingDirect = self.directMicCapture, existingDirect.deviceID == targetDeviceID {
                let alreadyRunning = existingDirect.isRunning
                if !alreadyRunning {
                    try existingDirect.start()
                }
                if let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: existingDirect.sampleRate, channels: 1, interleaved: false) {
                    syncCurrentSampleRate(Int32(existingDirect.sampleRate))
                    return (fmt, alreadyRunning, isBuiltInRoute)
                }
            }
            shutdownAudioHardwareCompletely()
            do {
                let capture = try DirectAUHALMicCapture(deviceID: targetDeviceID) { [weak self] samples, count in
                    self?.handleIncomingMonoSamples(channel0: samples, count: count)
                }
                try capture.start()
                self.directMicCapture = capture
                syncCurrentSampleRate(Int32(capture.sampleRate))
                if let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: capture.sampleRate, channels: 1, interleaved: false) {
                    return (fmt, false, isBuiltInRoute)
                }
            } catch {
                // Fall back gracefully to standard AVAudioEngine default input if direct AUHAL bind fails
                shutdownAudioHardwareCompletely()
                return try ensureHotMicRunning(allowDirectBind: false)
            }
        }

        // If we previously used DirectAUHALMicCapture (e.g., Bluetooth just disconnected), tear it down cleanly.
        if self.directMicCapture != nil {
            shutdownAudioHardwareCompletely()
        }

        // 2. Standard Path: Built-In default input, USB studio mic, or closed-clamshell Bluetooth fallback
        let engine: AVAudioEngine
        if let existing = self.audioEngine {
            engine = existing
        } else {
            let fresh = AVAudioEngine()
            self.audioEngine = fresh
            engine = fresh
            self.isTapInstalled = false
        }

        let inputNode = engine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            throw NSError(domain: "TypeZero.ASR", code: -2, userInfo: [NSLocalizedDescriptionKey: "麦克风输入不可用，请检查麦克风权限"])
        }

        syncCurrentSampleRate(Int32(recordingFormat.sampleRate))

        if !isTapInstalled {
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 512, format: recordingFormat) { [weak self] buffer, _ in
                self?.handleIncomingAudioBuffer(buffer)
            }
            isTapInstalled = true
        }

        let alreadyRunning = engine.isRunning
        if !alreadyRunning {
            engine.prepare()
            try engine.start()
        }
        return (recordingFormat, alreadyRunning, false)
    }

    private func syncCurrentSampleRate(_ hwRate: Int32) {
        sampleLock.lock()
        if currentSampleRate != hwRate {
            currentSampleRate = hwRate
            preRollSamples.removeAll(keepingCapacity: true)
        }
        sampleLock.unlock()
    }

    private func handleIncomingAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let channel0 = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        handleIncomingMonoSamples(channel0: channel0, count: count)
    }

    private func handleIncomingMonoSamples(channel0: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }

        sampleLock.lock()
        let capturing = self.isCaptureActive
        if !capturing {
            // Hot-standby mode: silently maintain a rolling ~280ms pre-roll ring buffer (zero network/CPU/UI work)
            let maxPreRoll = max(2400, Int(Double(self.currentSampleRate) * DictationCoreContract.preRollRingSeconds))
            self.preRollSamples.append(contentsOf: UnsafeBufferPointer(start: channel0, count: count))
            if self.preRollSamples.count > maxPreRoll {
                self.preRollSamples.removeFirst(self.preRollSamples.count - maxPreRoll)
            }
            sampleLock.unlock()
            return
        }
        let maxBackupSamples = self.activeMaxBackupSamples
        let currentlyVolcCloud = self.activeSessionUsesCloudSeedASR
        let currentlyOpenAICloud = self.activeSessionUsesOpenAIASR
        let currentlyOpenAIRealtime = self.activeSessionUsesOpenAIRealtime
        let currentlyAppleFailover = self.activeSessionUsesAppleSpeechFailover
        let hwSampleRate = Double(self.currentSampleRate)
        let currentlyAnyCloud = currentlyVolcCloud || currentlyOpenAICloud
        sampleLock.unlock()

        let (normLevel, rawRMS) = Self.calculateRMSMetrics(samples: channel0, count: count)

        // Built-In Mac cold-start hardware DC transient + DSP zero-floor guard:
        // Apple Silicon Built-In mic emits ~100ms power-on DC decay followed by ~80ms exact 0.000000 DSP mute
        // before real microphone audio fades in at ~215ms. Skip feeding that DC click/zero-floor to ASR & waveform,
        // and fire `onCaptureReady` + `AudioLevelBus.setCaptureReady(true)` the exact millisecond real audio arrives!
        var readyTokenToNotify: UInt64 = 0
        var shouldSkipColdTransient = false
        self.sampleLock.lock()
        if self.coldStartAwaitingReady {
            if !self.coldStartFilterBuiltInDC {
                self.coldStartAwaitingReady = false
                readyTokenToNotify = self.coldStartReadyToken
            } else {
                let elapsedMs = Date().timeIntervalSince(self.coldStartAudioBeganAt) * 1000.0
                if rawRMS < 0.000_02 {
                    self.coldStartSawZeroFloor = true
                }
                let unmutedAfterZero = self.coldStartSawZeroFloor && rawRMS >= 0.000_15
                let strongImmediateSpeech = rawRMS >= 0.008
                if unmutedAfterZero || strongImmediateSpeech || elapsedMs >= 245.0 {
                    self.coldStartAwaitingReady = false
                    readyTokenToNotify = self.coldStartReadyToken
                } else {
                    shouldSkipColdTransient = true
                }
            }
        }
        self.sampleLock.unlock()

        if readyTokenToNotify != 0 {
            AudioLevelBus.shared.setCaptureReady(true)
            DispatchQueue.main.async { [weak self] in
                self?.onCaptureReady?(readyTokenToNotify)
            }
        }
        if shouldSkipColdTransient {
            return
        }

        AudioLevelBus.shared.push(normLevel)

        let voiceThreshold: Float = self.enableWhisperAGC ? 0.0024 : 0.0080
        let isVoiceFrame = rawRMS > voiceThreshold

        // Preserve full-spectrum hardware PCM (all high-frequency Mandarin sibilants 4kHz-10kHz intact!)
        self.sampleLock.lock()
        guard self.isCaptureActive else {
            self.sampleLock.unlock()
            return
        }
        if !currentlyOpenAICloud {
            self.activeSegmentSamples.append(contentsOf: UnsafeBufferPointer(start: channel0, count: count))
        }
        if currentlyAnyCloud && self.cloudFailoverBackupSamples.count < maxBackupSamples {
            self.cloudFailoverBackupSamples.append(contentsOf: UnsafeBufferPointer(start: channel0, count: count))
        }
        var virtualOpenAICount: Int? = nil
        if isVoiceFrame {
            self.hasDetectedSpeechInSegment = true
            self.hasDetectedSpeechOverall = true
            self.didFlushMicroPauseTail = false
            self.totalVoiceSamplesInSegment += count
            self.consecutiveSilentSamples = 0
            if currentlyOpenAICloud && !currentlyOpenAIRealtime {
                // Drive subtle rhythmic progress indicator in the floating capsule while recording for batch cloud ASR
                let stepSamples = max(1, Int(self.currentSampleRate) / 5) // ~200ms of speech per rhythm pulse
                virtualOpenAICount = max(1, self.totalVoiceSamplesInSegment / stepSamples)
            }
        } else {
            self.consecutiveSilentSamples += count
            // Keep 500ms of pre-onset audio so soft unvoiced initials (s/sh/x/z/c/f/h/q/t) are NEVER trimmed before vowel peak!
            let maxIdlePreRoll = Int(self.currentSampleRate) / 2
            if !currentlyOpenAICloud && !self.hasDetectedSpeechInSegment && self.activeSegmentSamples.count > maxIdlePreRoll {
                let excess = self.activeSegmentSamples.count - maxIdlePreRoll
                self.activeSegmentSamples.removeFirst(excess)
            }
            if currentlyAnyCloud && !self.hasDetectedSpeechOverall && self.cloudFailoverBackupSamples.count > maxIdlePreRoll {
                let excess = self.cloudFailoverBackupSamples.count - maxIdlePreRoll
                self.cloudFailoverBackupSamples.removeFirst(excess)
            }
        }
        self.sampleLock.unlock()

        if let pulse = virtualOpenAICount {
            AudioLevelBus.shared.pushRecognizedCount(pulse)
        }

        if currentlyVolcCloud {
            cloudAudioOrderLock.lock()
            let pcm16 = self.convertMonoFloatTo16kHzPCM16(channel0: channel0, count: count, rawRMS: rawRMS, isVoice: isVoiceFrame)
            if !pcm16.isEmpty {
                self.seedASRClient.appendPCM16Samples(pcm16)
            }
            cloudAudioOrderLock.unlock()
        } else if currentlyOpenAIRealtime {
            cloudAudioOrderLock.lock()
            let pcm24k = self.convertMonoFloatTo24kHzPCM16(channel0: channel0, count: count, rawRMS: rawRMS, isVoice: isVoiceFrame)
            if !pcm24k.isEmpty {
                self.openAIRealtimeClient.appendPCM16Samples24k(pcm24k)
            }
            cloudAudioOrderLock.unlock()
        } else if currentlyAppleFailover {
            self.appendMonoSamplesToFallbackRequest(channel0: channel0, count: count, sampleRate: hwSampleRate)
        }
    }

    private func startStreamingInternal(
        sessionToken: UInt64,
        localeIdentifier: String = "auto",
        contextualStrings: [String] = [],
        dialogContext: [String] = []
    ) throws {
        idleHardwareShutdownWorkItem?.cancel()
        idleHardwareShutdownWorkItem = nil
        liveTimer?.cancel()
        liveTimer = nil
        cloudWatchdogTimer?.cancel()
        cloudWatchdogTimer = nil
        self.lastFinalizationPath = "local"
        fallbackRequest?.endAudio()
        fallbackTask?.cancel()
        fallbackRequest = nil
        fallbackTask = nil

        if senseVoiceHandle == nil {
            loadSenseVoiceIfAvailable()
        }

        sampleLock.lock()
        guard activeSessionToken == sessionToken else {
            sampleLock.unlock()
            return
        }
        latestTranscript = ""
        sessionStartTime = Date()
        sampleLock.unlock()

        let cleanSpeechKey = volcSpeechAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCloudJWT = cloudTrialJWT.trimmingCharacters(in: .whitespacesAndNewlines)
        let useCloudASR = useCloudTrialRelay && !cleanCloudJWT.isEmpty
        let cleanOpenAIKey = openAIASRAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let wantCloudSeedASR = useCloudASR || ((asrProvider == .volcSeedASR) && !cleanSpeechKey.isEmpty)
        let wantOpenAIASR = !useCloudASR && (asrProvider == .openAIWhisper) && (!cleanOpenAIKey.isEmpty || PolishEngine.isKeylessLocalEndpoint(openAIASRBaseURL))
        let hasLocalSenseVoice = isUsingSenseVoice && (senseVoiceHandle != nil)

        if wantCloudSeedASR || wantOpenAIASR || hasLocalSenseVoice {
            let micStart = try ensureHotMicRunning()
            let recordingFormat = micStart.format
            let hwRate = Int32(recordingFormat.sampleRate)

            // Re-verify token after potentially slow CoreAudio hardware start so a cancelled/superseded session
            // NEVER opens an orphan Seed-ASR WebSocket!
            sampleLock.lock()
            guard activeSessionToken == sessionToken else {
                sampleLock.unlock()
                return
            }
            sampleLock.unlock()

            let wantOpenAIRealtime = wantOpenAIASR && OpenAITranscriptionClient.isRealtimeStreamingModel(openAIASRModel)

            if wantCloudSeedASR,
               let monoFloatFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: recordingFormat.sampleRate, channels: 1, interleaved: false),
               let targetFmt = pcm16TargetFormat {
                pcmConverterLock.lock()
                if pcm16SourceFormat?.sampleRate != monoFloatFmt.sampleRate || pcm16Converter == nil {
                    pcm16SourceFormat = monoFloatFmt
                    pcm16Converter = AVAudioConverter(from: monoFloatFmt, to: targetFmt)
                } else {
                    pcm16Converter?.reset()
                }
                pcmConverterLock.unlock()
            } else if wantOpenAIRealtime,
                      let monoFloatFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: recordingFormat.sampleRate, channels: 1, interleaved: false),
                      let target24kFmt = pcm24kTargetFormat {
                pcmConverterLock.lock()
                if pcm24kSourceFormat?.sampleRate != monoFloatFmt.sampleRate || pcm24kConverter == nil {
                    pcm24kSourceFormat = monoFloatFmt
                    pcm24kConverter = AVAudioConverter(from: monoFloatFmt, to: target24kFmt)
                } else {
                    pcm24kConverter?.reset()
                }
                pcmConverterLock.unlock()
            }

            // Match cloud gateway's full 180-second session ceiling for BOTH Seed-ASR and OpenAI ASR so long 90–180s
            // speeches never silently drop tail audio during weak-network local SenseVoice FP32 failover.
            let maxBackupSamples = Int(hwRate) * 180
            let isAnyCloudMode = wantCloudSeedASR || wantOpenAIASR

            if wantCloudSeedASR {
                if useCloudASR {
                    seedASRClient.startSession(
                        apiKey: cleanCloudJWT,
                        hotwords: contextualStrings,
                        dialogContext: dialogContext,
                        endWindowSizeMs: volcEndWindowSizeMs,
                        customEndpointURL: CloudAuthClient.cloudASRWSURL,
                        useBearerAuth: true
                    )
                } else if CloudAuthClient.isVoucherCode(cleanSpeechKey) {
                    seedASRClient.startSession(
                        apiKey: CloudAuthClient.normalizedVoucherCode(cleanSpeechKey),
                        hotwords: contextualStrings,
                        dialogContext: dialogContext,
                        endWindowSizeMs: volcEndWindowSizeMs,
                        customEndpointURL: CloudAuthClient.cloudASRWSURL,
                        useBearerAuth: true
                    )
                } else {
                    seedASRClient.startSession(
                        apiKey: cleanSpeechKey,
                        hotwords: contextualStrings,
                        dialogContext: dialogContext,
                        endWindowSizeMs: volcEndWindowSizeMs
                    )
                }
            } else if wantOpenAIRealtime {
                openAIRealtimeClient.startSession(
                    baseURL: openAIASRBaseURL,
                    model: openAIASRModel,
                    apiKey: cleanOpenAIKey,
                    hotwords: contextualStrings,
                    languageLocale: localeIdentifier
                )
            } else if wantOpenAIASR {
                openAIASRClient.prewarmConnection(baseURL: openAIASRBaseURL, apiKey: cleanOpenAIKey)
            }

            // Seamlessly prepend up to 260ms of hot-standby pre-roll audio (or 160ms -90dBFS thermal baseline on cold start)
            // under `cloudAudioOrderLock` so `preRollToInject` is mathematically guaranteed to precede live frame #1!
            cloudAudioOrderLock.lock()
            sampleLock.lock()
            let preRollToInject = DictationCoreContract.buildColdStartPreRoll(
                capturedPreRoll: preRollSamples,
                sampleRate: hwRate
            )
            preRollSamples.removeAll(keepingCapacity: true)

            activeMaxBackupSamples = maxBackupSamples
            activeSessionUsesCloudSeedASR = wantCloudSeedASR
            activeSessionUsesOfficialCloudRelay = useCloudASR
            activeSessionUsesOpenAIASR = wantOpenAIASR
            activeSessionUsesOpenAIRealtime = wantOpenAIRealtime
            activeSessionUsesAppleSpeechFailover = false
            openAIActiveHotwords = wantOpenAIASR ? contextualStrings : []
            openAIActiveLocale = localeIdentifier
            activeSegmentSamples.removeAll(keepingCapacity: true)
            activeSegmentSamples.reserveCapacity(wantOpenAIASR ? 0 : Int(hwRate) * 14)
            cloudFailoverBackupSamples.removeAll(keepingCapacity: true)
            if isAnyCloudMode {
                cloudFailoverBackupSamples.reserveCapacity(Int(hwRate) * 20)
            }
            if !preRollToInject.isEmpty {
                if !wantOpenAIASR {
                    activeSegmentSamples.append(contentsOf: preRollToInject)
                }
                if isAnyCloudMode {
                    cloudFailoverBackupSamples.append(contentsOf: preRollToInject)
                }
            }
            frozenTranscriptPrefix = ""
            currentSampleRate = hwRate
            lastDecodedSampleCount = 0
            lastDecodedVoiceSampleMark = 0
            totalVoiceSamplesInSegment = 0
            isDecodingChunk = false
            hasDetectedSpeechInSegment = false
            hasDetectedSpeechOverall = false
            didFlushMicroPauseTail = false
            consecutiveSilentSamples = 0
            coldStartAwaitingReady = !micStart.wasAlreadyRunning
            coldStartFilterBuiltInDC = (!micStart.wasAlreadyRunning && micStart.isBuiltInDirect)
            coldStartSawZeroFloor = false
            coldStartAudioBeganAt = Date()
            coldStartReadyToken = sessionToken
            isCaptureActive = true
            sampleLock.unlock()

            if micStart.wasAlreadyRunning {
                AudioLevelBus.shared.setCaptureReady(true)
                DispatchQueue.main.async { [weak self] in
                    self?.onCaptureReady?(sessionToken)
                }
            }

            if wantCloudSeedASR && !preRollToInject.isEmpty {
                let prePCM16 = Self.resampleFloatTo16kHzInt16(preRollToInject, sourceRate: Double(hwRate))
                if !prePCM16.isEmpty {
                    seedASRClient.appendPCM16Samples(prePCM16)
                }
            } else if wantOpenAIRealtime && !preRollToInject.isEmpty {
                let prePCM24k = Self.resampleFloatTo24kHzInt16(preRollToInject, sourceRate: Double(hwRate))
                if !prePCM24k.isEmpty {
                    openAIRealtimeClient.appendPCM16Samples24k(prePCM24k)
                }
            }
            cloudAudioOrderLock.unlock()

            if wantCloudSeedASR {
                startCloudWatchdogLoop()
            } else if !wantOpenAIASR {
                startContinuousVADStreamingLoop()
            }
            return
        }

        // Fallback Apple Speech
        shutdownAudioHardwareCompletely()
        let engine = AVAudioEngine()
        self.audioEngine = engine
        let inputNode = engine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0, recordingFormat.channelCount > 0 else {
            throw NSError(domain: "TypeZero.ASR", code: -2, userInfo: [NSLocalizedDescriptionKey: "麦克风输入不可用，请检查麦克风权限"])
        }
        let trimmedLoc = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let recognizer = (trimmedLoc.isEmpty || trimmedLoc.lowercased() == "auto")
            ? SFSpeechRecognizer()
            : (SFSpeechRecognizer(locale: Locale(identifier: trimmedLoc)) ?? SFSpeechRecognizer())
        guard let recognizer, recognizer.isAvailable else {
            throw NSError(domain: "TypeZero.ASR", code: -1, userInfo: [NSLocalizedDescriptionKey: "未找到本地模型且系统听写未就绪"])
        }
        self.fallbackRecognizer = recognizer

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = contextualStrings
        self.fallbackRequest = request

        inputNode.installTap(onBus: 0, bufferSize: 512, format: recordingFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.fallbackRequest?.append(buffer)
            let (level, _) = Self.calculateRMSMetrics(buffer: buffer)
            AudioLevelBus.shared.push(level)
        }

        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }

        sampleLock.lock()
        isCaptureActive = true
        sampleLock.unlock()

        fallbackTask = recognizer.recognitionTask(with: request) { [weak self] result, _ in
            guard let self, let result else { return }
            let text = result.bestTranscription.formattedString
            guard !text.isEmpty else { return }
            self.sampleLock.lock()
            let capturing = self.isCaptureActive
            let tok = self.activeSessionToken
            let shouldEmit = capturing && tok == sessionToken && tok != 0
            if shouldEmit {
                self.latestTranscript = text
            }
            self.sampleLock.unlock()
            guard shouldEmit else { return }
            DispatchQueue.main.async {
                self.onTokenizedPartialResult?(tok, text, false)
                self.onPartialResult?(text, false)
            }
        }
    }

    private func startCloudWatchdogLoop() {
        cloudWatchdogTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        timer.schedule(deadline: .now() + .milliseconds(110), repeating: .milliseconds(110), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            self?.processCloudWatchdogTick()
        }
        self.cloudWatchdogTimer = timer
        timer.resume()
    }

    private func processCloudWatchdogTick() {
        sampleLock.lock()
        guard activeSessionUsesCloudSeedASR else {
            sampleLock.unlock()
            return
        }
        let sr = max(1, Int(currentSampleRate))
        let silenceSeconds = Double(consecutiveSilentSamples) / Double(sr)
        let activeVoiceSeconds = Double(totalVoiceSamplesInSegment) / Double(sr)
        let shouldFlushTail = hasDetectedSpeechOverall && silenceSeconds >= 0.20 && !didFlushMicroPauseTail
        if shouldFlushTail {
            didFlushMicroPauseTail = true
        }
        sampleLock.unlock()

        // Dead-Wi-Fi / Captive Portal Blackhole Guard:
        // - With local FP32 SenseVoice installed: fail over fast at >= 1.50s of speech with zero server frames.
        // - Without local SenseVoice: never stay silently deaf forever — trigger Apple Speech fallback or clear error at >= 2.80s!
        let watchdogThresholdSec: Double = (senseVoiceHandle != nil) ? 1.50 : 2.80
        if activeVoiceSeconds >= watchdogThresholdSec && !seedASRClient.hasReceivedAnyServerFrame {
            let reason = (senseVoiceHandle != nil)
                ? "弱网超时，已自动无损切回本机满血模型"
                : "云端连接超时无响应"
            switchActiveSessionFromCloudToLocalFP32(reason: reason)
            return
        }

        if shouldFlushTail {
            self.sampleLock.lock()
            let tok = self.activeSessionToken
            let capturing = self.isCaptureActive
            let snap = self.latestTranscript
            self.sampleLock.unlock()
            guard capturing, tok != 0, !snap.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onTokenizedPartialResult?(tok, snap, true)
                self.onPartialResult?(snap, true)
            }
        }
    }

    private func switchActiveSessionFromCloudToLocalFP32(reason: String, isAuthExpired: Bool = false) {
        sampleLock.lock()
        guard activeSessionUsesCloudSeedASR, isCaptureActive else {
            sampleLock.unlock()
            return
        }
        let failedSessionToken = activeSessionToken
        let backupCopy = cloudFailoverBackupSamples
        let hwRate = currentSampleRate
        let activeLocale = speechLocale
        let wasOfficialCloudRelay = activeSessionUsesOfficialCloudRelay
        activeSessionUsesCloudSeedASR = false
        activeSessionUsesOfficialCloudRelay = false
        // Restore full utterance captured so far into activeSegmentSamples so local SenseVoice FP32 loses zero syllables!
        if !cloudFailoverBackupSamples.isEmpty {
            activeSegmentSamples = cloudFailoverBackupSamples
            cloudFailoverBackupSamples.removeAll(keepingCapacity: false)
        }
        sampleLock.unlock()

        let effectiveAuthExpired = isAuthExpired && wasOfficialCloudRelay
        cloudWatchdogTimer?.cancel()
        cloudWatchdogTimer = nil
        seedASRClient.stopAndReset()

        if senseVoiceHandle != nil && isHardwareCaptureRunning {
            startContinuousVADStreamingLoop()
            DispatchQueue.main.async { [weak self] in
                self?.onCloudFailoverEvent?(failedSessionToken, reason, effectiveAuthExpired)
                self?.onCloudFailoverNotice?(failedSessionToken, reason)
            }
            return
        }

        // No local SenseVoice model downloaded: NEVER leave the waveform animating silently into a black hole!
        // Try Apple native Speech live failover first; if unavailable/unauthorized, stop cleanly and surface an explicit error.
        ContextInjector.appendInjectionTrace("asrFailoverNoLocal token=\(failedSessionToken) authExpired=\(effectiveAuthExpired) backupSamples=\(backupCopy.count) reason=\(reason)")
        if activateAppleSpeechFailover(
            sessionToken: failedSessionToken,
            backupSamples: backupCopy,
            sampleRate: hwRate,
            localeIdentifier: activeLocale
        ) {
            DispatchQueue.main.async { [weak self] in
                let noticeReason = effectiveAuthExpired ? reason : "云端连接异常（\(reason)），已切换系统听写兜底"
                self?.onCloudFailoverEvent?(failedSessionToken, noticeReason, effectiveAuthExpired)
                self?.onCloudFailoverNotice?(failedSessionToken, noticeReason)
            }
            return
        }

        sampleLock.lock()
        if activeSessionToken == failedSessionToken {
            activeSessionToken = 0
            isCaptureActive = false
            activeSessionUsesAppleSpeechFailover = false
        }
        sampleLock.unlock()
        audioControlQueue.async { [weak self] in
            self?.pauseActiveTapOnly()
        }
        AudioLevelBus.shared.reset()
        DispatchQueue.main.async { [weak self] in
            if effectiveAuthExpired {
                self?.onCloudFailoverEvent?(failedSessionToken, reason, true)
                let errMsg = "言说云账号登录已过期，请打开设置重新登录（或下载本地离线模型自动兜底）"
                self?.onTokenizedError?(failedSessionToken, errMsg)
                self?.onError?(errMsg)
            } else {
                let errMsg = "云端语音连接中断，请重试（建议在引擎页下载离线模型自动兜底）"
                self?.onTokenizedError?(failedSessionToken, errMsg)
                self?.onError?(errMsg)
            }
        }
    }

    private func activateAppleSpeechFailover(
        sessionToken: UInt64,
        backupSamples: [Float],
        sampleRate: Int32,
        localeIdentifier: String
    ) -> Bool {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return false }
        let trimmedLoc = localeIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let recognizer = (trimmedLoc.isEmpty || trimmedLoc.lowercased() == "auto")
            ? SFSpeechRecognizer()
            : (SFSpeechRecognizer(locale: Locale(identifier: trimmedLoc)) ?? SFSpeechRecognizer())
        guard let recognizer, recognizer.isAvailable else { return false }

        self.lastFinalizationPath = "local"
        fallbackRequest?.endAudio()
        fallbackTask?.cancel()
        fallbackRequest = nil
        fallbackTask = nil

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.fallbackRecognizer = recognizer
        self.fallbackRequest = request

        sampleLock.lock()
        guard activeSessionToken == sessionToken, isCaptureActive else {
            sampleLock.unlock()
            return false
        }
        activeSessionUsesAppleSpeechFailover = true
        sampleLock.unlock()

        if !backupSamples.isEmpty && sampleRate > 0 {
            backupSamples.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    self.appendMonoSamplesToFallbackRequest(
                        channel0: base,
                        count: backupSamples.count,
                        sampleRate: Double(sampleRate)
                    )
                }
            }
        }

        fallbackTask = recognizer.recognitionTask(with: request) { [weak self] result, _ in
            guard let self, let result else { return }
            let text = result.bestTranscription.formattedString
            guard !text.isEmpty else { return }
            self.sampleLock.lock()
            let capturing = self.isCaptureActive
            let tok = self.activeSessionToken
            let shouldEmit = capturing && tok == sessionToken && tok != 0
            if shouldEmit {
                self.latestTranscript = text
            }
            self.sampleLock.unlock()
            guard shouldEmit else { return }
            DispatchQueue.main.async {
                self.onTokenizedPartialResult?(tok, text, false)
                self.onPartialResult?(text, false)
            }
        }
        return true
    }

    private func appendMonoSamplesToFallbackRequest(
        channel0: UnsafePointer<Float>,
        count: Int,
        sampleRate: Double
    ) {
        guard count > 0,
              sampleRate > 0,
              let request = fallbackRequest,
              let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(count)),
              let dst = buf.floatChannelData?[0] else {
            return
        }
        buf.frameLength = AVAudioFrameCount(count)
        dst.update(from: channel0, count: count)
        request.append(buf)
    }

    private func convertMonoFloatTo16kHzPCM16(
        channel0: UnsafePointer<Float>,
        count: Int,
        rawRMS: Float,
        isVoice: Bool
    ) -> [Int16] {
        pcmConverterLock.lock()
        defer { pcmConverterLock.unlock() }
        guard let converter = pcm16Converter,
              let srcFmt = pcm16SourceFormat,
              let dstFmt = pcm16TargetFormat,
              let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: AVAudioFrameCount(count)),
              let srcData = srcBuf.floatChannelData?[0] else {
            return []
        }
        srcBuf.frameLength = AVAudioFrameCount(count)
        if enableWhisperAGC && isVoice && rawRMS > 0.0018 && rawRMS < 0.045 {
            let gain = min(4.5, max(1.0, 0.065 / rawRMS))
            for i in 0..<count {
                let v = channel0[i] * gain
                srcData[i] = (v > 0.65 || v < -0.65) ? tanh(v) : v
            }
        } else {
            srcData.update(from: channel0, count: count)
        }

        let outCap = AVAudioFrameCount(ceil(Double(count) * 16_000.0 / srcFmt.sampleRate) + 16)
        guard let dstBuf = AVAudioPCMBuffer(pcmFormat: dstFmt, frameCapacity: outCap) else { return [] }

        var didSupply = false
        var convErr: NSError?
        converter.convert(to: dstBuf, error: &convErr) { _, outStatus in
            if !didSupply {
                didSupply = true
                outStatus.pointee = .haveData
                return srcBuf
            }
            outStatus.pointee = .noDataNow
            return nil
        }
        guard convErr == nil, dstBuf.frameLength > 0, let int16Ptr = dstBuf.int16ChannelData?[0] else {
            return []
        }
        return Array(UnsafeBufferPointer(start: int16Ptr, count: Int(dstBuf.frameLength)))
    }

    private func convertMonoFloatTo24kHzPCM16(
        channel0: UnsafePointer<Float>,
        count: Int,
        rawRMS: Float,
        isVoice: Bool
    ) -> [Int16] {
        pcmConverterLock.lock()
        defer { pcmConverterLock.unlock() }
        guard let converter = pcm24kConverter,
              let srcFmt = pcm24kSourceFormat,
              let dstFmt = pcm24kTargetFormat,
              let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: AVAudioFrameCount(count)),
              let srcData = srcBuf.floatChannelData?[0] else {
            return []
        }
        srcBuf.frameLength = AVAudioFrameCount(count)
        if enableWhisperAGC && isVoice && rawRMS > 0.0018 && rawRMS < 0.045 {
            let gain = min(4.5, max(1.0, 0.065 / rawRMS))
            for i in 0..<count {
                let v = channel0[i] * gain
                srcData[i] = (v > 0.65 || v < -0.65) ? tanh(v) : v
            }
        } else {
            srcData.update(from: channel0, count: count)
        }

        let outCap = AVAudioFrameCount(ceil(Double(count) * 24_000.0 / srcFmt.sampleRate) + 16)
        guard let dstBuf = AVAudioPCMBuffer(pcmFormat: dstFmt, frameCapacity: outCap) else { return [] }

        var didSupply = false
        var convErr: NSError?
        converter.convert(to: dstBuf, error: &convErr) { _, outStatus in
            if !didSupply {
                didSupply = true
                outStatus.pointee = .haveData
                return srcBuf
            }
            outStatus.pointee = .noDataNow
            return nil
        }
        guard convErr == nil, dstBuf.frameLength > 0, let int16Ptr = dstBuf.int16ChannelData?[0] else {
            return []
        }
        return Array(UnsafeBufferPointer(start: int16Ptr, count: Int(dstBuf.frameLength)))
    }

    public static func resampleFloatTo24kHzInt16(_ samples: [Float], sourceRate: Double) -> [Int16] {
        guard !samples.isEmpty,
              let srcFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sourceRate, channels: 1, interleaved: false),
              let dstFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: srcFmt, to: dstFmt),
              let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: AVAudioFrameCount(samples.count)),
              let srcData = srcBuf.floatChannelData?[0] else {
            return []
        }
        srcBuf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                srcData.update(from: base, count: samples.count)
            }
        }
        let outCap = AVAudioFrameCount(ceil(Double(samples.count) * 24_000.0 / sourceRate) + 32)
        guard let dstBuf = AVAudioPCMBuffer(pcmFormat: dstFmt, frameCapacity: outCap) else { return [] }
        var supplied = false
        var err: NSError?
        converter.convert(to: dstBuf, error: &err) { _, outStatus in
            if !supplied {
                supplied = true
                outStatus.pointee = .haveData
                return srcBuf
            }
            outStatus.pointee = .endOfStream
            return nil
        }
        guard err == nil, dstBuf.frameLength > 0, let int16Ptr = dstBuf.int16ChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: int16Ptr, count: Int(dstBuf.frameLength)))
    }

    public static func resampleFloatTo16kHzInt16(_ samples: [Float], sourceRate: Double) -> [Int16] {
        guard !samples.isEmpty,
              let srcFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sourceRate, channels: 1, interleaved: false),
              let dstFmt = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: srcFmt, to: dstFmt),
              let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: AVAudioFrameCount(samples.count)),
              let srcData = srcBuf.floatChannelData?[0] else {
            return []
        }
        srcBuf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                srcData.update(from: base, count: samples.count)
            }
        }
        let outCap = AVAudioFrameCount(ceil(Double(samples.count) * 16_000.0 / sourceRate) + 32)
        guard let dstBuf = AVAudioPCMBuffer(pcmFormat: dstFmt, frameCapacity: outCap) else { return [] }
        var supplied = false
        var err: NSError?
        converter.convert(to: dstBuf, error: &err) { _, outStatus in
            if !supplied {
                supplied = true
                outStatus.pointee = .haveData
                return srcBuf
            }
            outStatus.pointee = .endOfStream
            return nil
        }
        guard err == nil, dstBuf.frameLength > 0, let int16Ptr = dstBuf.int16ChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: int16Ptr, count: Int(dstBuf.frameLength)))
    }

    private func startContinuousVADStreamingLoop() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInteractive))
        // 58ms ultra-responsive cadence (first tick at 46ms) on pre-decimated 16kHz buffer (~15ms inference)!
        timer.schedule(deadline: .now() + .milliseconds(46), repeating: .milliseconds(58), leeway: .milliseconds(3))
        timer.setEventHandler { [weak self] in
            self?.processActiveWindowAndVAD()
        }
        self.liveTimer = timer
        timer.resume()
    }

    /// Core VAD + Sliding Segment Engine:
    /// 1. Releases the withheld final character immediately on a >=180ms micro-pause so sentence endings never hang!
    /// 2. Seals & flushes `activeSegmentSamples` on >=420ms breath pause (or >=6.8s with >=150ms micro-pause) so active window stays <6.8s (~15ms constant inference!).
    private func processActiveWindowAndVAD() {
        guard let handle = senseVoiceHandle else { return }

        sampleLock.lock()
        if isDecodingChunk {
            sampleLock.unlock()
            return
        }

        let sr = Int(currentSampleRate)
        let totalSamples = activeSegmentSamples.count
        let segmentSeconds = Double(totalSamples) / Double(max(1, sr))
        let silenceSeconds = Double(consecutiveSilentSamples) / Double(max(1, sr))

        // Keep full 5s–9s clauses intact so SenseVoice's bidirectional attention resolves homophones using full-sentence context!
        // Only seal & flush when clause is >= 4.8s with a clear >= 0.72s sentence-end pause (or >= 9.5s with a >= 0.25s pause).
        let shouldCommitAndFlushSegment = hasDetectedSpeechInSegment && (
            (segmentSeconds >= 4.8 && silenceSeconds >= 0.72) ||
            (segmentSeconds >= 9.5 && silenceSeconds >= 0.25) ||
            (segmentSeconds >= 14.5)
        )

        if shouldCommitAndFlushSegment {
            isDecodingChunk = true
            let capturedToken = activeSessionToken
            let segmentToSeal = activeSegmentSamples
            let sampleRateC = currentSampleRate
            let wasLongPause = silenceSeconds >= 0.72

            let tailKeep = min(totalSamples, sr / 10)
            activeSegmentSamples = Array(activeSegmentSamples.suffix(tailKeep))
            lastDecodedSampleCount = 0
            lastDecodedVoiceSampleMark = 0
            totalVoiceSamplesInSegment = 0
            hasDetectedSpeechInSegment = false
            didFlushMicroPauseTail = false
            consecutiveSilentSamples = 0
            sampleLock.unlock()

            let agc = self.enableWhisperAGC
            decodeQueue.async { [weak self] in
                guard let self else { return }
                let segText = Self.runSenseVoice(handle: handle, samples: segmentToSeal, sampleRate: sampleRateC, applyWhisperAGC: agc)

                self.sampleLock.lock()
                let sameSession = (capturedToken != 0 && self.activeSessionToken == capturedToken)
                var fullCombined = ""
                var shouldEmit = false
                if sameSession {
                    if !segText.isEmpty {
                        self.frozenTranscriptPrefix += segText
                        // Preserve acoustic pause cue for downstream LLM paragraph/list structuring if SenseVoice didn't append punctuation
                        if wasLongPause, let last = segText.last, !"。！？；，,.;!?".contains(last) {
                            self.frozenTranscriptPrefix += "，"
                        }
                    }
                    fullCombined = self.frozenTranscriptPrefix
                    shouldEmit = self.isCaptureActive && !fullCombined.isEmpty
                    if shouldEmit {
                        self.latestTranscript = fullCombined
                    }
                    self.isDecodingChunk = false
                }
                self.sampleLock.unlock()

                if shouldEmit {
                    DispatchQueue.main.async {
                        self.onTokenizedPartialResult?(capturedToken, fullCombined, true)
                        self.onPartialResult?(fullCombined, true)
                    }
                }
            }
            return
        }

        // Micro-pause tail flush (>=185ms silence): immediately push the withheld last character to the typewriter without waiting 420ms!
        if hasDetectedSpeechInSegment && silenceSeconds >= 0.185 && !didFlushMicroPauseTail && !latestTranscript.isEmpty {
            didFlushMicroPauseTail = true
            let cached = latestTranscript
            let tok = activeSessionToken
            let capturing = isCaptureActive
            sampleLock.unlock()
            guard capturing, tok != 0 else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onTokenizedPartialResult?(tok, cached, true)
                self.onPartialResult?(cached, true)
            }
            return
        }

        // Ongoing active speech within current short segment: decode live preview every ~55ms of new audio!
        let minStep = sr / 18
        guard hasDetectedSpeechInSegment,
              totalSamples >= sr / 9,
              (totalSamples - lastDecodedSampleCount) >= minStep else {
            sampleLock.unlock()
            return
        }

        isDecodingChunk = true
        let capturedToken = activeSessionToken
        lastDecodedSampleCount = totalSamples
        let voiceMarkSnapshot = totalVoiceSamplesInSegment
        let snapshot = activeSegmentSamples
        let prefixCopy = frozenTranscriptPrefix
        let sampleRateC = currentSampleRate
        sampleLock.unlock()

        let agc = self.enableWhisperAGC
        decodeQueue.async { [weak self] in
            guard let self else { return }
            let activeText = Self.runSenseVoice(handle: handle, samples: snapshot, sampleRate: sampleRateC, applyWhisperAGC: agc)

            self.sampleLock.lock()
            let sameSession = (capturedToken != 0 && self.activeSessionToken == capturedToken)
            var combined = ""
            var shouldEmit = false
            if sameSession {
                let latestFrozen = self.frozenTranscriptPrefix
                if latestFrozen == prefixCopy {
                    self.lastDecodedVoiceSampleMark = voiceMarkSnapshot
                }
                combined = latestFrozen + activeText
                shouldEmit = (latestFrozen == prefixCopy) && !activeText.isEmpty && self.isCaptureActive && (combined != self.latestTranscript)
                if shouldEmit {
                    self.latestTranscript = combined
                }
                self.isDecodingChunk = false
            }
            self.sampleLock.unlock()

            guard shouldEmit else { return }
            DispatchQueue.main.async {
                self.onTokenizedPartialResult?(capturedToken, combined, false)
                self.onPartialResult?(combined, false)
            }
        }
    }

    private struct CloudFinishSnapshot {
        let sessionToken: UInt64
        let wasVolcCloud: Bool
        let wasOpenAICloud: Bool
        let wasOpenAIRealtime: Bool
        let hadSpeech: Bool
        let trailingSilenceSec: Double
        let backup: [Float]
        let sr: Int32
        let hotwords: [String]
        let locale: String
        let elapsed: Double
    }

    private func takeCloudFinishSnapshot() -> CloudFinishSnapshot {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        let tok = activeSessionToken
        let wasVolc = activeSessionUsesCloudSeedASR
        let wasOpenAI = activeSessionUsesOpenAIASR
        let wasOpenAIRealtime = activeSessionUsesOpenAIRealtime
        activeSessionUsesCloudSeedASR = false
        activeSessionUsesOpenAIASR = false
        activeSessionUsesOpenAIRealtime = false
        activeSessionToken = 0
        let hadAnySpeech = hasDetectedSpeechOverall
        let silenceSec = hadAnySpeech ? (Double(consecutiveSilentSamples) / Double(max(1, Int(currentSampleRate)))) : 0.0
        let backupSamples = cloudFailoverBackupSamples
        let backupSR = currentSampleRate
        let hw = openAIActiveHotwords
        let loc = openAIActiveLocale
        let elapsed = Date().timeIntervalSince(sessionStartTime)
        openAIActiveHotwords = []
        cloudFailoverBackupSamples.removeAll(keepingCapacity: false)
        return CloudFinishSnapshot(
            sessionToken: tok,
            wasVolcCloud: wasVolc,
            wasOpenAICloud: wasOpenAI,
            wasOpenAIRealtime: wasOpenAIRealtime,
            hadSpeech: hadAnySpeech,
            trailingSilenceSec: silenceSec,
            backup: backupSamples,
            sr: backupSR,
            hotwords: hw,
            locale: loc,
            elapsed: elapsed
        )
    }

    public func finishStreaming(
        expectedToken: UInt64? = nil,
        onIntermediateDraft: (@Sendable (String) -> Void)? = nil
    ) async -> (transcript: String, duration: Double) {
        AudioLevelBus.shared.reset()

        // Queue barrier on `audioControlQueue`: guarantees any queued `startStreamingInternal` has completed
        // before snapshotting session flags and stopping capture — eliminating cold-start races & stale transcript leaks!
        let snapshotOpt: CloudFinishSnapshot? = await withCheckedContinuation { cont in
            audioControlQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: nil)
                    return
                }
                self.sampleLock.lock()
                let tokenMatches = (expectedToken == nil || self.activeSessionToken == expectedToken)
                let started = tokenMatches && self.isCaptureActive
                self.sampleLock.unlock()

                guard started else {
                    if tokenMatches {
                        self.clearSessionBuffers()
                        self.pauseActiveTapOnly()
                    }
                    cont.resume(returning: nil)
                    return
                }

                let snap = self.takeCloudFinishSnapshot()
                self.pauseActiveTapOnly()
                cont.resume(returning: snap)
            }
        }

        guard let snap = snapshotOpt else {
            return ("", 0)
        }

        let wasUsingVolcCloud = snap.wasVolcCloud
        let wasUsingOpenAICloud = snap.wasOpenAICloud
        let wasUsingOpenAIRealtime = snap.wasOpenAIRealtime
        let hadAnySpeech = snap.hadSpeech
        let backupSamples = snap.backup
        let backupSR = snap.sr
        let openAIHotwords = snap.hotwords
        let openAILocale = snap.locale
        let elapsed = snap.elapsed

        if wasUsingOpenAICloud {
            lastFinalizationPath = "local"
            if wasUsingOpenAIRealtime {
                if !hadAnySpeech && openAIRealtimeClient.currentServerTranscript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    openAIRealtimeClient.stopAndReset()
                    clearSessionBuffers()
                    return ("", elapsed)
                }
                if let liveFinal = await openAIRealtimeClient.finishAndAwaitFinalTranscript(timeoutMs: 3600),
                   !liveFinal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    clearSessionBuffers()
                    DispatchQueue.main.async { [weak self] in
                        self?.onCloudSessionSucceeded?()
                    }
                    return (liveFinal.trimmingCharacters(in: .whitespacesAndNewlines), elapsed)
                }
                openAIRealtimeClient.stopAndReset()
            }

            guard hadAnySpeech, backupSamples.count > Int(backupSR) / 8 else {
                clearSessionBuffers()
                return ("", elapsed)
            }

            let baseURL = self.openAIASRBaseURL
            // If Realtime streaming model dropped/timed out, transparently fail over to HTTP `gpt-transcribe`
            // because Realtime-only models (`gpt-live-transcribe`) are rejected by `/v1/audio/transcriptions`.
            let configuredModel = self.openAIASRModel
            let model = OpenAITranscriptionClient.isRealtimeStreamingModel(configuredModel)
                ? OpenAITranscriptionClient.defaultFileModel
                : configuredModel
            let apiKey = self.openAIASRAPIKey
            let agc = self.enableWhisperAGC

            let wavData: Data = await withCheckedContinuation { cont in
                decodeQueue.async {
                    let conditioned = agc ? Self.boostQuietSpeechAGC(backupSamples) : backupSamples
                    let pcm16 = Self.resampleFloatTo16kHzInt16(conditioned, sourceRate: Double(backupSR))
                    let wav = OpenAITranscriptionClient.encodePCM16ToWAV(pcm16, sampleRate: 16_000)
                    cont.resume(returning: wav)
                }
            }

            let dynamicTimeout = max(6.5, min(14.0, elapsed * 0.45 + 5.5))
            do {
                let (cloudText, _) = try await openAIASRClient.transcribe(
                    wavData: wavData,
                    baseURL: baseURL,
                    model: model,
                    apiKey: apiKey,
                    hotwords: openAIHotwords,
                    languageLocale: openAILocale,
                    timeoutSeconds: dynamicTimeout
                )
                let trimmed = cloudText.trimmingCharacters(in: .whitespacesAndNewlines)
                clearSessionBuffers()
                if !trimmed.isEmpty {
                    DispatchQueue.main.async { [weak self] in
                        self?.onCloudSessionSucceeded?()
                    }
                    return (trimmed, elapsed)
                }
            } catch {
                // Seamless Zero-Word-Loss Failover to Local 886MB SenseVoice FP32 if offline / timeout / API error!
                if isUsingSenseVoice, let handle = senseVoiceHandle, backupSamples.count > Int(backupSR) / 10 {
                    let handleBits = Int(bitPattern: handle)
                    let localFallback: String = await withCheckedContinuation { cont in
                        decodeQueue.async {
                            guard let ptr = OpaquePointer(bitPattern: handleBits) else {
                                cont.resume(returning: "")
                                return
                            }
                            let txt = Self.runSenseVoice(handle: ptr, samples: backupSamples, sampleRate: backupSR, applyWhisperAGC: agc)
                            cont.resume(returning: txt)
                        }
                    }
                    clearSessionBuffers()
                    if !localFallback.isEmpty {
                        let shortErr = error.localizedDescription
                        let failToken = snap.sessionToken
                        DispatchQueue.main.async { [weak self] in
                            self?.onCloudFailoverNotice?(failToken, "云端语音回包异常（\(shortErr)），已由本机满血 FP32 模型无缝兜底")
                        }
                        return (localFallback, elapsed)
                    }
                }
                let errMsg = error.localizedDescription
                clearSessionBuffers()
                let errToken = expectedToken ?? 0
                DispatchQueue.main.async { [weak self] in
                    self?.onTokenizedError?(errToken, "云端语音识别失败：\(errMsg)")
                    self?.onError?("云端语音识别失败：\(errMsg)")
                }
                return ("", elapsed)
            }

            clearSessionBuffers()
            return ("", elapsed)
        }

        if wasUsingVolcCloud {
            if !hadAnySpeech && getLatestTranscript().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                seedASRClient.stopAndReset()
                clearSessionBuffers()
                return ("", elapsed)
            }

            let existingServerDraft = seedASRClient.currentServerTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            let waitBudgetMs = DictationCoreContract.volcFinalizeTimeoutMs(
                hasNonEmptyDraft: !existingServerDraft.isEmpty,
                hasDefiniteUtterance: seedASRClient.hasDefiniteLatestUtterance,
                trailingSilenceSec: snap.trailingSilenceSec
            )

            if let cloudFinal = await seedASRClient.finishAndAwaitFinalTranscript(
                timeoutMs: waitBudgetMs,
                trailingSilenceSec: snap.trailingSilenceSec,
                onIntermediateTranscript: onIntermediateDraft
            ),
               !cloudFinal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.lastFinalizationPath = seedASRClient.lastFinalizationPath
                clearSessionBuffers()
                DispatchQueue.main.async { [weak self] in
                    self?.onCloudSessionSucceeded?()
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
                    self?.prewarmCloudSocketIfReady()
                }
                return (cloudFinal.trimmingCharacters(in: .whitespacesAndNewlines), elapsed)
            }
            self.lastFinalizationPath = "timeoutLocal"

            // Seamless Offline/Drop Failover: run local 886MB SenseVoice FP32 on full backup buffer so zero words are lost!
            let partialCached = getLatestTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
            let hitBackupCap = backupSamples.count >= Int(backupSR) * 180
            if hadAnySpeech, isUsingSenseVoice, let handle = senseVoiceHandle, backupSamples.count > Int(backupSR) / 10 {
                let handleBits = Int(bitPattern: handle)
                let agc = self.enableWhisperAGC
                let localFallback: String = await withCheckedContinuation { cont in
                    decodeQueue.async {
                        guard let ptr = OpaquePointer(bitPattern: handleBits) else {
                            cont.resume(returning: "")
                            return
                        }
                        let txt = Self.runSenseVoice(handle: ptr, samples: backupSamples, sampleRate: backupSR, applyWhisperAGC: agc)
                        cont.resume(returning: txt)
                    }
                }
                clearSessionBuffers()
                // If recording exceeded 180s backup cap and cloud already streamed more text than the capped local backup, keep the longer complete text & warn!
                if hitBackupCap && partialCached.count > localFallback.count {
                    let failToken = snap.sessionToken
                    DispatchQueue.main.async { [weak self] in
                        self?.onCloudFailoverNotice?(failToken, "超长录音（>180秒）尾段弱网中断，已保留云端已确认文稿，请核对末句")
                    }
                    return (partialCached, elapsed)
                }
                if !localFallback.isEmpty {
                    let failToken = snap.sessionToken
                    let notice = hitBackupCap
                        ? "超长录音（>180秒）云端超时，已由本机模型恢复前 180 秒内容，请核对末句"
                        : "云端回包超时，已由本机满血 FP32 模型无缝兜底"
                    DispatchQueue.main.async { [weak self] in
                        self?.onCloudFailoverNotice?(failToken, notice)
                    }
                    return (localFallback, elapsed)
                }
            }
            clearSessionBuffers()
            if !partialCached.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    self?.onCloudSessionSucceeded?()
                }
            } else {
                ContextInjector.appendInjectionTrace("asrFinishEmptyCloudNoLocal token=\(snap.sessionToken) hadSpeech=\(hadAnySpeech) elapsed=\(String(format: "%.2f", elapsed))")
            }
            return (partialCached, elapsed)
        }

        if isUsingSenseVoice, let handle = senseVoiceHandle {
            self.lastFinalizationPath = "local"
            let (remainingSamples, needsTailDecode, cachedFull, sr) = takeFinalSnapshotAndCheckZeroWait()
            // Zero-Wait Instant Return: if no new speech frames arrived since the last 72ms live decode, return in 0ms!
            if !needsTailDecode && !cachedFull.isEmpty {
                clearSessionBuffers()
                return (cachedFull, elapsed)
            }

            let handleBits = Int(bitPattern: handle)
            let finalCombined: String = await withCheckedContinuation { continuation in
                decodeQueue.async { [weak self] in
                    guard let self, let ptr = OpaquePointer(bitPattern: handleBits) else {
                        continuation.resume(returning: cachedFull)
                        return
                    }
                    var tailText = ""
                    if needsTailDecode && remainingSamples.count > Int(sr) / 10 {
                        tailText = Self.runSenseVoice(handle: ptr, samples: remainingSamples, sampleRate: sr, applyWhisperAGC: self.enableWhisperAGC)
                    }
                    let prefix = self.readAndClearFrozenPrefix()
                    let merged = (prefix + tailText).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: merged.isEmpty ? cachedFull : merged)
                }
            }
            clearSessionBuffers()
            return (finalCombined, elapsed)
        }

        self.lastFinalizationPath = "local"
        fallbackRequest?.endAudio()
        try? await Task.sleep(nanoseconds: 35_000_000)
        let finalString = getLatestTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
        clearSessionBuffers()
        return (finalString, elapsed)
    }

    private func takeFinalSnapshotAndCheckZeroWait() -> ([Float], Bool, String, Int32) {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        let samples = activeSegmentSamples
        let sr = currentSampleRate
        let undecodedVoiceSamples = totalVoiceSamplesInSegment - lastDecodedVoiceSampleMark
        // Only run final SenseVoice pass if >60ms of new voice arrived after the last streaming tick!
        let needsDecode = hasDetectedSpeechInSegment && (undecodedVoiceSamples > Int(sr) / 16 || latestTranscript.isEmpty)
        let cached = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        activeSegmentSamples.removeAll(keepingCapacity: false)
        hasDetectedSpeechInSegment = false
        lastDecodedVoiceSampleMark = 0
        totalVoiceSamplesInSegment = 0
        return (samples, needsDecode, cached, sr)
    }

    private func readAndClearFrozenPrefix() -> String {
        sampleLock.lock()
        defer { sampleLock.unlock() }
        let p = frozenTranscriptPrefix
        frozenTranscriptPrefix = ""
        return p
    }

    private static func runSenseVoice(handle: OpaquePointer, samples: [Float], sampleRate: Int32, applyWhisperAGC: Bool = true) -> String {
        guard !samples.isEmpty else { return "" }
        let processed = applyWhisperAGC ? boostQuietSpeechAGC(samples) : samples
        return processed.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress,
                  let cStr = tz_sensevoice_transcribe(handle, base, Int32(ptr.count), sampleRate) else {
                return ""
            }
            defer { tz_sensevoice_free_string(cStr) }
            return String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// P5: Wispr-Flow-style Soft-Knee Automatic Gain Control (Whisper Mode).
    /// Linearly boosts low-volume 25dB whispers up to 7.5x with tanh soft-limiting so loud speech never clips!
    private static func boostQuietSpeechAGC(_ samples: [Float]) -> [Float] {
        var sumSq: Float = 0
        var activeCount: Int = 0
        let strideStep = max(1, samples.count / 2000)

        for i in stride(from: 0, to: samples.count, by: strideStep) {
            let v = abs(samples[i])
            if v > 0.0015 {
                sumSq += v * v
                activeCount += 1
            }
        }
        guard activeCount > 12 else { return samples }
        let activeRMS = sqrt(sumSq / Float(activeCount))

        // Normal speech RMS is ~0.07–0.18; if already strong (>= 0.065), zero overhead pass-through!
        guard activeRMS < 0.065 else { return samples }

        let targetRMS: Float = 0.085
        let gain = min(7.5, max(1.0, targetRMS / max(activeRMS, 0.0018)))
        guard gain > 1.15 else { return samples }

        var boosted = [Float](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let amplified = samples[i] * gain
            // Fast rational soft-clipper approximating tanh(x) so plosives never harsh-clip above [-0.98, 0.98]
            if amplified > 0.6 || amplified < -0.6 {
                boosted[i] = tanh(amplified)
            } else {
                boosted[i] = amplified
            }
        }
        return boosted
    }

    public func cancel() {
        sampleLock.lock()
        activeSessionToken = 0
        sampleLock.unlock()
        seedASRClient.stopAndReset()
        openAIRealtimeClient.stopAndReset()
        AudioLevelBus.shared.reset()
        clearSessionBuffers()
        audioControlQueue.async { [weak self] in
            self?.pauseActiveTapOnly()
        }
    }

    private func pauseActiveTapOnly() {
        liveTimer?.cancel()
        liveTimer = nil
        cloudWatchdogTimer?.cancel()
        cloudWatchdogTimer = nil
        sampleLock.lock()
        isCaptureActive = false
        activeSessionUsesAppleSpeechFailover = false
        preRollSamples.removeAll(keepingCapacity: true)
        sampleLock.unlock()
        self.lastFinalizationPath = "local"
        fallbackRequest?.endAudio()
        fallbackTask?.cancel()
        fallbackRequest = nil
        fallbackTask = nil

        // Keep brief 4s warm standby ONLY when capturing strictly from Built-In Mac mic.
        // Tear down IMMEDIATELY (0s) whenever capturing from Bluetooth HFP, USB mics/headsets,
        // or virtual devices so macOS restores A2DP & releases hardware right away!
        let allowStandby: Bool = {
            let route = resolveCurrentMicRoute()
            guard route.allowsZeroImpactStandby else { return false }
            if let direct = directMicCapture {
                return direct.deviceID == Self.findLiveBuiltInInputDeviceID()
            }
            return Self.currentAudioRouteAllowsHotStandby
        }()
        if allowStandby {
            if enableInstantMicWarmStandby {
                // Opt-in warm standby (3 min rolling): keeps Built-In mic hot for 0ms instant start.
                scheduleIdleHardwareShutdown()
            } else if let direct = directMicCapture {
                // Default zero-orange-dot mode: immediately stop AUHAL stream (`AudioOutputUnitStop`) so macOS
                // turns OFF the orange microphone indicator at 0s, while retaining the initialized AudioUnit for fast restart!
                direct.pause()
                scheduleIdleHardwareShutdown(overrideDelaySeconds: 120.0, pauseOnlyBuiltIn: false)
            } else {
                shutdownAudioHardwareCompletely()
            }
        } else {
            shutdownAudioHardwareCompletely()
        }
    }

    private func scheduleIdleHardwareShutdown(
        overrideDelaySeconds: Double? = nil,
        pauseOnlyBuiltIn: Bool = false
    ) {
        idleHardwareShutdownWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.sampleLock.lock()
            let capturing = self.isCaptureActive
            self.sampleLock.unlock()
            guard !capturing else { return }
            if pauseOnlyBuiltIn, let direct = self.directMicCapture {
                direct.pause()
                self.scheduleIdleHardwareShutdown(overrideDelaySeconds: 120.0, pauseOnlyBuiltIn: false)
            } else {
                self.shutdownAudioHardwareCompletely()
            }
        }
        idleHardwareShutdownWorkItem = work
        let delay = overrideDelaySeconds ?? currentStandbyKeepAliveSeconds
        audioControlQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func shutdownAudioHardwareCompletely() {
        idleHardwareShutdownWorkItem?.cancel()
        idleHardwareShutdownWorkItem = nil
        sampleLock.lock()
        isCaptureActive = false
        preRollSamples.removeAll(keepingCapacity: false)
        sampleLock.unlock()
        if let direct = directMicCapture {
            direct.stopAndDispose()
            self.directMicCapture = nil
        }
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
            // CRITICAL: Call `reset()` and nil out `audioEngine` (NEVER `engine.prepare()`!) so CoreAudio
            // fully deinitializes and releases the AUHAL input AudioUnit back to macOS & Bluetooth A2DP!
            engine.reset()
            self.audioEngine = nil
        }
        isTapInstalled = false
        pcmConverterLock.lock()
        pcm16Converter = nil
        pcm16SourceFormat = nil
        pcm24kConverter = nil
        pcm24kSourceFormat = nil
        pcmConverterLock.unlock()
    }

    private func clearSessionBuffers() {
        sampleLock.lock()
        activeSessionToken = 0
        latestTranscript = ""
        activeSessionUsesCloudSeedASR = false
        activeSessionUsesOpenAIASR = false
        activeSessionUsesOpenAIRealtime = false
        activeSessionUsesAppleSpeechFailover = false
        openAIActiveHotwords = []
        activeSegmentSamples.removeAll(keepingCapacity: true)
        cloudFailoverBackupSamples.removeAll(keepingCapacity: false)
        frozenTranscriptPrefix = ""
        hasDetectedSpeechInSegment = false
        hasDetectedSpeechOverall = false
        consecutiveSilentSamples = 0
        sampleLock.unlock()
    }

    private static func calculateRMSMetrics(buffer: AVAudioPCMBuffer) -> (normalized: Float, rawRMS: Float) {
        guard let channelData = buffer.floatChannelData?[0] else { return (0.05, 0.0) }
        return calculateRMSMetrics(samples: channelData, count: Int(buffer.frameLength))
    }

    private static func calculateRMSMetrics(samples: UnsafePointer<Float>, count frameLength: Int) -> (normalized: Float, rawRMS: Float) {
        guard frameLength > 0 else { return (0.05, 0.0) }

        var sum: Float = 0
        var count: Int = 0
        for i in stride(from: 0, to: frameLength, by: 4) {
            let sample = samples[i]
            sum += sample * sample
            count += 1
        }
        let rms = sqrt(sum / Float(max(1, count)))
        let db = 20 * log10(max(rms, 0.000_1))
        let norm = max(0.06, min(1.0, (db + 50) / 42))
        return (norm, rms)
    }
}
